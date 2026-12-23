// Volumetric light (gp_enhance.m, volumetric_light()): the air in the beam of a lamp or of the flashlight glows, and what stands
// in the beam throws its shadow through it. Compiled together with enhance.metal, written for this port.
//   vol_clear   once per frame
//   vol_march   for each light: the part of the view ray that lies in the light's volume (sphere, projector frustum or box) and in
//               front of the scene, in a few steps. Each one looks into the shadow map that PCSS has made of the light and into
//               the light's projected texture. One ray for 4x4 pixels; the steps of 4x4 neighbours lie between each other.
//   vol_blur    the mean over these 4x4 neighbours, so far as they lie at the same depth
//   glow_at     the light in front of a pixel, following the edges of the full-size depth. apply_fs adds it to the scene, or
//               vol_apply_fs when none of the effects of apply_fs is on.
enum { V_POINT, V_SPOT, V_CUBE, V_BOX };
// Lit smoke:
//   smoke_light  for each light: what it adds in each cell of a coarse grid in front of the camera. The pixel shaders of the
//                smoke sprites read the grid (gp_sm.c, lit).
struct VL {
    float4 proj;                    // as in GB
    float4 map[3];                  // view space -> the shadow map (V_BOX: texture u, v and depth 0..1; else world axes at the light)
    float4 tex[4];                  // view space -> the projected texture (rows): V_SPOT x, y, -, w; V_CUBE the direction
    float4 light;                   // place in view space; radius of influence
    float4 color;                   // the game's light color; w: strength
    uint2 size, origin;             // screen; first cell of the dispatch
    float near, far, texel; uint kind;
    uint shadow, steps; float hands, stride; // shadow: there is a map. steps: at most, stride: their length. hands: 1 when the light is in the player's hands
};
constant float BAYER[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };

kernel void vol_clear(texture2d<float, access::write> out [[texture(0)]], uint2 g [[thread_position_in_grid]]) { out.write(float4(0.0f), g); }

// the part of a ray, x + y t, on the positive side
static void vol_clip(float x, float y, thread float &t0, thread float &t1)
{
    if (abs(y) < 1e-9f) { if (x < 0.0f) t1 = -1.0f; return; }
    float t = -x / y;
    if (y > 0.0f) t0 = max(t0, t); else t1 = min(t1, t);
}

kernel void vol_march(texture2d<uint, access::read> geo [[texture(0)]], texture2d<float, access::read_write> sum [[texture(1)]],
                      depthcube<float> cube [[texture(2)]], depth2d<float> flat [[texture(3)]], texture2d<float> image [[texture(4)]],
                      texturecube<float> around [[texture(5)]], texture2d<float> fall [[texture(6)]],
                      constant VL &k [[buffer(0)]], uint2 cell [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, mip_filter::linear, address::clamp_to_edge);
    uint2 g = cell + k.origin, gp = geo.read(g, 2u).xy;
    float3 d = geo_pos(float2(g * 4u), 1.0f, k);                         // t is the view depth
    float t0 = 2.0f, t1 = gp.y == 0u ? 2.0e4f : geo_z(gp);
    if (k.kind == V_BOX) {
        for (uint i = 0u; i < 3u; i++) {
            float a = k.map[i].w, b = dot(k.map[i].xyz, d);
            vol_clip(a, b, t0, t1); vol_clip(1.0f - a, -b, t0, t1);
        }
    } else {
        float a = dot(d, d), b = dot(d, k.light.xyz), c = dot(k.light.xyz, k.light.xyz) - k.light.w * k.light.w, r = b * b - a * c;
        if (r <= 0.0f) return;
        r = sqrt(r);
        t0 = max(t0, (b - r) / a); t1 = min(t1, (b + r) / a);
        if (k.kind == V_SPOT) {
            float2 x = float2(k.tex[0].w, dot(k.tex[0].xyz, d)), y = float2(k.tex[1].w, dot(k.tex[1].xyz, d)), w = float2(k.tex[3].w, dot(k.tex[3].xyz, d));
            vol_clip(x.x, x.y, t0, t1); vol_clip(w.x - x.x, w.y - x.y, t0, t1);
            vol_clip(y.x, y.y, t0, t1); vol_clip(w.x - y.x, w.y - y.y, t0, t1);
            vol_clip(w.x, w.y, t0, t1);
        }
    }
    if (t1 <= t0) return;
    const float ray = length(d);
    const uint steps = clamp(uint(ceil((t1 - t0) * ray / k.stride)), 6u, k.steps);
    const float dt = (t1 - t0) / float(steps), start = t0 + dt * (BAYER[(g.x & 3u) + (g.y & 3u) * 4u] + 0.5f) / 16.0f;
    const float ahead = dot(k.light.xyz, d) / ray;                       // the light's place along the ray
    // A beam looks best from outside. Who stands in the light of a lamp looks through its air in every direction, and all of it
    // would turn gray: there the air near the eyes stays clear, and the rest glows less.
    float within = 0.0f;
    if (k.kind != V_BOX && k.hands == 0.0f) {
        within = 1.0f - smoothstep(0.5f, 1.05f, length(k.light.xyz) / k.light.w);
        if (k.kind == V_SPOT) {
            float2 e = float2(k.tex[0].w, k.tex[1].w) / max(k.tex[3].w, 1e-5f), s = smoothstep(-0.3f, 0.15f, min(e, 1.0f - e));
            within *= k.tex[3].w > 0.0f ? s.x * s.y : 0.0f;
        }
    }
    const float clear = mix(300.0f, 1000.0f, within), glow = mix(1.0f, 0.5f, within);
    float3 light = 0.0f;
    for (uint i = 0u; i < steps; i++) {
        float3 p = d * (start + dt * float(i));
        float4 h = float4(p, 1.0f);
        float3 q = float3(dot(k.map[0], h), dot(k.map[1], h), dot(k.map[2], h)), c = 1.0f;
        float w = 1.0f;
        if (k.kind == V_BOX) {
            if (k.shadow != 0u) w = flat.sample_compare(s_cmp, q.xy, q.z);
            if (w <= 0.0f) continue;
            c = image.sample(lin, q.xy, level(2.0f)).rgb * fall.sample(lin, float2(q.z, 0.5f), level(0.0f)).rgb;
            c = decode_near(c);
        } else {
            float3 a = abs(q);
            float r = length(q), m = max3(a.x, a.y, a.z), s = r / k.light.w, along = (p.z * ray - ahead) / max(r, 1.0f), on = saturate(0.5f - 0.5f * along);
            if (k.shadow != 0u && m > k.near) w = cube.sample_compare(s_cmp, q, k.far / (k.far - k.near) * (m - k.near) / m);
            if (w <= 0.0f) continue;
            w *= (1.0f - s * s) * (1.0f - s * s);
            // dust scatters the light mostly onward: a lamp that shines toward the player glows more than one that shines away
            w *= 0.7f + 0.9f * on * on * on;
            w *= k.hands > 0.0f ? smoothstep(20.0f, 260.0f, r) : smoothstep(0.0f, clear, p.z);       // not a fog right in front of the eyes
            if (k.kind == V_SPOT) {
                float2 uv = float2(dot(k.tex[0], h), dot(k.tex[1], h)) / max(dot(k.tex[3], h), 1e-5f);
                c = decode_near(image.sample(lin, uv, level(2.0f)).rgb);
            } else if (k.kind == V_CUBE)
                c = decode_near(around.sample(lin, float3(dot(k.tex[0], h), dot(k.tex[1], h), dot(k.tex[2], h)), level(2.0f)).rgb);
        }
        light += c * w;
    }
    light *= decode_near(max(k.color.rgb, 0.0f)) * k.color.w * glow * dt * ray;
    sum.write(sum.read(g) + float4(min(light, 4.0f), 0.0f), g);
}

kernel void vol_blur(texture2d<uint, access::read> geo [[texture(0)]], texture2d<float, access::read> in [[texture(1)]],
                     texture2d<float, access::write> out [[texture(2)]], uint2 g [[thread_position_in_grid]])
{
    int2 hi = int2(in.get_width(), in.get_height()) - 1;
    uint2 gp = geo.read(g, 2u).xy;
    float z = gp.y == 0u ? 2.0e4f : geo_z(gp), n = 0.0f;
    float3 sum = 0.0f;
    for (int y = -1; y <= 2; y++) for (int x = -1; x <= 2; x++) {
        uint2 q = uint2(clamp(int2(g) + int2(x, y), int2(0), hi)), gq = geo.read(q, 2u).xy;
        float w = 1.0f / (0.02f + abs((gq.y == 0u ? 2.0e4f : geo_z(gq)) - z) / z);
        sum += in.read(q).rgb * w; n += w;
    }
    // The beams are to be a hint, not smoke. A faint glow all over would only turn the dark parts of the picture gray: what is weak
    // fades out. And what is strong is held back, so that one always sees what lies behind a beam.
    sum /= n;
    float m = max3(sum.r, sum.g, sum.b);
    out.write(float4(sum * 0.5f * m / (m + 0.016f) / (1.0f + m / 0.08f), z), g);
}

static float3 glow_at(texture2d<float, access::read> light, uint2 p, uint2 gp)
{
    float z = gp.y == 0u ? 2.0e4f : geo_z(gp), n = 0.0f;
    float2 h = max((float2(p) - 2.0f) * 0.25f, 0.0f);                    // the blur moved the cells by half of one
    int2 b = int2(h), hi = int2(light.get_width(), light.get_height()) - 1;
    float2 f = h - float2(b);
    float3 sum = 0.0f;
    for (int i = 0; i < 4; i++) {
        int2 o = int2(i & 1, i >> 1);
        float4 s = light.read(uint2(min(b + o, hi)));
        float w = ((o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y) + 0.01f) / (0.02f + abs(s.a - z) / z);
        sum += s.rgb * w; n += w;
    }
    return sum / n;
}
fragment float4 vol_apply_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> light [[texture(0)]],
                             texture2d<uint, access::read> geo [[texture(1)]])
{
    uint2 p = uint2(in.pos.xy);
    float3 air = glow_at(light, p, geo.read(p).xy);
    return max3(air.r, air.g, air.b) < 2e-5f ? dst : float4(encode(decode(max(dst.rgb, 0.0f)) + air), dst.a);
}

// the view depth of a slice boundary, 0..1 of the grid: 16 to 4096 units, finer in front
static float smoke_z(float s) { return 16.0f * exp2(8.0f * s); }
kernel void smoke_clear(texture3d<float, access::write> grid [[texture(0)]], uint3 g [[thread_position_in_grid]]) { grid.write(float4(0.0f), g); }
kernel void smoke_light(texture3d<float, access::read_write> grid [[texture(1)]], depthcube<float> cube [[texture(2)]], depth2d<float> flat [[texture(3)]],
                        texture2d<float> image [[texture(4)]], texturecube<float> around [[texture(5)]], texture2d<float> fall [[texture(6)]],
                        constant VL &k [[buffer(0)]], uint3 cell [[thread_position_in_grid]])   // k.steps: the first slice
{
    constexpr sampler lin(filter::linear, mip_filter::linear, address::clamp_to_edge);
    const uint3 g = cell + uint3(k.origin, k.steps);
    const float3 size = float3(grid.get_width(), grid.get_height(), grid.get_depth());
    float3 light = 0.0f;
    for (uint i = 0u; i < 4u; i++) {                                     // four places in the cell: soft edges of the shadows
        float3 at = (float3(g) + float3(i & 1u ? 0.75f : 0.25f, i & 2u ? 0.75f : 0.25f, (float(i) + 0.5f) * 0.25f)) / size;
        float3 p = geo_pos(at.xy * float2(k.size), smoke_z(at.z), k), c = 1.0f;
        float4 h = float4(p, 1.0f);
        float3 q = float3(dot(k.map[0], h), dot(k.map[1], h), dot(k.map[2], h));
        float w = 1.0f;
        if (k.kind == V_BOX) {
            if (any(q < 0.0f) || any(q > 1.0f)) continue;
            if (k.shadow != 0u) w = flat.sample_compare(s_cmp, q.xy, q.z);
            c = image.sample(lin, q.xy, level(2.0f)).rgb * fall.sample(lin, float2(q.z, 0.5f), level(0.0f)).rgb;
        } else {
            float3 a = abs(q);
            float r = length(q), m = max3(a.x, a.y, a.z), s = r / k.light.w;
            if (s >= 1.0f) continue;
            if (k.shadow != 0u && m > k.near) w = cube.sample_compare(s_cmp, q, k.far / (k.far - k.near) * (m - k.near) / m);
            w *= (1.0f - s * s) * (1.0f - s * s);
            if (k.kind == V_SPOT) {
                float3 t = float3(dot(k.tex[0], h), dot(k.tex[1], h), dot(k.tex[3], h));
                if (t.z <= 0.0f || any(t.xy < 0.0f) || any(t.xy > t.z)) continue;
                c = image.sample(lin, t.xy / t.z, level(2.0f)).rgb;
            } else if (k.kind == V_CUBE)
                c = around.sample(lin, float3(dot(k.tex[0], h), dot(k.tex[1], h), dot(k.tex[2], h)), level(2.0f)).rgb;
        }
        light += c * w;
    }
    // in the game's own units, in which the lights of a surface are added up
    grid.write(grid.read(g) + float4(min(light * max(k.color.rgb, 0.0f) * 0.25f, 4.0f), 0.0f), g);
}

// ------------------------------------------------------------------------------------------------ lamps outside of the screen
// For the light probes (probes.metal): what the camera has not seen yet is lit all the same. A small shadow map of all six sides around a
// lamp, of the level alone (gp_enhance.m, unseen_light), tells where its light arrives. The color of those surfaces is not known: they count as a medium gray. Once the
// camera sees them, dd_remember puts in what they really look like, and dd_lamp leaves them alone.
constant float UNSEEN_COLOR = 0.45f;                                     // as the game stores colors
static float3 dd_side(uint face, float2 u)                               // through the point u, -1..1, of a face of the cube
{
    switch (face) {
    case 0u: return float3(1.0f, -u.y, -u.x); case 1u: return float3(-1.0f, -u.y, u.x);
    case 2u: return float3(u.x, 1.0f, u.y);   case 3u: return float3(u.x, -1.0f, -u.y);
    case 4u: return float3(u.x, -u.y, 1.0f);  default: return float3(-u.x, -u.y, -1.0f);
    }
}
// where the ray d meets something, from the lamp; w: 0 nothing
static float4 dd_met(depthcube<float> map, float3 d, constant VL &k)
{
    constexpr sampler s(filter::nearest);
    const float z = map.sample(s, d), m = k.near / max(1.0f - z * (k.far - k.near) / k.far, 1e-6f);
    return z >= 1.0f || z <= 0.0f ? float4(0.0f) : float4(d * (m / max3(abs(d.x), abs(d.y), abs(d.z))), 1.0f);
}
kernel void dd_lamp(device Cell *cells [[buffer(1)]], constant DD &k [[buffer(0)]], constant VL &l [[buffer(5)]], texture2d<uint, access::read> geo [[texture(0)]],
                    depthcube<float> map [[texture(2)]], texture2d<float> image [[texture(4)]], texturecube<float> around [[texture(5)]], uint3 g [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, mip_filter::linear, address::clamp_to_edge);
    const float side = float(map.get_width()), one = 2.0f / side;
    const float2 u = (float2(g.xy) + 0.5f) * one - 1.0f;
    const float4 q = dd_met(map, dd_side(g.z, u), l);
    const float r = length(q.xyz), s = r / l.light.w;
    if (q.w == 0.0f || r < 24.0f || s >= 1.0f) return;
    // the surface through the neighbors, on the side where they are nearer to this place
    const float4 a = dd_met(map, dd_side(g.z, u + float2(one, 0.0f)), l), b = dd_met(map, dd_side(g.z, u - float2(one, 0.0f)), l);
    const float4 c = dd_met(map, dd_side(g.z, u + float2(0.0f, one)), l), d = dd_met(map, dd_side(g.z, u - float2(0.0f, one)), l);
    const float da = a.w > 0.0f ? distance(a.xyz, q.xyz) : 1e9f, db = b.w > 0.0f ? distance(b.xyz, q.xyz) : 1e9f;
    const float dc = c.w > 0.0f ? distance(c.xyz, q.xyz) : 1e9f, dd = d.w > 0.0f ? distance(d.xyz, q.xyz) : 1e9f;
    if (min(da, db) > 1e8f || min(dc, dd) > 1e8f) return;
    float3 n = cross(da < db ? a.xyz - q.xyz : q.xyz - b.xyz, dc < dd ? c.xyz - q.xyz : q.xyz - d.xyz);
    if (dot(n, n) < 1e-8f) return;
    n = normalize(n);
    float lit = -dot(n, q.xyz) / r;
    if (lit < 0.0f) { n = -n; lit = -lit; }
    if (lit < 0.05f) return;                                             // two surfaces, one behind the other, look like a steep one
    // Near the lamp many of these rays end in one cell. About one of them is to count, or the lamps that reach a cell would push each other out.
    const float slant = 1.0f + dot(u, u), rays = k.cell * k.cell * lit * slant * sqrt(slant) / (r * r * one * one);
    uint h = (g.x * 73856093u) ^ (g.y * 19349663u) ^ (g.z * 83492791u) ^ (k.frame * 2654435761u); h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
    if (float(h & 0xffffu) / 65536.0f * rays > 1.0f) return;
    const float3 w = dd_move(k.to_world, l.light.xyz) + q.xyz, v = dd_move(k.to_view, w);
    const int3 at = int3(floor((w - n * 0.15f * k.cell) / k.cell)), o = at - k.cell0.xyz;
    if (any(o < 0) || any(o >= CELLS)) return;
    // what the camera sees, or sees through, it knows better
    if (v.z > 1.0f) {
        const float2 p = (v.xy * k.proj.xy / v.z * float2(1.0f, -1.0f) * 0.5f + 0.5f) * float2(k.size);
        if (all(p >= 0.0f) && all(p < float2(k.size) - 1.0f)) {
            const uint2 seen = geo.read(uint2(p) >> 1u, 1u).xy;
            if (seen.y == 0u || geo_z(seen) > v.z - 2.0f * k.cell) return;
        }
    }
    const float4 e = float4(v, 1.0f);
    float3 color = max(l.color.rgb, 0.0f) * lit * (1.0f - s * s) * UNSEEN_COLOR;
    if (l.kind == V_SPOT) {
        const float across = dot(l.tex[3], e);
        const float2 t = float2(dot(l.tex[0], e), dot(l.tex[1], e)) / max(across, 1e-5f);
        if (across <= 0.0f || any(t < 0.0f) || any(t > 1.0f)) return;
        color *= image.sample(lin, t, level(2.0f)).rgb;
    } else if (l.kind == V_CUBE) color *= around.sample(lin, float3(dot(l.tex[0], e), dot(l.tex[1], e), dot(l.tex[2], e)), level(2.0f)).rgb;
    color = decode_near(min(color, 0.95f));
    if (max3(color.r, color.g, color.b) < 0.0005f) return;
    device Cell &cell = cells[dd_at(at, CELLS)];
    const uint stamp = dd_stamp(at, CELLS, k.cell0.w);
    if (cell.stamp == stamp) {
        if (cell.light.a > GUESSED || dot(dd_normal(cell.normal), n) < 0.3f) return;      // seen before; the other side of a thin wall
        // the lamps take turns: the brighter ones count more, and one that goes dark still fades
        const float3 was = float3(cell.light.rgb);
        color = mix(was, color, max3(color.r, color.g, color.b) > max3(was.r, was.g, was.b) ? 0.25f : 0.06f);
    }
    cell.light = half4(half3(color), GUESSED); cell.normal = dd_pack(n); cell.stamp = stamp;
}
