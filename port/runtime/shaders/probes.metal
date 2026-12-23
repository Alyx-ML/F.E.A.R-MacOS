// Bounce light that stays (gp_enhance.m, probes()): what the player has seen of the level goes on lighting it when it has left the
// screen. Compiled together with enhance.metal and indirect.metal.
//   dd_walls    takes over walls of the level from its file (gp_walls.c): they stop light before the player has seen them
//   dd_forget   takes surfaces out of the grid that the camera now sees through: doors, people, things that were moved
//   dd_remember writes the light and the normal of the surfaces on the screen into a grid of cells around the player
//   dd_trace    sends rays from some of the light probes through that grid
//   dd_light    the light that arrives at a probe from each direction, mean over time
//   dd_depth    the distance to the surfaces around it, by which a probe behind a wall is told from one in the room
//   dd_done     notes the probe's age, and how far it lies inside a wall
//   far_light() the light at a surface from the eight probes around it; gi_trace asks for it where the screen shows nothing
// The probes are those of Z. Majercik, J.-P. Guertin, D. Nowrouzezahrai, M. McGuire, "Dynamic Diffuse Global Illumination with
// Ray-Traced Irradiance Fields" (2019). That the rays go through a grid filled from the screen follows the idea of A. Yudintsev,
// "Scalable Real-Time Global Illumination for Large Scenes" (GDC 2019). The code is written for this port.
constant int3 CELLS = int3(128, 64, 128), PROBES = int3(32, 16, 32);     // powers of two; both wrap around as the player moves
constant uint RAYS = 64, TILES = 128, LIGHT_TILE = 8, DEPTH_TILE = 10;
struct DD {
    float4 proj;                    // as in GB
    float4 to_world[3], to_view[3]; // rows
    float4 turn[3];                 // turns the rays of this frame
    int4 cell0, probe0;             // the first cell and probe of the grids, in the world; cell0.w: number of the level
    uint2 size, half_size;          // screen, half size
    float cell, probe;              // sizes in the world
    uint frame, count, rays; float strength; uint walls, pad;     // walls: the number of the level's walls, 0: not known
};
// light.a: how often it may be seen through before it goes; below 0: nothing is known but that it was seen through that often
struct Cell { half4 light; uint normal, stamp; };
constant half OPEN = -12.0h;                                             // seen through this often, there is no wall, whatever the level's file says
struct Wall { uint stamp; uchar cell[64]; };                             // as many cells as there are between two probes. Which way the walls in them face
struct WallNew { uint slot, stamp; uchar cell[64]; };                    // gp_wall_block of gp_walls.h
struct Probe { uint stamp, age; float back; uint pad; };                 // back: the part of its rays that meets the back of a surface, mean over time

static float3 dd_turn(constant float4 *m, float3 v) { return float3(dot(m[0].xyz, v), dot(m[1].xyz, v), dot(m[2].xyz, v)); }
static float3 dd_move(constant float4 *m, float3 v) { float4 h = float4(v, 1.0f); return float3(dot(m[0], h), dot(m[1], h), dot(m[2], h)); }
// a place in the grid is used again when the player moves on: the stamp tells whose it is
static uint dd_stamp(int3 c, int3 n, int level)
{
    int3 w = int3(c.x >> (n.x == 128 ? 7 : 5), c.y >> (n.y == 64 ? 6 : 4), c.z >> (n.z == 128 ? 7 : 5)) & 1023;
    return (uint(w.x) | uint(w.y) << 10 | uint(w.z) << 20) ^ (uint(level) * 2654435769u);
}
static uint dd_at(int3 c, int3 n) { int3 w = c & (n - 1); return uint(w.x + n.x * (w.z + n.z * w.y)); }
static uint dd_pack(float3 n) { return geo_pack(n, 0.0f).x; }
static float3 dd_normal(uint n) { return geo_normal(uint2(n, 0u)); }

kernel void dd_walls(device const WallNew *in [[buffer(2)]], device Wall *walls [[buffer(5)]], uint g [[thread_position_in_grid]])
{
    device Wall &w = walls[in[g].slot];
    w.stamp = in[g].stamp;
    for (uint i = 0; i < 64u; i++) w.cell[i] = in[g].cell[i];
}
static uint dd_wall(int3 c, device const Wall *walls, constant DD &k)    // bits: +x -x +y -y +z -z
{
    if (k.walls == 0u) return 0u;
    const int3 b = c >> 2, i = c & 3;
    device const Wall &w = walls[dd_at(b, PROBES)];
    return w.stamp == dd_stamp(b, PROBES, int(k.walls)) ? uint(w.cell[i.x + 4 * (i.z + 4 * i.y)]) : 0u;
}

kernel void dd_forget(device Cell *cells [[buffer(1)]], constant DD &k [[buffer(0)]], device const Wall *walls [[buffer(5)]], texture2d<uint, access::read> geo [[texture(0)]],
                      uint3 g [[thread_position_in_grid]])
{
    int3 slot = int3(g.x, g.y * 8u + (k.frame & 7u), g.z), c = k.cell0.xyz + ((slot - k.cell0.xyz) & (CELLS - 1));
    device Cell &e = cells[dd_at(c, CELLS)];
    const uint stamp = dd_stamp(c, CELLS, k.cell0.w);
    const bool known = e.stamp == stamp;
    if (known ? e.light.a <= OPEN : dd_wall(c, walls, k) == 0u) return;
    uint h = (g.x * 73856093u) ^ (g.y * 19349663u) ^ (g.z * 83492791u) ^ (k.frame * 2654435761u); h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
    float3 v = dd_move(k.to_view, (float3(c) + float3(h & 255u, (h >> 8) & 255u, (h >> 16) & 255u) / 255.0f) * k.cell);
    if (v.z < 40.0f) return;
    float2 p = (v.xy * k.proj.xy / v.z * float2(1.0f, -1.0f) * 0.5f + 0.5f) * float2(k.size);
    if (any(p < 2.0f) || any(p > float2(k.size) - 3.0f)) return;
    uint2 s = geo.read(uint2(p) >> 1u, 1u).xy;
    if (s.y != 0u && geo_z(s) < v.z + 2.0f * k.cell) return;
    if (!known) { e.light = half4(0.0h, 0.0h, 0.0h, -1.0h); e.stamp = stamp; }
    else if (e.light.a > 1.0h || e.light.a < 0.0h) e.light.a -= 1.0h;
    else e.light = half4(0.0h, 0.0h, 0.0h, OPEN);                        // what was seen there is gone: a door has opened
}

kernel void dd_remember(device Cell *cells [[buffer(1)]], constant DD &k [[buffer(0)]], texture2d<uint, access::read> geo [[texture(0)]],
                        texture2d<float, access::read> scene [[texture(1)]], uint2 g [[thread_position_in_grid]])
{
    uint2 q = g * 2u + uint2(k.frame & 1u, (k.frame >> 1) & 1u);
    if (any(q >= k.half_size)) return;
    uint2 s = geo.read(q, 1u).xy;
    float z = geo_z(s);
    if (s.y == 0u || geo_held(s) || z < 30.0f) return;                               // the sky; the weapon
    float3 n = normalize(dd_turn(k.to_world, geo_normal(s))), p = dd_move(k.to_world, geo_pos(float2(q * 2u), z, k));
    int3 c = int3(floor((p - n * 0.15f * k.cell) / k.cell)), o = c - k.cell0.xyz;
    if (any(o < 0) || any(o >= CELLS)) return;
    device Cell &e = cells[dd_at(c, CELLS)];
    uint stamp = dd_stamp(c, CELLS, k.cell0.w);
    float3 l = min(scene.read(q).rgb, 6.0f);
    if (e.stamp == stamp && e.light.a > 0.0h && dot(dd_normal(e.normal), n) > 0.3f) l = mix(float3(e.light.rgb), l, 0.15f);
    e.light = half4(half3(l), 4.0h); e.normal = dd_pack(n); e.stamp = stamp;
}

static float3 dd_ray(uint i, constant DD &k)                             // evenly over the sphere
{
    float phi = 2.3999632f * float(i), y = 1.0f - (2.0f * float(i) + 1.0f) / float(k.rays), r = sqrt(max(1.0f - y * y, 0.0f));
    return dd_turn(k.turn, float3(cos(phi) * r, y, sin(phi) * r));
}
// light, distance; a negative distance: the back of a surface
kernel void dd_trace(device const Cell *cells [[buffer(1)]], constant DD &k [[buffer(0)]], constant int4 *list [[buffer(2)]], device half4 *rays [[buffer(3)]],
                     device const Wall *walls [[buffer(5)]], uint2 g [[thread_position_in_grid]])
{
    const float3 from = (float3(list[g.y].xyz) + 0.5f) * k.probe / k.cell, d = dd_ray(g.x, k);
    // the probes are at the corners of cells: the first cell is the one that the ray goes into
    int3 c = int3(floor(from + select(float3(-0.01f), float3(0.01f), d > 0.0f))), step = select(int3(-1), int3(1), d > 0.0f);
    const float3 per = 1.0f / max(abs(d), 1e-5f);
    float3 next = select(from - float3(c), float3(c) + 1.0f - from, d > 0.0f) * per;
    float t = 0.0f;
    half4 found = half4(half3(0.0h), half(64.0f * k.cell));
    bool wall = false;                                                   // the ray has met a wall whose light is not known
    uint before = 0u;                                                    // which way that one faces
    // the faces that a ray in this direction meets from their front
    const uint front = (d.x < 0.0f ? 1u : 2u) | (d.y < 0.0f ? 4u : 8u) | (d.z < 0.0f ? 16u : 32u);
    for (int i = 0; i < 72; i++) {
        int3 o = c - k.cell0.xyz;
        if (any(o < 0) || any(o >= CELLS)) break;
        device const Cell &e = cells[dd_at(c, CELLS)];
        const bool stamped = e.stamp == dd_stamp(c, CELLS, k.cell0.w);
        if (stamped && e.light.a > 0.0h) {
            const float3 n = dd_normal(e.normal);
            const float along = dot(n, d);
            const bool back = along > 0.1f;
            const uint3 leans = select(uint3(0u), select(uint3(1u, 4u, 16u), uint3(2u, 8u, 32u), n < 0.0f), abs(n) > 0.3f);
            if (wall && (back || popcount(leans.x | leans.y | leans.z) < 2 || ((leans.x | leans.y | leans.z) & before) == 0u)) break;
            // a thin wall that was seen from its other side only: this side is there as well
            if (along > 0.0f && (dd_wall(c, walls, k) & front) != 0u) { found = half4(half3(0.0h), half(max(t, 0.05f) * k.cell)); break; }
            found = back ? half4(half3(0.0h), half(-max(t, 0.05f) * k.cell)) : half4(e.light.rgb, half(max(t, 0.05f) * k.cell));
            break;
        }
        if (wall) break;
        const uint w = stamped && e.light.a <= OPEN ? 0u : dd_wall(c, walls, k);
        if (w != 0u) {
            // It stops the ray. What was seen of a slanted wall can lie one cell further, so that one is looked at as well.
            const float far = max(t, 0.05f) * k.cell;
            const bool facing = (w & front) != 0u;
            found = half4(half3(0.0h), half(facing || far > 2.5f * k.probe ? far : -far));
            if (!facing) break;
            wall = true; before = w & front;
        }
        if (next.x < next.y && next.x < next.z) { t = next.x; next.x += per.x; c.x += step.x; }
        else if (next.y < next.z) { t = next.y; next.y += per.y; c.y += step.y; }
        else { t = next.z; next.z += per.z; c.z += step.z; }
    }
    rays[g.y * RAYS + g.x] = found;
}

// the directions of a tile: an octahedron laid flat, with a rim of one pixel that repeats the opposite side, for the filter
static float3 dd_octa(float2 e)                                          // -1..1
{
    float3 n = float3(e.x, 1.0f - abs(e.x) - abs(e.y), e.y);
    float t = saturate(-n.y);
    n.xz += select(float2(t), float2(-t), n.xz >= 0.0f);
    return normalize(n);
}
static float2 dd_flat(float3 n)
{
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    return n.y >= 0.0f ? n.xz : (1.0f - abs(n.zx)) * select(float2(-1.0f), float2(1.0f), n.xz >= 0.0f);
}
static float3 dd_texel(int2 p, int size)
{
    const int in = size - 2;
    int2 q = p - 1;
    if (q.x < 0 || q.x >= in) { q.x = clamp(q.x, 0, in - 1); q.y = in - 1 - q.y; }
    if (q.y < 0 || q.y >= in) { q.y = clamp(q.y, 0, in - 1); q.x = in - 1 - q.x; }
    return dd_octa((float2(q) + 0.5f) / float(in) * 2.0f - 1.0f);
}
static uint2 dd_tile(int3 p) { uint i = dd_at(p, PROBES); return uint2(i % TILES, i / TILES); }

kernel void dd_light(texture2d<float, access::read_write> atlas [[texture(0)]], constant DD &k [[buffer(0)]], constant int4 *list [[buffer(2)]],
                     device const half4 *rays [[buffer(3)]], device const Probe *probes [[buffer(4)]], uint3 g [[thread_position_in_grid]])
{
    const int3 p = list[g.z].xyz;
    const float3 n = dd_texel(int2(g.xy), int(LIGHT_TILE));
    float3 sum = 0.0f; float w = 0.0f;
    for (uint i = 0; i < k.rays; i++) {
        float c = max(dot(n, dd_ray(i, k)), 0.0f);
        sum += float3(rays[g.z * RAYS + i].rgb) * c; w += c;
    }
    sum /= max(w, 1e-4f);
    device const Probe &o = probes[dd_at(p, PROBES)];
    const uint2 at = dd_tile(p) * LIGHT_TILE + g.xy;
    if (o.stamp == dd_stamp(p, PROBES, k.cell0.w)) {
        float3 old = atlas.read(at).rgb;
        float a = max(1.0f / float(o.age + 1u), 0.04f), was = max3(old.r, old.g, old.b), now = max3(sum.r, sum.g, sum.b);
        if (abs(now - was) > 0.5f * max(now, was) + 0.02f) a = max(a, 0.1f);        // a light went on or off
        sum = mix(old, sum, a);
    }
    atlas.write(float4(sum, 1.0f), at);
}

kernel void dd_depth(texture2d<float, access::read_write> atlas [[texture(1)]], constant DD &k [[buffer(0)]], constant int4 *list [[buffer(2)]],
                     device const half4 *rays [[buffer(3)]], device const Probe *probes [[buffer(4)]], uint3 g [[thread_position_in_grid]])
{
    const int3 p = list[g.z].xyz;
    const float3 n = dd_texel(int2(g.xy), int(DEPTH_TILE));
    float2 sum = 0.0f; float w = 0.0f;
    for (uint i = 0; i < k.rays; i++) {
        float c = pow(max(dot(n, dd_ray(i, k)), 0.0f), 24.0f), d = min(abs(float(rays[g.z * RAYS + i].a)) / k.probe, 2.5f);
        sum += float2(d, d * d) * c; w += c;
    }
    device const Probe &o = probes[dd_at(p, PROBES)];
    const uint2 at = dd_tile(p) * DEPTH_TILE + g.xy;
    const bool known = o.stamp == dd_stamp(p, PROBES, k.cell0.w);
    float2 old = known ? atlas.read(at).rg : float2(2.5f, 6.25f);
    sum = w > 1e-3f ? sum / w : old;
    if (known) sum = mix(old, sum, max(1.0f / float(o.age + 1u), 0.06f));
    atlas.write(float4(sum, 0.0f, 0.0f), at);
}

kernel void dd_done(constant DD &k [[buffer(0)]], constant int4 *list [[buffer(2)]], device const half4 *rays [[buffer(3)]], device Probe *probes [[buffer(4)]], uint g [[thread_position_in_grid]])
{
    const int3 p = list[g].xyz;
    device Probe &o = probes[dd_at(p, PROBES)];
    const uint stamp = dd_stamp(p, PROBES, k.cell0.w);
    uint back = 0u;
    for (uint i = 0; i < k.rays; i++) back += rays[g * RAYS + i].a < 0.0h ? 1u : 0u;
    // The rays differ in every frame. Judged by one frame alone, a probe close to a wall would come and go, and the wall would flicker.
    const float now = float(back) / float(max(k.rays, 1u));
    o.back = o.stamp == stamp ? mix(o.back, now, max(1.0f / float(o.age + 1u), 0.05f)) : now;
    o.age = o.stamp == stamp ? min(o.age + 1u, 255u) : 1u;
    o.stamp = stamp;
}

// the mean light from the half space over the surface at P (view space) with the normal N, as the probes know it
static float3 far_light(float3 P, float3 N, constant DD &k, device const Probe *probes, texture2d<float> light, texture2d<float> depth)
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    const float3 n = normalize(dd_turn(k.to_world, N)), v = normalize(dd_turn(k.to_world, -P)), w = dd_move(k.to_world, P);
    const float3 at = (w + (n * 0.28f + v * 0.12f) * k.probe) / k.probe - 0.5f;
    const int3 base = int3(floor(at));
    const float3 f = at - float3(base);
    float3 sum = 0.0f; float all = 0.0f;
    for (int i = 0; i < 8; i++) {
        const int3 o = int3(i & 1, (i >> 1) & 1, i >> 2), p = base + o, in = p - k.probe0.xyz;
        if (any(in < 0) || any(in >= PROBES)) continue;
        device const Probe &e = probes[dd_at(p, PROBES)];
        if (e.stamp != dd_stamp(p, PROBES, k.cell0.w) || e.back >= 0.4f) continue;
        const float3 tri = mix(1.0f - f, f, float3(o));
        const float3 to = at - float3(p);                                // from the probe, in probe distances
        const float dist = max(length(to), 1e-3f);
        const float2 tile = float2(dd_tile(p));
        const float2 m = depth.sample(lin, (tile * float(DEPTH_TILE) + 1.0f + (dd_flat(to / dist) * 0.5f + 0.5f) * float(DEPTH_TILE - 2u)) / float(DEPTH_TILE * TILES)).rg;
        float seen = 1.0f;
        if (dist > m.x) { float var = max(abs(m.y - m.x * m.x), 0.01f), d = dist - m.x; seen = var / (var + d * d); seen = max(seen * seen * seen, 0.02f); }
        const float3 toward = normalize((float3(p) + 0.5f) * k.probe - w);
        const float side = dot(toward, n) * 0.5f + 0.5f;
        float weight = seen * (side * side + 0.1f);
        if (weight < 0.2f) weight *= weight * weight / 0.04f;
        weight *= (tri.x * tri.y * tri.z + 1e-4f) * (1.0f - smoothstep(0.15f, 0.4f, e.back));
        sum += sqrt(max(light.sample(lin, (tile * float(LIGHT_TILE) + 1.0f + (dd_flat(n) * 0.5f + 0.5f) * float(LIGHT_TILE - 2u)) / float(LIGHT_TILE * TILES)).rgb, 0.0f)) * weight;
        all += weight;
    }
    if (all < 1e-5f) return float3(0.0f);
    sum /= all;
    return sum * sum * k.strength;
}
