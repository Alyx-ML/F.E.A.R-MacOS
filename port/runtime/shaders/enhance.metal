// Shaders of the Mac graphics enhancements (gp_enhance.m): PCSS soft shadows, the application of the ambient
// occlusion, screen-space reflections, dual Kawase bloom, GT7 tone mapping with SDR or EDR (HDR) output and the HDR
// calibration image.
//
// Percentage-Closer Soft Shadows (Fernando 2005): blocker search, penumbra estimate, filtering with a kernel of the
// penumbra's size. The passes and the penumbra formulas are ported from
//   vwa-code   https://github.com/proskur1n/vwa-code           MIT License, Copyright (c) 2022 Andrey Proskurin
//   UnityPCSS  https://github.com/TheMasonX/UnityPCSS          MIT License, Copyright (c) 2017 Lucas Norr (TheMasonX);
//              it builds on Unity's shader source, MIT License, Copyright (c) 2016 Unity Technologies
// Changes: the shadow maps are cube maps and orthographic maps around the lights of F.E.A.R., the compare depth
// follows the receiver's plane, the kernel is a spiral turned per pixel, and the result is a screen-space mask.
//
// GT7 tone mapping: gt7_tone_mapping.cpp, MIT License, Copyright (c) 2025 Polyphony Digital Inc.
// The complete notices are in port/third_party/licenses.
#include <metal_stdlib>
using namespace metal;

constexpr sampler s_bloom(filter::linear, address::clamp_to_edge);
constexpr sampler s_near(filter::nearest, address::clamp_to_edge);
constexpr sampler s_cmp(filter::linear, address::clamp_to_edge, compare_func::less_equal);

// ------------------------------------------------------------------------------------------------ geometry
// Normal and view depth of every pixel, made once per view from the depth buffer and read by all passes below: 64 bits,
// x the octahedral normal, y the view depth, 0 where there is only sky. The mip levels hold every second, fourth ... pixel.
struct GB { float4 proj; uint2 size; };     // x scale, y scale, a, b: depth = a + b / view z
static uint2 geo_pack(float3 n, float z)
{
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    float2 e = n.z >= 0.0f ? n.xy : (1.0f - abs(n.yx)) * select(float2(-1.0f), float2(1.0f), n.xy >= 0.0f);
    return uint2(pack_float_to_snorm2x16(e), as_type<uint>(z));
}
static float geo_z(uint2 g) { return as_type<float>(g.y); }
// The game draws the weapon and the arms with a depth bias of -0.5, so that they do not sink into walls. Taken as it is, their depth
// would put them right before the eyes, facing the player, and a lamp ahead would lie behind them. What the world draws is never so
// near. The lowest bit of y tells which pixels are theirs.
static bool geo_held(uint2 g) { return (g.y & 1u) != 0u; }
static float unbiased(float z) { return z < 0.5f ? z + 0.5f : z; }
static float3 geo_normal(uint2 g)
{
    float2 e = unpack_snorm2x16_to_float(g.x);
    float3 n = float3(e, 1.0f - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += select(float2(t), float2(-t), n.xy >= 0.0f);
    return normalize(n);
}
// The normal with the detail of the surface's normal map (gp_sm.c, sm_key.bump), as far as `most` goes; 0 in the texture: it has none
static float3 geo_bumped(float2 e, float3 flat_n, float most)
{
    if (all(e == 0.0f)) return flat_n;
    float3 n = float3(e, 1.0f - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += select(float2(t), float2(-t), n.xy >= 0.0f);
    return normalize(mix(flat_n, normalize(n), most));
}
// Direct3D 9 puts the pixel centre at the integer position
template <typename K> static float3 geo_pos(float2 p, float w, constant K &k)
{
    return float3((p * 2.0f / float2(k.size) - 1.0f) * float2(1.0f, -1.0f) * w / k.proj.xy, w);
}
template <typename K> static float view_z(float z, constant K &k) { return k.proj.w / (min(z, 0.9999999f) - k.proj.z); }

// Two edges of the surface at the pixel give the normal. Depth is linear in screen space across a plane, so of the two sides
// the one whose two pixels extrapolate to this pixel's depth lies on the same surface; the nearer one can belong to the other
// side of a crease.
static float3 geo_edge(depth2d<float, access::read> zt, int2 p, int2 d, float z, float3 v, constant GB &k)
{
    int2 hi = int2(k.size) - 1, a1 = p - d, b1 = p + d, a2 = a1 - d, b2 = b1 + d;
    float za = unbiased(zt.read(uint2(clamp(a1, int2(0), hi)))), zb = unbiased(zt.read(uint2(clamp(b1, int2(0), hi))));
    float ea = any(a2 < 0) ? 1.0e9f : abs(2.0f * za - unbiased(zt.read(uint2(a2))) - z), eb = any(b2 > hi) ? 1.0e9f : abs(2.0f * zb - unbiased(zt.read(uint2(b2))) - z);
    return ea < eb ? v - geo_pos(float2(a1), view_z(za, k), k) : geo_pos(float2(b1), view_z(zb, k), k) - v;
}
kernel void geo_prep(depth2d<float, access::read> zt [[texture(0)]], array<texture2d<uint, access::write>, 4> out [[texture(1)]],
                     constant GB &k [[buffer(0)]], uint2 p [[thread_position_in_grid]])
{
    const float drawn = zt.read(p), z = unbiased(drawn);
    uint4 g = 0u;
    if (z < 1.0f) {
        float3 v = geo_pos(float2(p), view_z(z, k), k);
        float3 n = normalize(cross(geo_edge(zt, int2(p), int2(1, 0), z, v, k), geo_edge(zt, int2(p), int2(0, 1), z, v, k)));
        if (dot(n, v) > 0.0f) n = -n;                                            // toward the camera
        g.xy = geo_pack(n, v.z);
        g.y = (g.y & ~1u) | (drawn < 0.5f ? 1u : 0u);
    }
    out[0].write(g, p);
    if (any((p & 1u) != 0u)) return;
    out[1].write(g, p >> 1u);
    if (any((p & 3u) != 0u)) return;
    out[2].write(g, p >> 2u);
    if (all((p & 7u) == 0u)) out[3].write(g, p >> 3u);
}

static float noise(uint2 p) { return fract(52.9829189f * fract(dot(float2(p), float2(0.06711056f, 0.00583715f)))); }

// ------------------------------------------------------------------------------------------------ PCSS
struct PC {
    float4 proj;                    // as in GB
    float4 m[3];                    // view space -> light space (point: world axes, origin at the light;
                                    //   directional: texture u, v and depth 0..1)
    float near, far, range, light;  // near and far plane of the cube faces, the light's radius of influence, its size
    uint2 origin, size;             // first pixel of the dispatch, size of the screen
    uint blockers, taps; float texel, limit;   // samples; 1 / map size; largest penumbra (point: of the distance)
    float4 unit;                    // directional: 1 / length of the rows of m (world units per u, v, depth)
    uint2 last;                     // the last cell of pcss_search
    float2 shift;                   // SMAA T2x, temporal MetalFX: the scene is drawn this many pixels further right and down
    uint contact, frame; float slack, focus; // focus: the map shows what is across its axis this many times larger, x and y (the flashlight); slack: more distance between a caster and what it shadows; 1: contact shadows (lamp_shade: something moves); frame: turns the samples, 0: always the same way
};
static float3 to_light(float3 v, constant PC &k)
{
    float4 h = float4(v, 1.0f);
    return float3(dot(k.m[0], h), dot(k.m[1], h), dot(k.m[2], h));
}
// a spiral over a disk: direction times sqrt(i + 0.5); with n samples it has the radius sqrt(n)
constant float2 SPIRAL[64] = {
    float2(0.707107f, 0.000000f), float2(-0.903089f, 0.827303f), float2(0.138232f, -1.575085f), float2(1.138285f, 1.484691f),
    float2(-2.088893f, -0.369495f), float2(1.978781f, -1.258739f), float2(-0.661863f, 2.462100f), float2(-1.262246f, -2.430377f),
    float2(2.738569f, 1.000120f), float2(-2.849024f, 1.176037f), float2(1.373417f, -2.934915f), float2(1.014922f, 3.235728f),
    float2(-3.058984f, -1.772742f), float2(3.588536f, -0.788931f), float2(-2.190026f, 3.115090f), float2(-0.505949f, -3.904359f),
    float2(3.106020f, 2.617755f), float2(-4.179728f, 0.172847f), float2(3.048789f, -3.033955f), float2(-0.203973f, 4.411167f),
    float2(-2.900936f, -3.476287f), float2(4.595400f, 0.618302f), float2(-3.893671f, 2.709119f), float2(1.063972f, -4.729478f),
    float2(2.460923f, 4.294631f), float2(-4.810864f, -1.534793f), float2(4.673139f, -2.159113f), float2(-2.024518f, 4.837492f),
    float2(-1.806845f, -5.023476f), float2(4.807811f, 2.526846f), float2(-5.340265f, 1.407682f), float2(3.035440f, -4.720816f),
    float2(0.965598f, 5.618507f), float2(-4.576066f, -3.543955f), float2(5.853615f, -0.484966f), float2(-4.046078f, 4.373700f),
    float2(0.029466f, -6.041451f), float2(4.114445f, 4.535565f), float2(-6.178360f, -0.572602f), float2(5.006294f, -3.799608f),
    float2(-1.139037f, 6.261198f), float2(-3.431078f, -5.452312f), float2(6.287363f, 1.723097f), float2(-5.867880f, 3.011309f),
    float2(2.318885f, -6.254820f), float2(2.543300f, 6.247529f), float2(-6.162115f, -2.920331f), float2(6.586104f, -2.030576f),
    float2(-3.521244f, 6.008398f), float2(-1.477156f, -6.878809f), float2(5.793425f, 4.115365f), float2(-7.121258f, 0.887520f),
    float2(4.696426f, -5.517571f), float2(0.266571f, 7.309510f), float2(-5.181824f, -5.258203f), float2(7.440114f, 0.380406f),
    float2(-5.794577f, 4.787784f), float2(1.047790f, -7.510136f), float2(4.337650f, 6.299587f), float2(-7.517195f, -1.729675f),
    float2(6.767487f, -3.834204f), float2(-2.419922f, 7.459489f), float2(-3.280790f, -7.192803f), float2(7.335813f, 3.112210f) };
struct Disk {
    float2 turn;
    Disk(float angle, float radius, uint n) { turn = float2(cos(angle), sin(angle)) * radius * rsqrt(float(n)); }
    float2 at(uint i) const { float2 s = SPIRAL[i]; return float2(s.x * turn.x - s.y * turn.y, s.x * turn.y + s.y * turn.x); }
};
// a penumbra a few texels wide needs few samples: each one already averages 2x2 texels
static uint tap_count(float texels, constant PC &k) { return clamp(uint(texels * 8.0f), min(12u, k.taps), k.taps); }

// a pixel as the light sees it
// known: 0 or 1 when nothing has to be searched; skims: the light runs almost along the surface
// texel: the size of the map's texels there, in world units
struct LP { float3 P, N, T, B; float dr, pd, bias, angle, z, texel; bool plane, skims; float known; };
static LP lit_point(uint2 g, uint2 p, constant PC &k)
{
    LP o;
    o.known = 1.0f; o.z = 1.0e9f; o.skims = false;
    if (g.y == 0u) return o;
    o.z = geo_z(g);
    o.P = to_light(geo_pos(float2(p) - k.shift, o.z, k), k); o.dr = length(o.P); // shadows compare distances closely, for them the shift counts
    if (o.dr >= k.range || o.dr < 1e-3f) return o;                               // the light does not reach it
    float3 nv = geo_normal(g), dir = o.P / o.dr;
    o.N = float3(dot(k.m[0].xyz, nv), dot(k.m[1].xyz, nv), dot(k.m[2].xyz, nv));
    float facing = -dot(o.N, dir);
    o.known = 0.0f;
    if (facing < -0.1f && !geo_held(g)) return o;                                                // turned away from the light
    o.known = -1.0f;
    o.plane = facing > 0.05f; o.skims = !o.plane && facing > 0.0f;
    o.pd = dot(o.N, o.P);
    if (geo_held(g)) {
        // Its tip may be inside a wall: like the game's own shadows, the light is looked for near the eyes. Faces that turn away from
        // it get none anyway, by their normal maps.
        o.known = -1.0f; o.plane = o.skims = false;
        o.P = to_light(geo_pos(float2(p) - k.shift, 0.4f * o.z, k), k); o.dr = max(length(o.P), 1e-3f); dir = o.P / o.dr;
    }
    o.T = normalize(abs(dir.y) < 0.9f ? cross(dir, float3(0, 1, 0)) : cross(dir, float3(1, 0, 0))); o.B = cross(dir, o.T);
    o.angle = fract(noise(p) + (geo_held(g) ? 0.0f : 0.61803399f * float(k.frame))) * 2.0f * M_PI_F;
    // Compared where the map was sampled, the surface needs no allowance for its slope. With one, casters just in front of a
    // surface would be missed.
    const float3 side = abs(o.P) * float3(k.focus, k.focus, 1.0f);
    o.texel = 2.0f * k.texel * (k.focus == 1.0f ? o.dr : side.z >= max(side.x, side.y) ? o.dr / k.focus : max(side.x, side.y));
    float c = clamp(facing, 0.15f, 1.0f), slope = sqrt(1.0f - c * c) / c;
    o.bias = o.plane ? (0.03f + k.slack + 0.0002f * (o.dr + o.z)) / max(facing, 0.1f) : 0.6f + o.texel * (0.75f + slope);
    return o;
}
// Distance of the caster in front of the surface at an offset from the pixel; negative: none. The surface is followed along its
// plane to the centre of the map's texel. Along a direction h whose largest part is 1 the map holds the factor of h itself.
static float caster(depthcube<float> map, thread const LP &o, float2 at, constant PC &k)
{
    const float3 wide = float3(k.focus, k.focus, 1.0f);
    float3 q = o.P + o.T * at.x + o.B * at.y, m = q * wide, a = abs(m), s = m / max3(a.x, a.y, a.z);
    float3 h = select((floor((s * 0.5f + 0.5f) / k.texel) + 0.5f) * k.texel * 2.0f - 1.0f, s, abs(s) > 0.999999f || !(o.plane || o.skims));
    const float z = k.near * k.far / (k.far - map.sample(s_near, h) * (k.far - k.near));
    h /= wide;
    float len = length(h), tb = z * len;
    // Where the light skims, one texel of the map covers a long piece of the surface, at very different distances: what stands above
    // the plane of the surface throws a shadow, the surface itself never does.
    if (o.skims) return tb < length(q) - 0.6f && dot(o.N, h) / len * tb - o.pd > 0.1f + k.slack + 0.0006f * (o.dr + o.z) ? tb : -1.0f;
    // the plane comes from the depth buffer: a small error of its slope grows with the distance from the pixel
    float tr = o.plane ? clamp(o.pd / min(dot(o.N, h) / len, -0.02f), 0.6f * o.dr, 1.5f * o.dr) - 0.012f * length(at) : length(q);
    return tb < tr - o.bias ? tb : -1.0f;
}
static float search_radius(float dr, constant PC &k) { float ns = 0.15f * dr; return min(k.light * (dr - ns) / ns, k.limit * dr); }
// The blocker search: the part of the map through which the light's area can be seen from the pixel.
// x: 1 fully lit, 0 in the umbra, else between; y: mean distance of the casters, negative: none
static float2 blockers(depthcube<float> map, thread const LP &o, constant PC &k)
{
    Disk disk(o.angle, search_radius(o.dr, k), k.blockers);
    float sum = 0.0f, n = 0.0f;
    for (uint i = 0; i < k.blockers; i++) {
        float t = caster(map, o, disk.at(i), k);
        if (t >= 0.0f) { sum += t; n += 1.0f; }
    }
    return float2(1.0f - n / float(k.blockers), n > 0.0f ? sum / n : -1.0f);
}

// The search runs for one pixel of each 4x4: it looks at a disk much wider than that. Most of the screen is fully lit or in the umbra: pcss_tiles finds the tiles of 8x8
// pixels where that is so all around, and pcss_point has nothing to do there. Where the light does not arrive at all, contact
// shadows need not be looked for either.
#define TILE_FAR 0.75f                          // beyond the light's reach
static bool tile_lit(float t) { return t > 0.1f && abs(t - TILE_FAR) > 0.1f; }
kernel void pcss_search(texture2d<uint, access::read> geo [[texture(0)]], depthcube<float> map [[texture(1)]],
                        texture2d<float, access::write> out [[texture(2)]], constant PC &k [[buffer(0)]],
                        uint2 g [[thread_position_in_grid]])
{
    const uint2 cell = g + k.origin / 4u, at = cell * 2u + uint2(k.frame, k.frame >> 1u) % 2u;       // another pixel of the cell in each frame
    LP o = lit_point(geo.read(at, 1u).xy, at * 2u, k);
    float2 b = o.known >= 0.0f ? float2(o.known, -1.0f) : blockers(map, o, k);
    out.write(float4(b, min(o.z, 6.0e4f), o.known == 1.0f && o.z < 1.0e9f ? 1.0f : 0.0f), cell);
}
kernel void pcss_tiles(texture2d<float, access::read> found [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       texture2d<uint, access::read> geo [[texture(2)]], constant PC &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    uint2 tile = g + k.origin / 8u;
    int2 first = int2(k.origin / 4u), last = int2(k.last);
    float low = 1.0f, high = 0.0f, far = 1.0f, front = 1.0e9f, back = 0.0f;
    for (int y = -1; y <= 2 && !(low < 1.0f && high > 0.0f); y++) for (int x = -1; x <= 2; x++) {
        float4 f = found.read(uint2(clamp(int2(tile * 2u) + int2(x, y), first, last)));
        low = min(low, f.x); high = max(high, f.x); far = min(far, f.w); front = min(front, f.z); back = max(back, f.z);
    }
    // something thin that the search did not hit, such as a railing, may be lit differently from what is around it
    if (low == 1.0f || high == 0.0f) for (uint i = 0u; i < 16u; i++) {
        const uint2 q = geo.read(tile * 4u + uint2(i & 3u, i >> 2u), 1u).xy;
        const float z = q.y == 0u ? 6.0e4f : min(geo_z(q), 6.0e4f);
        if (z < 0.97f * front || z > 1.03f * back) { low = far = 0.0f; high = 1.0f; break; }
    }
    out.write(float4(far == 1.0f ? TILE_FAR : low == 1.0f ? 1.0f : high == 0.0f ? 0.0f : 0.5f), tile);
}

kernel void pcss_point(texture2d<uint, access::read> geo [[texture(0)]], depthcube<float> map [[texture(1)]],
                       texture2d<float, access::write> mask [[texture(2)]], texture2d<float, access::read> found [[texture(3)]],
                       texture2d<float, access::read> tiles [[texture(4)]], texture2d<float, access::read> contact [[texture(5)]],
                       constant PC &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    uint2 p = g + k.origin;
    float tile = tiles.read(p / 8u).x;
    if (abs(tile - TILE_FAR) < 0.1f) { mask.write(float4(1.0f), p); return; }
    float most = k.contact != 0u && tile > 0.1f && !geo_held(geo.read(p).xy) ? contact.read(p).x : 1.0f;
    if (tile != clamp(tile, 0.1f, 0.9f)) { mask.write(float4(min(tile, most)), p); return; }
    const uint2 gp = geo.read(p).xy;
    LP o = lit_point(gp, p, k);
    if (o.known >= 0.0f || most <= 0.0f) { mask.write(float4(min(o.known, most)), p); return; }
    float low = 1.0f, high = 0.0f, sum = 0.0f, n = 0.0f;
    int2 first = int2(k.origin / 4u), last = int2(k.last), at = int2(p / 4u);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float4 f = found.read(uint2(clamp(at + int2(x, y), first, last)));
        if (abs(f.z - o.z) > 2.0f + 0.05f * o.z) continue;                       // another surface
        low = min(low, f.x); high = max(high, f.x);
        if (f.y >= 0.0f) { sum += f.y; n += 1.0f; }
    }
    if (low > high || (n == 0.0f && low < 1.0f)) {                               // nothing usable around: search here
        float2 b = blockers(map, o, k);
        low = high = b.x; sum = b.y; n = 1.0f;
    }
    if (low == 1.0f || high == 0.0f) { mask.write(float4(min(low, most)), p); return; }
    float zo = max(sum / n, k.near);
    float radius = clamp(k.light * (o.dr - zo) / zo, 0.75f * o.texel, max(search_radius(o.dr, k), 0.75f * o.texel));
    uint taps = tap_count(radius / o.texel, k);
    Disk disk(o.angle, radius, taps);
    float lit = 0.0f;
    for (uint i = 0; i < taps; i++) lit += caster(map, o, disk.at(i), k) < 0.0f ? 1.0f : 0.0f;
    mask.write(float4(min(lit / float(taps), most)), p);
}

static float directional(uint2 g, uint2 p, depth2d<float> map, constant PC &k)
{
    if (g.y == 0u) return 1.0f;
    const bool held = geo_held(g);
    float3 P = to_light(geo_pos(float2(p) - k.shift, geo_z(g) * (held ? 0.4f : 1.0f), k), k), nv = geo_normal(g);
    if (any(P.xy < 0.0f) || any(P.xy > 1.0f) || P.z < 0.0f || P.z > 1.0f) return 1.0f;
    // the receiver's plane in light space: depth as a function of u and v, in world units
    float3 n3 = float3(dot(k.m[0].xyz, nv), dot(k.m[1].xyz, nv), dot(k.m[2].xyz, nv)) * k.unit.xyz;
    float2 grad = held ? float2(0.0f) : abs(n3.z) > 0.08f * length(n3) ? -n3.xy / n3.z : float2(0.0f);  // depth change per unit
    float dr = P.z * k.unit.z, angle = fract(noise(p) + (held ? 0.0f : 0.61803399f * float(k.frame))) * 2.0f * M_PI_F;
    float texel = max(k.unit.x, k.unit.y) * k.texel;
    float bias = 0.6f + texel * (0.75f + min(length(grad), 6.0f));
    float rs = min(k.light * dr, k.limit), sum = 0.0f, n = 0.0f;
    Disk search(angle, rs, k.blockers);
    for (uint i = 0; i < k.blockers; i++) {
        float2 o = search.at(i);
        float zb = map.sample(s_near, P.xy + o / k.unit.xy) * k.unit.z;
        if (zb < dr + dot(grad, o) - bias) { sum += zb; n += 1.0f; }
    }
    if (n == 0.0f || n == float(k.blockers)) return n == 0.0f ? 1.0f : 0.0f;
    float radius = clamp(k.light * (dr - sum / n), 1.5f * texel, rs);             // parallel light: angle x distance
    uint taps = tap_count(radius / texel, k);
    Disk disk(angle, radius, taps);
    float lit = 0.0f;
    for (uint i = 0; i < taps; i++) {
        float2 o = disk.at(i);
        lit += map.sample_compare(s_cmp, P.xy + o / k.unit.xy, (dr + dot(grad, o) - bias) / k.unit.z);
    }
    return lit / float(taps);
}
kernel void pcss_directional(texture2d<uint, access::read> geo [[texture(0)]], depth2d<float> map [[texture(1)]],
                             texture2d<float, access::write> mask [[texture(2)]], texture2d<float, access::read> contact [[texture(5)]],
                             constant PC &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    uint2 p = g + k.origin;
    const uint2 gp = geo.read(p).xy;
    float lit = directional(gp, p, map, k);
    mask.write(float4(k.contact != 0u && !geo_held(gp) ? min(lit, contact.read(p).x) : lit), p);
}

// ------------------------------------------------------------------------------------------------ full-screen passes
struct FV { float4 pos [[position]]; };
vertex FV full_vs(uint vid [[vertex_id]])
{
    float2 p = float2((vid << 1) & 2, vid & 2);
    FV o; o.pos = float4(p * 2.0f - 1.0f, 0.0f, 1.0f); return o;
}
fragment float4 copy_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]], constant float &scale [[buffer(0)]]) { return t.read(uint2(in.pos.xy)) * scale; }
static float3 decode(float3 c) { return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f); }
// close to decode() from 0 to 4, without powers: for images that are blurred afterwards
static float3 decode_near(float3 c) { return c * (c * (c * 0.305306011f + 0.682171111f) + 0.012522878f); }
static float3 encode(float3 c)                  // sRGB, continued above 1 and mirrored below 0
{
    float3 a = abs(c);
    return sign(c) * select(1.055f * pow(a, 1.0f / 2.4f) - 0.055f, a * 12.92f, a <= 0.0031308f);
}

// ------------------------------------------------------------------------------------------------ screen-space reflections
// The game's materials have a specular map (color of the mirrored light) and a gloss (the exponent of the highlight).
// The game uses them for its lights only; here the same surfaces also mirror the scene on the screen.
//   near_prep   the nearest depth in tiles of 4x4 to 256x256 pixels, in which a ray skips empty space
//   ssr_trace   one ray per pixel (or per 2x2 pixels) through the depth buffer, refined by bisection. The color comes from
//               a mip level of the scene as wide as the lobe of the surface at the hit.
//               In each frame every second pixel sends one, like the squares of one color on a chessboard.
//   ssr_accum   mean over the last frames, at the place the surface had then, limited to what this frame sees around it.
//               slant: the Fresnel term, 0 where nothing mirrors
//   apply_fs    adds the result to the scene: Fresnel term, specular color, gloss
// The march and the history follow the author's port of Singularity (d3d9_enhance.m), rewritten for these inputs.
struct SR {
    float4 proj;                    // as in GB
    float4 prev[4];                 // view space -> clip space of the last frame (rows)
    uint2 size, traced;             // screen, size of the reflection textures
    uint div, steps, frame, valid;  // size / traced; valid: there is a last frame
    float maxd, strength, pad1, pad2;
};
constant float RAY_SPREAD = 0.7f, BUMP_MIRROR = 0.4f;          // how much of the normal map's detail a reflection shows
// The mean normal of the pixels around p. The detail of the normal map changes from pixel to pixel: rays sent off by single ones of them go
// their own ways, some find nothing, and the reflection is full of grain. The mean gets shorter the more the normals differ.
// 2 * quads by 2 * quads pixels, the first at p + from; the sky (geo 0) faces away from the camera and never passes for the same face.
static float3 even_bump(texture2d<float> bump, texture2d<uint> geo, int2 p, float3 N, int from, int quads)
{
    constexpr sampler s(coord::pixel, filter::nearest, address::clamp_to_edge);
    float3 sum = 0.0f; float n = 0.0f;
    for (int i = 0; i < quads * quads; i++) {
        const float2 c = float2(p + from + int2(i % quads, i / quads) * 2) + 1.0f;                    // where four pixels meet
        const uint4 o = geo.gather(s, c);
        const float4 x = bump.gather(s, c, int2(0), component::x), y = bump.gather(s, c, int2(0), component::y);
        for (uint j = 0u; j < 4u; j++) {
            if (dot(geo_normal(uint2(o[j], 0u)), N) < 0.9f) continue;    // another face
            sum += geo_bumped(float2(x[j], y[j]), N, BUMP_MIRROR); n += 1.0f;
        }
    }
    return n > 0.0f ? sum / n : N;
}
static float gloss_power(float a) { return exp2(a * 8.0f) - 1.0f; }
static float mirror(float a) { return smoothstep(0.24f, 0.64f, a); }                 // exponent 3: nothing, 34: all
static bool mirrors(float4 m) { return max3(m.r, m.g, m.b) * mirror(m.a) >= 0.02f; }
static float2 to_pixel(float3 v, constant SR &k)
{
    float2 n = v.xy * k.proj.xy / v.z;
    return float2(n.x * 0.5f + 0.5f, 0.5f - n.y * 0.5f) * float2(k.size);
}
// the levels above one of 8x8 values that a group of threads holds
static void near_up(threadgroup float *v, array<texture2d<float, access::write>, 4> out, uint2 g, uint2 at)
{
    for (uint l = 1u; l < 4u; l++) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint d = 1u << (l - 1u);                                         // the values left are d apart
        if (any((at & (2u * d - 1u)) != 0u)) continue;
        uint i = at.x + at.y * 8u;
        v[i] = min(min(v[i], v[i + d]), min(v[i + d * 8u], v[i + d * 9u]));
        out[l].write(float4(v[i]), g >> l);
    }
}
kernel void near_prep(depth2d<float> zt [[texture(0)]], array<texture2d<float, access::write>, 4> out [[texture(1)]],
                      uint2 g [[thread_position_in_grid]], uint2 at [[thread_position_in_threadgroup]], threadgroup float *v [[threadgroup(0)]])
{
    constexpr sampler s(coord::pixel, filter::nearest, address::clamp_to_edge);
    uint2 size = uint2(zt.get_width(), zt.get_height()), p = g * 4u;
    float z = 1.0f;
    if (all(p + 3u < size)) {
        float2 c = float2(p) + 1.0f;
        float4 a = min(min(zt.gather(s, c), zt.gather(s, c + float2(2, 0))), min(zt.gather(s, c + float2(0, 2)), zt.gather(s, c + 2.0f)));
        z = min(min(a.x, a.y), min(a.z, a.w));
    } else for (uint i = 0u; i < 16u; i++) { uint2 q = p + uint2(i & 3u, i >> 2u); if (all(q < size)) z = min(z, zt.read(q)); }
    out[0].write(float4(z), g);
    v[at.x + at.y * 8u] = z;
    near_up(v, out, g, at);
}
kernel void near_next(texture2d<float, access::read> in [[texture(0)]], array<texture2d<float, access::write>, 4> out [[texture(1)]],
                      uint2 g [[thread_position_in_grid]], uint2 at [[thread_position_in_threadgroup]], threadgroup float *v [[threadgroup(0)]])
{
    v[at.x + at.y * 8u] = in.read(g).x;
    near_up(v, out, g, at);
}

kernel void ssr_trace(depth2d<float, access::read> zt [[texture(0)]], texture2d<float> scene [[texture(1)]],
                      texture2d<float, access::read> mat [[texture(2)]], texture2d<float, access::write> out [[texture(3)]],
                      texture2d<uint> geo [[texture(4)]], texture2d<float, access::read> tiles [[texture(5)]],
                      texture2d<float> bump [[texture(6)]], constant SR &k [[buffer(0)]], uint2 half_g [[thread_position_in_grid]])
{
    constexpr sampler tri(filter::linear, mip_filter::linear, address::clamp_to_edge);
    const uint2 g = uint2(half_g.x * 2u + ((half_g.y + k.frame) & 1u), half_g.y);        // the pixels of one color of a chessboard
    if (g.x >= k.traced.x) return;
    uint2 p = min(g * k.div, k.size - 1u);
    float4 m = mat.read(p);
    uint2 gp = geo.read(p).xy;
    const bool any_ray = gp.y != 0u && mirrors(m);
    out.write(float4(0.0f, 0.0f, 0.0f, any_ray ? 0.0f : -1.0f), g);
    if (!any_ray) return;
    float3 v = geo_pos(float2(p), geo_z(gp), k), N = geo_normal(gp), I = normalize(v), even = even_bump(bump, geo, int2(p), N, -1, 2), R = reflect(I, normalize(even));
    if (dot(R, N) < 0.02f) R = normalize(R + N * (0.02f - dot(R, N)));   // not into the surface
    // A surface that is not smooth spreads its rays: the mean over the frames gives a reflection that gets softer with the distance to
    // what it shows, at its edges as well.
    const float spread = sqrt(2.0f / (gloss_power(m.a) + 2.0f)) * 0.35f;  // the lobe's half width
    {
        uint2 seed = uint2(g) + uint2(7, 3) * (k.frame % 64u);
        float turn = noise(seed + 29u) * 2.0f * M_PI_F, r = sqrt(noise(seed + uint2(61, 13))) * spread * RAY_SPREAD;
        float3 T = normalize(abs(R.y) < 0.9f ? cross(R, float3(0, 1, 0)) : cross(R, float3(1, 0, 0))), B = cross(R, T);
        float3 wide = normalize(R + (T * cos(turn) + B * sin(turn)) * r);
        if (dot(wide, N) > 0.02f) R = wide;
    }
    float toward = saturate(1.0f + 1.6f * R.z);                          // rays back to the camera find little on the screen
    if (toward <= 0.0f) return;
    float3 a = v + N * (0.3f + 0.0015f * v.z);
    float len = k.maxd;
    if (R.z < 0.0f) len = min(len, 0.9f * a.z / -R.z);
    float3 b = a + R * len;
    float2 pa = to_pixel(a, k), d = to_pixel(b, k) - pa, hi = float2(k.size) - 1.0f;
    float tmax = 1.0f;                                                   // to the edge of the screen
    if (d.x != 0.0f) tmax = min(tmax, ((d.x > 0.0f ? hi.x : 0.0f) - pa.x) / d.x);
    if (d.y != 0.0f) tmax = min(tmax, ((d.y > 0.0f ? hi.y : 0.0f) - pa.y) / d.y);
    float len_px = length(d);
    if (!(len_px * tmax > 2.0f)) return;
    float ia = 1.0f / a.z, ib = 1.0f / b.z;                              // 1 / z is linear on the screen
    float jit = fract(noise(uint2(g) + uint2(5, 11) * (k.frame % 64u)));
    float t0 = 1.0f / len_px, lo = t0, hit = -1.0f, zp = a.z;
    // depth buffer values along the ray are linear as well: a step compares them, view depths are needed at a crossing only
    const float da = k.proj.z, db = k.proj.w, inv = 1.0f / float(k.steps);
    #define AT(i) (float(i) + jit + 0.05f) * inv
    #define ALONG(f) (t0 + (tmax - t0) * (f) * mix((f), 1.0f, 0.35f))
    for (uint i = 0; i < k.steps; i++) {
        if ((i & 7u) == 0u && i + 8u <= k.steps) {                       // eight steps at once, where nothing is near the ray
            float tb = ALONG(AT(i + 7u)), ta = ALONG(AT(i));
            float2 qa = clamp(pa + d * ta + 0.5f, 0.0f, hi), qb = clamp(pa + d * tb + 0.5f, 0.0f, hi), way = abs(qb - qa);
            int level = clamp(int(ceil(log2(max(max(way.x, way.y) + 1.0f, 4.0f)))), 2, 8);
            if (max(way.x, way.y) <= float(1 << level)) {                // it crosses at most 2x2 tiles
                uint2 lo2 = uint2(min(qa, qb)) >> uint(level), hi2 = uint2(max(qa, qb)) >> uint(level);
                uint mip = uint(level - 2);
                float near = min(min(tiles.read(lo2, mip).x, tiles.read(uint2(hi2.x, lo2.y), mip).x), min(tiles.read(uint2(lo2.x, hi2.y), mip).x, tiles.read(hi2, mip).x));
                if (max(da + db * mix(ia, ib, ta), da + db * mix(ia, ib, tb)) < near) { i += 7u; lo = tb; zp = 1.0f / mix(ia, ib, tb); continue; }
            }
        }
        float t = ALONG(AT(i)), iz = mix(ia, ib, t), zd = zt.read(uint2(clamp(pa + d * t + 0.5f, 0.0f, hi)));
        float zr = 1.0f / iz;
        if (da + db * iz > min(zd, 0.9999999f)) {
            float zs = view_z(zd, k), over = zr - zs;
            if (over > 0.0f && over < max(4.0f + 0.02f * zs, 1.3f * abs(zr - zp))) { hit = t; break; }
        }
        lo = t; zp = zr;
    }
    #undef AT
    #undef ALONG
    if (hit < 0.0f) return;
    float up = hit;
    for (uint i = 0; i < 5u; i++) {
        float t = 0.5f * (lo + up);
        if (1.0f / mix(ia, ib, t) > view_z(zt.read(uint2(clamp(pa + d * t + 0.5f, 0.0f, hi))), k)) up = t; else lo = t;
    }
    float2 ph = clamp(pa + d * up, 0.0f, hi);
    uint2 q = min(uint2(ph + 0.5f), k.size - 1u), gq = geo.read(q).xy;
    if (gq.y == 0u) return;
    float3 h = a + R * (len * up * ib / max(mix(ia, ib, up), 1e-9f));    // the ray at that depth
    if (abs(geo_z(gq) - h.z) > 6.0f + 0.03f * geo_z(gq) || dot(geo_normal(gq), R) > 0.1f) return;
    float2 uv = (ph + 0.5f) / float2(k.size), edge = min(uv, 1.0f - uv);
    float w = toward * saturate(min(edge.x, edge.y) * 9.0f) * (1.0f - smoothstep(0.65f, 1.0f, length(h - a) / k.maxd));
    // the lobe's width at the hit, in pixels of `scene`
    const float rough = max(length(even), 0.5f);                         // what the mean of the normals left out makes the reflection softer
    float px = min(sqrt(spread * spread + (1.0f - rough) / rough), 0.35f) * length(h - a) / h.z * k.proj.x * 0.5f * float(scene.get_width());
    float3 c = scene.sample(tri, uv, level(clamp(log2(max(px, 1.0f)), 0.0f, 5.0f))).rgb;
    out.write(float4(min(c, 8.0f) * w, w), g);
}

// Distance of the point at pixel p and depth z from the plane through v with the normal n: z times a linear function of p.
struct Plane {
    float a, d; float2 b;
    template <typename K> Plane(float3 v, float3 n, constant K &k)
    {
        float2 s = n.xy * float2(1.0f, -1.0f) / k.proj.xy;
        b = s * 2.0f / float2(k.size); a = n.z - s.x - s.y; d = dot(v, n);
    }
    float operator()(float2 p, float z) const { return z * (a + dot(b, p)) - d; }
};
kernel void ssr_accum(texture2d<float, access::read> now [[texture(0)]], texture2d<float> hist [[texture(1)]],
                      texture2d<float> zhist [[texture(2)]], texture2d<uint> geo [[texture(3)]],
                      texture2d<float, access::write> out [[texture(4)]], texture2d<float, access::write> zout [[texture(5)]],
                      texture2d<float, access::read> mat [[texture(6)]], texture2d<float, access::write> slant [[texture(7)]],
                      texture2d<float> bump [[texture(8)]], constant SR &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    uint2 p = min(g * k.div, k.size - 1u), gp = geo.read(p).xy;
    const float4 m = mat.read(p);
    zout.write(float4(gp.y == 0u ? 1.0e9f : geo_z(gp)), g);
    if (gp.y == 0u || !mirrors(m)) { out.write(float4(0.0f), g); slant.write(float4(0.0f), g); return; }
    const float3 at = geo_pos(float2(p), geo_z(gp), k), N = geo_normal(gp);
    const float away = 1.0f - saturate(dot(normalize(even_bump(bump, geo, int2(p), N, 0, 1)), -normalize(at)));
    slant.write(float4(max(away * away * away * away, 1.0f / 255.0f)), g);
    // A few rays find nothing where those next to them do. Unless the surface is a clean mirror, the mean over its nearest pixels is taken.
    const float side = 0.8f * (1.0f - smoothstep(0.7f, 0.95f, m.a));
    const bool own = ((g.x + g.y + k.frame) & 1u) == 0u;                 // this pixel has sent a ray in this frame
    float4 c = own ? max(now.read(g), 0.0f) : float4(0.0f);
    float n = own ? 1.0f : 0.0f;
    {
        const Plane beside(at, N, k);
        const float same = 1.0f / (0.5f + 0.004f * at.z);
        for (int i = 0; i < 4; i++) {                                    // the pixels with a ray: at the corners of one that has its own, else at the sides
            const int2 q = int2(g) + (own ? int2(i & 1, i >> 1) * 2 - 1 : (i < 2 ? int2(i * 2 - 1, 0) : int2(0, i * 2 - 5)));
            if (any(q < 0) || any(q >= int2(k.traced))) continue;
            const float4 s = now.read(uint2(q));
            if (s.a < 0.0f) continue;                                    // mirrors nothing
            const uint2 full = min(uint2(q) * k.div, k.size - 1u), o = geo.read(full).xy;
            if (dot(geo_normal(o), N) < 0.9f) continue;
            const float w = (own ? side : 1.0f) * exp(-abs(beside(float2(full), geo_z(o))) * same);
            c += s * w; n += w;
        }
        c = n > 0.01f ? c / n : 0.0f;
    }
    if (k.valid != 0u) {
        int2 top = int2(k.traced) - 1;
        float4 v = float4(geo_pos(float2(p), geo_z(gp), k), 1.0f);
        float3 q = float3(dot(k.prev[0], v), dot(k.prev[1], v), dot(k.prev[3], v));
        // the pixel p stands for the position (p / size); its texel in the history has its centre at (g + 0.5) / traced
        float2 uv = float2(q.x / q.z * 0.5f + 0.5f, 0.5f - q.y / q.z * 0.5f) + 0.5f / float2(k.traced);
        if (q.z > 0.0f && all(uv > 0.0f) && all(uv < 1.0f) && abs(zhist.sample(s_near, uv).r - q.z) < 1.0f + 0.02f * q.z) {
            float4 m1 = 0.0f, m2 = 0.0f;
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
                const int2 o = int2(x * 2 + (own ? 0 : (y & 1) * 2 - 1), y * 2);         // these have sent a ray as well
                float4 s = max(now.read(uint2(clamp(int2(g) + o, int2(0), top))), 0.0f);
                m1 += s; m2 += s * s;
            }
            m1 /= 9.0f;
            float4 dev = sqrt(max(m2 / 9.0f - m1 * m1, 0.0f)) * 1.5f + 0.004f;
            float moved = length((uv - 0.5f / float2(k.traced)) * float2(k.size) - float2(p));
            // without a ray of its own a clean mirror stays with what it had, which is sharper than its neighbors' mean
            const float fresh = own ? 1.0f : n > 0.01f ? max(side / 0.8f, 0.1f) : 0.0f;
            c = mix(clamp(hist.sample(lin, uv), m1 - dev, m1 + dev), c, fresh * mix(0.08f, 0.3f, saturate(moved / 12.0f)));
        }
    }
    out.write(c, g);
}

// ------------------------------------------------------------------------------------------------ onto the scene
// Ambient occlusion, indirect light and reflections go onto the scene in one pass. What the light and the rays read is the
// scene at half size in linear light, to which half_scene has already added the effects before them.
enum { ON_AO = 1, ON_GI = 2, ON_SSR = 4, ON_BOUNCE = 8, SHOW_AO = 16, SHOW_GI = 32, SHOW_SSR = 64, SHOW_MAT = 128, SHOW = 240, ON_GLOW = 256, ON_FAR = 512, ON_SWAP = 1024 };
struct AP {
    float4 proj;                    // as in GB
    float4 prev[4];                 // as in SR
    uint2 size, half_size, traced;  // screen, half size, size of the reflection textures
    uint div, on;                   // size / traced; what is on
    float light, mirror;            // strength of the indirect light and of the reflections
    float swap, passed;             // how much of the game's flat light takes the shape of the indirect light; seconds since the last frame
};
static float3 glow_at(texture2d<float, access::read> light, uint2 p, uint2 gp);
// The traced light as it reaches a surface that already has the light `direct`. It is to color the room, not to empty its shadows: where
// little of it arrives it gives less still, and what a lamp shines on hardly gets brighter.
constant float BOUNCE_TOE = 0.03f, BOUNCE_LIT = 1.5f, BOUNCE_COLOR = 1.55f;
static float3 bounced(float3 e, float strength, float3 direct)
{
    e *= strength;
    e = max(mix(float3(dot(e, float3(0.2126f, 0.7152f, 0.0722f))), e, BOUNCE_COLOR), 0.0f);          // the color of the light shows better
    const float m = max3(e.r, e.g, e.b);
    return e * (m / (m + BOUNCE_TOE)) / ((1.0f + 0.6f * m) * (1.0f + BOUNCE_LIT * max3(direct.r, direct.g, direct.b)));      // next to bright surfaces the light levels off
}
// The game brightens its rooms with a flat ambient light and with lamps without shadows (PointFill), which stand in for the light that walls
// throw back. That light is left as strong as it is, in all, but goes where the indirect light really goes: it gets weaker in a dark
// corner, and stronger and colored next to what a lamp shines on.
//   soft_fs    that light alone. It is drawn first and last: before the lamps, and after them
//   swap_sum   over the screen: the indirect light where that light is, and the whole picture before and after
//   swap_done  from it the mean indirect light, and the factor that keeps the picture as bright as it was. Both change slowly.
struct SwapSum { atomic_float soft[3], met[3], was[3], is[3], given[3], color, count; };
struct Swap { packed_float3 mean; float trust; packed_float3 scale; uint valid; };       // trust: 0 where next to no indirect light is known
constant float3 LUMA = float3(0.2126f, 0.7152f, 0.0722f);
constant float SOFT_MOST = 0.5f;                                         // no flat light is as bright; what is shines itself: screens, lamps
static float3 swap_ratio(float3 e, device const Swap &s, float part)
{
    const float3 mean = max(float3(s.mean), 1e-6f);
    const float3 x = mix(float3(dot(e, LUMA) / dot(mean, LUMA)), e / mean, 0.5f);
    return mix(float3(1.0f), clamp(pow(max(x, 0.0f), 0.75f), 0.5f, 2.2f) * float3(s.scale), s.trust * part);
}
// c, soft: gamma encoded, as the game adds up its lights
static float3 swapped(float3 c, float3 soft, float3 ratio)
{
    const float3 r = c + min(soft, c) * (pow(ratio, 1.0f / 2.2f) - 1.0f);
    const float m = max3(r.r, r.g, r.b), own = max3(c.r, c.g, c.b);
    return m > own && m > 0.8f ? r * (max(own, 0.8f + 0.15f * (1.0f - exp(-(m - 0.8f) / 0.15f))) / m) : r;
}
fragment float4 soft_fs(FV in [[stage_in]], texture2d<float, access::read> now [[texture(0)]], texture2d<float, access::read> albedo [[texture(1)]],
                        texture2d<float, access::read> base [[texture(2)]], texture2d<float, access::read> before_fill [[texture(3)]])
{
    const uint2 p = uint2(in.pos.xy);
    const float3 fill = now.read(p).rgb - before_fill.read(p).rgb;
    return float4(min(base.read(p).rgb, albedo.read(p).rgb * SOFT_MOST + 0.01f) + clamp(select(float3(0.0f), fill, isfinite(fill)), 0.0f, 2.0f), 1.0f);
}
kernel void swap_sum(texture2d<float, access::read> scene [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]], texture2d<float, access::read> light [[texture(2)]],
                     texture2d<float, access::read> albedo [[texture(3)]], texture2d<float, access::read> soft_light [[texture(4)]],
                     constant AP &k [[buffer(0)]], device const Swap &s [[buffer(1)]], device SwapSum &sum [[buffer(2)]], uint2 g [[thread_position_in_grid]])
{
    const uint2 p = g * 8u + 4u;
    if (any(p >= k.size)) return;
    const uint2 gp = geo.read(p).xy;
    if (gp.y == 0u || geo_held(gp)) return;
    float3 c = max(scene.read(p).rgb, 0.0f);
    c = min(select(float3(0.0f), c, isfinite(c)), 4.0f);
    const float3 e = light.read(p >> 1u).rgb, soft = soft_light.read(p).rgb, ratio = swap_ratio(e, s, k.swap);
    const float3 w = decode(min(soft, c)), was = decode(c), is = decode(swapped(c, soft, ratio)), given = w * ratio;
    for (uint i = 0; i < 3u; i++) {
        atomic_fetch_add_explicit(&sum.soft[i], w[i], memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.met[i], w[i] * e[i], memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.was[i], was[i], memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.is[i], is[i], memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.given[i], given[i], memory_order_relaxed);
    }
    atomic_fetch_add_explicit(&sum.color, dot(decode(albedo.read(p).rgb), LUMA), memory_order_relaxed);
    atomic_fetch_add_explicit(&sum.count, 1.0f, memory_order_relaxed);
}
static float3 swap_take(device atomic_float *a)
{
    float3 v;
    for (uint i = 0; i < 3u; i++) { v[i] = atomic_load_explicit(&a[i], memory_order_relaxed); atomic_store_explicit(&a[i], 0.0f, memory_order_relaxed); }
    return v;
}
kernel void swap_done(constant AP &k [[buffer(0)]], device Swap &s [[buffer(1)]], device SwapSum &sum [[buffer(2)]], uint g [[thread_position_in_grid]])
{
    const float3 soft = swap_take(sum.soft), met = swap_take(sum.met), was = swap_take(sum.was), is = swap_take(sum.is), given = swap_take(sum.given);
    const float color = atomic_load_explicit(&sum.color, memory_order_relaxed), n = atomic_load_explicit(&sum.count, memory_order_relaxed);
    atomic_store_explicit(&sum.color, 0.0f, memory_order_relaxed); atomic_store_explicit(&sum.count, 0.0f, memory_order_relaxed);
    const bool fresh = s.valid == 0u;
    if (fresh) { s.trust = 0.0f; s.scale = float3(1.0f); }
    if (n < 64.0f || min3(soft.r, soft.g, soft.b) < 1e-5f * n) { s.trust = max(s.trust - k.passed, 0.0f); return; }       // hardly any of that light in sight
    const float3 mean = met / soft, right = clamp((given + was - is) / max(given, 1e-6f), 0.5f, 2.0f);
    if (!all(isfinite(mean)) || !all(isfinite(right)) || !isfinite(color)) { s.valid = 0u; return; }
    s.mean = fresh ? mean : mix(float3(s.mean), mean, 1.0f - exp(-k.passed / 1.5f));
    const float level = dot(soft, LUMA) / max(color, 1e-4f * n);         // the flat light itself, without the color of the surfaces
    const float trust = smoothstep(0.02f, 0.3f, dot(float3(s.mean), LUMA) * k.light / max(level, 1e-5f));
    s.trust = mix(s.trust, trust, 1.0f - exp(-k.passed / 1.0f));
    s.scale = clamp(float3(s.scale) * mix(float3(1.0f), right, 1.0f - exp(-k.passed / 0.4f)), 0.4f, 2.5f);
    s.valid = 1u;
}
kernel void half_scene(texture2d<float> scene [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       texture2d<uint, access::read> geo [[texture(3)]],
                       texture2d<float> albedo [[texture(4)]], texture2d<float> light [[texture(5)]],
                       constant AP &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(g) + 0.5f) / float2(k.half_size);
    float3 c = max(scene.sample(lin, uv).rgb, 0.0f);
    c = min(select(float3(0.0f), c, isfinite(c)), 4.0f);
    c = decode(c);
    uint2 gg = geo.read(g, 1u).xy;
    if (gg.y != 0u && (k.on & ON_GI)) c += bounced(light.sample(lin, uv).rgb, k.light, c) * decode(albedo.sample(lin, uv).rgb);
    if (gg.y != 0u && (k.on & ON_BOUNCE)) {                              // what the surface received in the last frame: further bounces
        float4 h = float4(geo_pos(float2(g * 2u), geo_z(gg), k), 1.0f);
        float3 r = float3(dot(k.prev[0], h), dot(k.prev[1], h), dot(k.prev[3], h));
        float2 at = float2(r.x / r.z * 0.5f + 0.5f, 0.5f - r.y / r.z * 0.5f) + 0.5f / float2(k.half_size);
        if (r.z > 0.0f && all(at > 0.0f) && all(at < 1.0f)) {
            float4 b = light.sample(lin, at);
            if (abs(b.a - r.z) < 1.0f + 0.03f * r.z) {
                // with the light probes the light goes round the whole room: it has to get weaker with each bounce
                float3 a = 1.5f * decode(albedo.sample(lin, uv).rgb);
                c += min(b.rgb, 2.0f) * (k.on & ON_FAR ? min(a, 0.55f) : a);
            }
        }
    }
    out.write(float4(c, 1.0f), g);
}

fragment float4 apply_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> visibility [[texture(0)]],
                         texture2d<uint> geo [[texture(1)]], texture2d<float, access::read> light [[texture(2)]],
                         texture2d<float, access::read> albedo [[texture(3)]], texture2d<float, access::read> refl [[texture(4)]],
                         texture2d<float, access::read> mat [[texture(5)]], texture2d<float, access::read> glow [[texture(6)]], texture2d<float, access::read> slant [[texture(7)]],
                         texture2d<float, access::read> soft_light [[texture(8)]], constant AP &k [[buffer(0)]], device const Swap &swap [[buffer(1)]])
{
    const int2 p = int2(in.pos.xy);
    const uint2 g = geo.read(uint2(p)).xy;
    const float3 air = k.on & ON_GLOW ? glow_at(glow, uint2(p), g) : float3(0.0f);          // volumetric.metal
    if (g.y == 0u) return (k.on & SHOW) ? float4(0.0f, 0.0f, 0.0f, dst.a) : max3(air.r, air.g, air.b) < 2e-5f ? dst : float4(encode(decode(max(dst.rgb, 0.0f)) + air), dst.a);
    const float z = geo_z(g);
    const float3 v = geo_pos(float2(p), z, k), N = geo_normal(g);
    float3 c = max(dst.rgb, 0.0f);
    if (k.on & SHOW_AO) return float4(float3(visibility.read(uint2(p)).x), dst.a);       // ao_fs of lamps.metal applies it
    c = decode(c);
    const float same = 1.0f / (0.5f + 0.004f * z);                       // how far the samples may lie beside the surface
    const Plane beside(v, N, k);
    const bool lit = (k.on & ON_GI) != 0u;
    float4 m = 0.0f;
    if (k.on & ON_SSR) m = mat.read(uint2(p));
    if (k.on & SHOW_MAT) return m;
    const bool shines = mirrors(m);
    if (lit || shines) {
        // Both are at half size: the nearby samples that lie on the same surface. A pixel that has a sample of its own takes that one,
        // the others lie between two of them. Only where both belong to another surface the remaining two are read.
        const int2 b = p >> 1, top = int2(k.half_size) - 1, odd = p & 1;
        bool found = false;
        float3 sum = 0.0f; float n = 0.0f, slope = 0.0f, rn = 0.0f;
        float4 r = 0.0f;
        for (int i = 0; i < 4; i++) {
            if ((i == 1 && all(odd == 0)) || (i == 2 && (found || any(odd == 0)))) break;
            const uint2 q = uint2(min(b + (i == 0 ? int2(0) : i == 1 ? odd : i == 2 ? int2(1, 0) : int2(0, 1)), top));
            const float4 s = lit ? light.read(q) : float4(0.0f, 0.0f, 0.0f, geo_z(geo.read(q, 1u).xy));
            if (s.a <= 0.0f) continue;
            const float off = abs(beside(float2(q * 2u), s.a)) * same;
            found |= off < 1.0f;
            if (lit) {
                const float w = exp(-off) + 1e-4f;
                sum += s.rgb * w; n += w;
            }
            if (shines) {
                const float t = slant.read(q).x;
                if (t == 0.0f) continue;                                 // what mirrors nothing has no reflection to give
                const float w = saturate(1.0f - off) + 1e-5f;
                r += refl.read(q) * w; slope += t * w; rn += w;
            }
        }
        if (lit) {
            float3 e = n > 0.0f ? bounced(sum / n, k.light, c) : float3(0.0f);
            if (k.on & ON_AO) e *= mix(1.0f, saturate(visibility.read(uint2(p)).x), 0.85f);     // corners stay dark: the bounced light does not get there either
            if (k.on & SHOW_GI) return float4(encode(e), dst.a);
            if ((k.on & ON_SWAP) && n > 0.0f && !geo_held(g)) c = decode(swapped(max(dst.rgb, 0.0f), soft_light.read(uint2(p)).rgb, swap_ratio(sum / n, swap, k.swap)));
            c += e * decode(albedo.read(uint2(p)).rgb);
        }
        if (rn > 0.0f) {
            r /= rn;
            if (k.on & SHOW_SSR) return r;
            const float3 F = saturate(saturate(m.rgb) * mirror(m.a) * (0.22f + 0.78f * slope / rn) * k.mirror);
            c = c * (1.0f - F * r.a) + r.rgb * F;
        }
    }
    c += air;
    return float4(encode(c), dst.a);
}

// ------------------------------------------------------------------------------------------------ the lit scene before the effects
// The game adds up its lights without a limit, for a display that stopped at white. With more range than that, a wall next to a lamp, in the
// beam of the flashlight or in the light of a shot would be many times as bright as white, without any drawing left on it.
//   light   The scene divided by the color of the surface is the light on it. That is what is held back, so the surface keeps its drawing.
//           Nothing that is only lit gets brighter than white; that is left to what shines itself.
//   shade   The ambient occlusion has darkened the ambient light in full. In a corner a lamp is partly hidden as well, so some of it
//           is for all light.
//           Both only change what the lamps have added: a screen that shines itself is in the picture before them (base_fs), and stays as it is.
struct ST { float shade; uint on; float2 pad; };                         // on: 1 ambient occlusion, 2 hold the light back
fragment float4 base_fs(FV in [[stage_in]], texture2d<float, access::read> scene [[texture(0)]]) { return float4(clamp(scene.read(uint2(in.pos.xy)).rgb, 0.0f, 32.0f), 1.0f); }
fragment float4 settle_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> visibility [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]],
                          texture2d<float, access::read> albedo [[texture(2)]], texture2d<float, access::read> base [[texture(3)]], constant ST &k [[buffer(0)]])
{
    const uint2 p = uint2(in.pos.xy), g = geo.read(p).xy;
    if (g.y == 0u) return dst;
    float3 c = max(dst.rgb, 0.0f);
    c = select(float3(0.0f), min(c, 32.0f), isfinite(c));
    const float3 before = min(base.read(p).rgb, c);
    if (k.on & 2u) {
        const float3 a = albedo.read(p).rgb;
        const float own = max3(a.r, a.g, a.b), light = max3(c.r, c.g, c.b) / max(own, 0.2f);
        float3 held = c;
        if (light > 1.0f) { const float over = light - 1.0f; held *= (1.0f + 0.7f * over / (over + 0.7f)) / light; }
        const float m = max3(held.r, held.g, held.b);
        if (m > 0.75f) held *= (0.75f + 0.2f * (1.0f - exp(-(m - 0.75f) / 0.2f))) / m;
        // where no color of the surface is known, there is nothing to divide by
        c = max(mix(c, held, smoothstep(0.04f, 0.15f, own)), before);
    }
    // open surfaces keep all of the light: only corners, gaps and what lies on the floor get darker
    const float seen = visibility.read(p).x, open = saturate(seen / 0.85f), deep = mix(0.75f, 1.0f, saturate(seen / 0.6f));
    // deep: where things touch the light goes further down, without a wider dark edge around them
    if ((k.on & 1u) && !geo_held(g)) c = before + (c - before) * pow(mix(1.0f, open * open, k.shade), 1.0f / 2.2f) * deep;
    return float4(c, dst.a);
}

// ------------------------------------------------------------------------------------------------ the weapon before the camera
constant float HELD_DETAIL = 0.7f;                                    // how much of the normal map's detail the weapon's reflection shows
struct HA { float4 proj; uint2 size; uint on, fine; float radius, mirror, light, dark; };       // radius: how far surfaces shade each other
// Part of the image around a place that the weapon does not cover: it must not mirror its own dark outline
static float beside_weapon(texture2d<uint, access::read> geo, float2 uv, constant HA &k)
{
    float open = 0.0f;
    for (int i = 0; i < 16; i++) {
        float a = float(i) * 2.3999632f, r = sqrt((float(i) + 0.5f) / 16.0f) * 0.07f * float(k.size.y);
        open += geo_held(geo.read(uint2(clamp(int2(uv * float2(k.size) + float2(cos(a), sin(a)) * r), int2(0), int2(k.size) - 1))).xy) ? 0.0f : 0.0625f;
    }
    return smoothstep(0.3f, 1.0f, open);
}
// Alchemy ambient occlusion (McGuire et al. 2011): samples on a spiral, turned for each pixel
kernel void held_shade(texture2d<uint, access::read> geo [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       texture2d<float, access::read> color [[texture(2)]], constant HA &k [[buffer(0)]], uint2 p [[thread_position_in_grid]])
{
    if (color.read(p).a < 0.5f) return;                                  // not in the player's hands
    uint2 g = geo.read(p).xy;
    if (g.y == 0u) return;
    const float z = geo_z(g);
    const float3 v = geo_pos(float2(p), z, k), n = geo_normal(g);
    const float reach = min(k.radius * k.proj.y * 0.5f * float(k.size.y) / z, 0.14f * float(k.size.y)), turn = noise(p) * 6.2831853f, first = noise(p + 17u);
    float sum = 0.0f;
    const int N = 20;
    for (int i = 0; i < N; i++) {
        float r = (float(i) + first) / float(N), a = turn + float(i) * 2.3999632f;
        int2 q = int2(p) + int2(round(float2(cos(a), sin(a)) * (r * reach + 1.0f)));
        if (any(q < 0) || any(q >= int2(k.size))) continue;
        uint2 s = geo.read(uint2(q)).xy;
        if (s.y == 0u) continue;
        float3 d = geo_pos(float2(q), geo_z(s), k) - v;
        float l = dot(d, d);
        sum += max(dot(d, n) - 0.004f * z, 0.0f) / (l + 0.05f) * saturate(1.0f - l / (k.radius * k.radius)) * sqrt(l + 0.05f);
    }
    out.write(float4(saturate(1.0f - k.dark * sum / float(N))), p);
}
fragment float4 held_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> shade [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]],
                        texture2d<float> room [[texture(2)]], texture2d<float, access::read> albedo [[texture(3)]], texture2d<float, access::read> mat [[texture(4)]],
                        texture2d<float, access::read> bump [[texture(5)]], constant HA &k [[buffer(0)]])
{
    int2 p = int2(in.pos.xy), hi = int2(k.size) - 1;
    const float4 color = albedo.read(uint2(p));
    if (color.a < 0.5f) return dst;
    uint2 g = geo.read(uint2(p)).xy;
    if (g.y == 0u) return dst;
    const float z = geo_z(g);
    float open = 1.0f;
    if (k.on & 1u) {
        float sum = 0.0f, n = 0.0f;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
            uint2 q = uint2(clamp(p + int2(x, y), int2(0), hi)), s = geo.read(q).xy;
            float w = s.y != 0u && abs(geo_z(s) - z) < 0.03f * z && albedo.read(q).a > 0.5f ? 1.0f : 0.0f;
            sum += w * shade.read(q).x; n += w;
        }
        open = sum / max(n, 1.0f);
    }
    float3 c = decode(max(dst.rgb, 0.0f)) * mix(1.0f, open, 0.6f);       // a lamp shines into hollows that the light of the room does not reach
    if (k.on & 6u) {
        // The models have few faces: their normals are averaged over some distance, or each face would mirror something else.
        const float3 flat_n = geo_normal(g), to = normalize(geo_pos(float2(p), z, k));
        float3 n = flat_n;
        for (int i = 0; i < 16; i++) {
            float a = float(i) * 2.3999632f, r = sqrt((float(i) + 0.5f) / 16.0f) * 0.014f * float(k.size.y);
            uint2 s = geo.read(uint2(clamp(p + int2(float2(cos(a), sin(a)) * r), int2(0), hi))).xy;
            if (s.y == 0u || abs(geo_z(s) - z) > 0.06f * z) continue;
            float3 m = geo_normal(s);
            n += m * saturate(2.0f * dot(m, flat_n) - 0.6f);
        }
        n = normalize(n);
        // Where the room is out of sight, what lies in front stands for it: a mirror ball of the image.
        constexpr sampler lin(filter::linear, mip_filter::linear, address::clamp_to_edge);
        if (k.on & 2u) c += room.sample(lin, 0.5f + 0.4f * float2(n.x, -n.y), level(5.0f)).rgb * decode(color.rgb) * (k.light * open);
        float4 m = mat.read(uint2(p));
        if ((k.on & 4u) && mirrors(m)) {
            // the grooves and scratches of the normal map, turned with the face onto the averaged normal. A sharper mirror shows
            // the faces again unless the mean is taken once more, further out and compared with the first one instead of the face.
            float3 even = k.fine ? flat_n : n;                             // a fine model has the right normals itself
            for (int i = 0; i < 24 && !k.fine; i++) {
                float a = float(i) * 2.3999632f, d = sqrt((float(i) + 0.5f) / 24.0f), far = d * 0.022f * float(k.size.y);
                uint2 s = geo.read(uint2(clamp(p + int2(float2(cos(a), sin(a)) * far), int2(0), hi))).xy;
                if (s.y == 0u || !geo_held(s) || abs(geo_z(s) - z) > 0.06f * z) continue;
                float3 o = geo_normal(s);
                even += o * smoothstep(0.5f, 0.95f, dot(o, n)) * (1.0f - 0.8f * d * d);
            }
            even = normalize(even);
            const float3 b = normalize(reflect(reflect(geo_bumped(bump.read(uint2(p)).xy, flat_n, k.fine ? 1.0f : HELD_DETAIL), flat_n), normalize(flat_n + even)));
            const float3 r = reflect(to, b);
            float fresnel = pow(1.0f - saturate(dot(b, -to)), 4.0f);
            float3 F = saturate(saturate(m.rgb) * mirror(m.a) * (0.3f + 0.7f * fresnel) * k.mirror);
            // a guess at what is behind the player: neither sharp nor bright, and with half of its color
            const float sharp = smoothstep(0.35f, 0.75f, m.a);
            const float2 ball = 0.5f + 0.42f * float2(r.x, -r.y);
            float3 e = min(room.sample(lin, ball, level(mix(5.0f, 3.0f, sharp * beside_weapon(geo, ball, k)))).rgb, 0.7f);
            e = mix(float3(dot(e, float3(0.3f, 0.59f, 0.11f))), e, 0.5f);
            // What lies ahead is on the screen: the room is far away compared with the weapon, so the direction alone tells where.
            if (r.z > 0.05f) {
                const float2 at = r.xy / r.z * k.proj.xy, uv = 0.5f + 0.5f * float2(at.x, -at.y);
                const float2 in_view = 1.0f - smoothstep(0.7f, 1.0f, abs(at));
                float seen = in_view.x * in_view.y;
                if (seen > 0.0f) seen *= beside_weapon(geo, uv, k);
                if (seen > 0.0f) e = mix(e, min(room.sample(lin, uv, level(mix(5.0f, 2.0f, sharp))).rgb, 0.9f), seen);
            }
            c = c * (1.0f - 0.5f * F) + e * F * open;
        }
    }
    return float4(encode(c), dst.a);
}

// ------------------------------------------------------------------------------------------------ the light of gunfire
// What a shot or an explosion adds beyond the game's own light, which ends at light.w. The game adds lights without decoding them.
struct FL { float4 proj; uint2 size; float2 shift; float4 light, color; };     // color.w: how far it reaches here
fragment float4 flash_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> mask [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]],
                         texture2d<float, access::read> color [[texture(2)]], constant FL &k [[buffer(0)]])
{
    uint2 p = uint2(in.pos.xy);
    uint2 g = geo.read(p).xy;
    if (g.y == 0u) return dst;
    float3 l = k.light.xyz - geo_pos(float2(p) - k.shift, geo_z(g), k);
    float d = length(l), near = d / k.light.w, far = saturate(1.0f - (d * d) / (k.color.w * k.color.w));
    float facing = dot(geo_normal(g), l) / max(d, 1e-3f);
    if (far <= 0.0f || facing <= 0.0f) return dst;
    float fall = 0.3f * far * far / (1.0f + near * near) * smoothstep(0.2f, 1.0f, near);
    return float4(dst.rgb + color.read(p).rgb * k.color.rgb * (fall * facing * mask.read(p).x), dst.a);
}

// ------------------------------------------------------------------------------------------------ temporal MetalFX
// motion: from a pixel to its place in the last frame, 0..1; depth: 0 far away; mask: 1 where the last frames say nothing. Smoke, fire
// and sparks do not move with a surface: where what they add to the scene changes, the scaler is to trust the new frame.
kernel void scaler_prep(texture2d<float, access::read> motion [[texture(0)]], texture2d<float, access::read> now [[texture(1)]], texture2d<float, access::read> before [[texture(2)]],
                        texture2d<float> last [[texture(3)]], texture2d<float, access::write> added [[texture(4)]], texture2d<float, access::write> out [[texture(5)]],
                        texture2d<float, access::write> depth [[texture(6)]], texture2d<float, access::write> mask [[texture(7)]],
                        constant uint4 &k [[buffer(0)]], uint2 p [[thread_position_in_grid]])
{
    float4 m = motion.read(p);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {                // an edge moves with the surface in front
        float4 n = motion.read(uint2(clamp(int2(p) + int2(x, y), int2(0), int2(k.xy) - 1)));
        if (n.z < m.z) m = n;
    }
    float2 v = -m.xy;
    float trust = 0.0f;
    if (any(abs(v) > 1.0f) || m.w <= 0.0f) { v = 0.0f; trust = 1.0f; }
    if (k.z != 0u) {
        const float3 w = float3(0.299f, 0.587f, 0.114f);
        float a = dot(clamp(now.read(p).rgb, 0.0f, 4.0f), w), b = dot(clamp(before.read(p).rgb, 0.0f, 4.0f), w), more = a - b;
        added.write(float4(more), p);
        if (k.w != 0u && m.z > 90.0f) {                                          // not the weapon, which is drawn after them
            float was = last.sample(s_bloom, (float2(p) + 0.5f) / float2(k.xy) + v).x;
            trust = max(trust, 0.9f * saturate(4.0f * (abs(more - was) / (max(a, b) + 0.1f) - 0.08f)));
        }
    }
    out.write(float4(v, 0.0f, 0.0f), p);
    depth.write(float4(1.0f / max(m.z, 1.0f)), p);
    mask.write(float4(trust), p);
}

// ------------------------------------------------------------------------------------------------ dual Kawase bloom
// M. Bjorge, "Bandwidth-Efficient Rendering" (SIGGRAPH 2015): a chain of half-size passes down with 5 bilinear samples
// each, then up again with 8. The first pass keeps what is brighter than the threshold, with weights that stop single
// bright pixels from flickering (B. Karis).
struct BP { float2 texel, step; float threshold, knee, scale, pad; };    // 1 / size of the output; sample distance
static float3 bright(texture2d<float> t, float2 uv)
{
    float3 c = t.sample(s_bloom, uv).rgb;
    // For GT7 and HDR the scene has no upper limit. A lamp would feed the glow many times the light of a white surface, and disappear
    // in a white ball: white is the most that anything gives, as in the original's range.
    c = decode_near(select(float3(0.0f), clamp(c, 0.0f, 4.0f), isfinite(c)));
    return c / max(max3(c.r, c.g, c.b), 1.0f);
}
fragment float4 bloom_pre_fs(FV in [[stage_in]], texture2d<float> t [[texture(0)]], constant BP &k [[buffer(0)]])
{
    float2 uv = in.pos.xy * k.texel, o = k.step;
    float3 s[5];                                                         // the centre and four overlapping 2x2 boxes
    s[0] = 0.25f * (bright(t, uv + o * float2(-1, -1)) + bright(t, uv + o * float2(1, -1)) + bright(t, uv + o * float2(-1, 1)) + bright(t, uv + o));
    float3 a = bright(t, uv + o * float2(-2, -2)), b = bright(t, uv + o * float2(0, -2)), c = bright(t, uv + o * float2(2, -2));
    float3 d = bright(t, uv + o * float2(-2, 0)), e = bright(t, uv), f = bright(t, uv + o * float2(2, 0));
    float3 g = bright(t, uv + o * float2(-2, 2)), h = bright(t, uv + o * float2(0, 2)), i = bright(t, uv + o * float2(2, 2));
    s[1] = 0.25f * (a + b + d + e); s[2] = 0.25f * (b + c + e + f); s[3] = 0.25f * (d + e + g + h); s[4] = 0.25f * (e + f + h + i);
    float3 sum = 0.0f; float n = 0.0f;
    for (int j = 0; j < 5; j++) { float w = (j == 0 ? 0.5f : 0.125f) / (1.0f + max3(s[j].r, s[j].g, s[j].b)); sum += s[j] * w; n += w; }
    sum /= n;
    float m = max3(sum.r, sum.g, sum.b), soft = clamp(m - k.threshold + k.knee, 0.0f, 2.0f * k.knee);
    soft = soft * soft / (4.0f * k.knee + 1e-5f);
    return float4(sum * max(soft, m - k.threshold) / max(m, 1e-5f), 1.0f);
}
fragment float4 bloom_down_fs(FV in [[stage_in]], texture2d<float> t [[texture(0)]], constant BP &k [[buffer(0)]])
{
    float2 uv = in.pos.xy * k.texel, h = k.step;
    return (t.sample(s_bloom, uv) * 4.0f + t.sample(s_bloom, uv - h) + t.sample(s_bloom, uv + h) +
            t.sample(s_bloom, uv + float2(h.x, -h.y)) + t.sample(s_bloom, uv + float2(-h.x, h.y))) / 8.0f;
}
static float3 bloom_up8(texture2d<float> t, float2 uv, float2 h)
{
    float3 s = t.sample(s_bloom, uv + float2(-2.0f * h.x, 0)).rgb + t.sample(s_bloom, uv + float2(2.0f * h.x, 0)).rgb +
               t.sample(s_bloom, uv + float2(0, -2.0f * h.y)).rgb + t.sample(s_bloom, uv + float2(0, 2.0f * h.y)).rgb;
    s += 2.0f * (t.sample(s_bloom, uv + h).rgb + t.sample(s_bloom, uv - h).rgb + t.sample(s_bloom, uv + float2(h.x, -h.y)).rgb + t.sample(s_bloom, uv + float2(-h.x, h.y)).rgb);
    return s / 12.0f;
}
fragment float4 bloom_up_fs(FV in [[stage_in]], texture2d<float> t [[texture(0)]], constant BP &k [[buffer(0)]])
{
    return float4(bloom_up8(t, in.pos.xy * k.texel, k.step), 0.0f);
}
fragment float4 bloom_add_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float> t [[texture(0)]], constant BP &k [[buffer(0)]])
{
    float3 c = select(float3(0.0f), clamp(dst.rgb, 0.0f, 32.0f), isfinite(dst.rgb));
    return float4(encode(decode(c) + bloom_up8(t, in.pos.xy * k.texel, k.step) * k.scale), dst.a);
}

// ------------------------------------------------------------------------------------------------ HDR calibration image
// Left: a square as bright as the display can show, in it a disc at the chosen peak and a ring at 3/4 of it. When the peak is
// set to what the display can do the disc just disappears and the ring stays visible. Right: a bar of paper white, the white
// of the menus, above the gray steps of the game's image. Below: the text, drawn by gp_enhance.m.
struct CB { float2 origin, size; float peak, paper; };                    // in pixels; EDR units
fragment float4 calib_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float> text [[texture(0)]], constant CB &k [[buffer(0)]])
{
    float2 q = (in.pos.xy - k.origin) / k.size.y;                        // 1 = the height of the panel
    float aspect = k.size.x / k.size.y;
    if (any(q < 0.0f) || q.x > aspect || q.y > 1.0f) return dst;
    float3 c = 0.0f;                                                     // EDR units: 1 = the display's SDR white
    if (q.x < 0.006f || q.y < 0.006f || q.x > aspect - 0.006f || q.y > 0.994f) c = 0.35f * k.paper;
    else if (q.y > 0.68f) c = text.sample(s_bloom, float2(q.x / aspect, (q.y - 0.68f) / 0.32f)).rgb * k.paper;
    else if (all(q > 0.06f) && all(q < float2(0.66f))) {
        float r = length(q - 0.36f) / 0.6f;
        c = r < 0.11f ? k.peak : abs(r - 0.30f) < 0.035f ? 0.75f * k.peak : 64.0f;
    } else if (q.x > 0.74f && q.x < aspect - 0.06f && q.y > 0.06f && q.y < 0.66f) {
        float x = (q.x - 0.74f) / (aspect - 0.80f);
        c = q.y < 0.34f ? k.paper : q.y < 0.38f ? 0.0f : decode(float3((floor(x * 8.0f) + 1.0f) / 8.0f)).r * k.paper;
    }
    return float4(encode(c / k.paper), 1.0f);
}

// ------------------------------------------------------------------------------------------------ GT7 tone mapping
// 1.0 = 100 cd/m^2 (the reference luminance of the frame buffer); 2.5 = SDR paper white, 250 cd/m^2
static float gt_ss(float x, float e0, float e1)
{
    float t = (x - e0) / (e1 - e0);
    if (x < e0) return 0.0f;
    if (x > e1) return 1.0f;
    return t * t * (3.0f - 2.0f * t);
}
static float gt_curve(float x, float peak)      // GTToneMappingCurveV2 with the parameters of GT7
{
    // The reference toe strength is 1.280. It adds contrast to scene-referred images; F.E.A.R.'s frames already have their
    // final contrast, and that toe would halve the brightness of its many dark areas. 1.22 with the brighter
    // middle tones below deepens the blacks a little and keeps the dark areas readable.
    const float alpha = 0.25f, mid = 0.538f, lin = 0.444f, toe = 1.22f;
    float k = (lin - 1.0f) / (alpha - 1.0f);
    float ka = peak * lin + peak * k, kb = -peak * k * exp(lin / k), kc = -1.0f / (k * peak);
    if (x < 0.0f) return 0.0f;
    float wl = gt_ss(x, 0.0f, mid), wt = 1.0f - wl;
    if (x < lin * peak) return wt * (mid * pow(x / mid, toe)) + wl * x;
    return ka + kb * exp(x * kc);
}
static float pq_eotf(float n)
{
    const float m1 = 0.1593017578125f, m2 = 78.84375f, c1 = 0.8359375f, c2 = 18.8515625f, c3 = 18.6875f;
    float np = pow(clamp(n, 0.0f, 1.0f), 1.0f / m2);
    return pow(max(np - c1, 0.0f) / (c2 - c3 * np), 1.0f / m1) * 100.0f;
}
static float pq_inv(float v)
{
    const float m1 = 0.1593017578125f, m2 = 78.84375f, c1 = 0.8359375f, c2 = 18.8515625f, c3 = 18.6875f;
    float ym = pow(max(v / 100.0f, 0.0f), m1);
    return exp2(m2 * (log2(c1 + c2 * ym) - log2(1.0f + c3 * ym)));
}
static float3 to_ictcp(float3 c)                // from linear Rec.2020
{
    float l = pq_inv((c.r * 1688.0f + c.g * 2146.0f + c.b * 262.0f) / 4096.0f);
    float m = pq_inv((c.r * 683.0f + c.g * 2951.0f + c.b * 462.0f) / 4096.0f);
    float s = pq_inv((c.r * 99.0f + c.g * 309.0f + c.b * 3688.0f) / 4096.0f);
    return float3((2048.0f * l + 2048.0f * m) / 4096.0f, (6610.0f * l - 13613.0f * m + 7003.0f * s) / 4096.0f,
                  (17933.0f * l - 17390.0f * m - 543.0f * s) / 4096.0f);
}
static float3 from_ictcp(float3 i)
{
    float l = pq_eotf(i.x + 0.00860904f * i.y + 0.11103f * i.z);
    float m = pq_eotf(i.x - 0.00860904f * i.y - 0.11103f * i.z);
    float s = pq_eotf(i.x + 0.560031f * i.y - 0.320627f * i.z);
    return max(float3(3.43661f * l - 2.50645f * m + 0.0698454f * s, -0.79133f * l + 1.9836f * m - 0.192271f * s,
                      -0.0259499f * l - 0.0989137f * m + 1.12486f * s), 0.0f);
}
static float3 gt7(float3 rgb, float target, float target_i)     // GT7ToneMapping::applyToneMapping; target_i: I of ICtCp of the target
{
    float3 ucs = to_ictcp(rgb);
    float3 sk = float3(gt_curve(rgb.r, target), gt_curve(rgb.g, target), gt_curve(rgb.b, target));
    float cs = 1.0f - gt_ss(ucs.x / target_i, 0.98f, 1.16f);
    float3 sc = from_ictcp(float3(to_ictcp(sk).x, ucs.y * cs, ucs.z * cs));
    return min(mix(sk, sc, 0.6f), float3(target));
}

constant float GT7_GAIN = 1.4f, GT7_WHITE = 0.95f, GT7_CONTRAST = 1.0f, GT7_COLOR = 1.15f;
// A lit wall stays below HDR_FROM (settle_fs), so the light of the flashlight or of a shot never makes it glow. HDR_MOST: times white
constant float HDR_FROM = 0.88f, HDR_TO = 1.3f, HDR_COLOR = 0.35f, HDR_MOST = 3.0f;
struct TM { uint gt7, hdr; float headroom, white; BP bloom; };           // white: see gt7(); bloom.scale 0: none
// The scene (gamma encoded, lights added without a limit) to the displayable range: 0..1, or 0..headroom for HDR.
// 1.0 stays the display's SDR white, on which the game draws its HUD afterwards.
fragment float4 tonemap_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]], texture2d<float> glow [[texture(1)]], constant TM &k [[buffer(0)]])
{
    float3 c = t.read(uint2(in.pos.xy)).rgb;
    c = select(float3(0.0f), clamp(c, 0.0f, 32.0f), isfinite(c));
    c = decode(c);
    if (k.bloom.scale > 0.0f) {
        float3 g = bloom_up8(glow, in.pos.xy * k.bloom.texel, k.bloom.step) * k.bloom.scale;
        // GT7 is given a brighter image (below), the glow is not to grow with it. Where it is strongest it is held back: one sees what
        // is in front of a lamp, such as the wires of its cage.
        if (k.gt7 != 0u) {
            g /= GT7_GAIN; g /= 1.0f + 0.5f * max3(g.r, g.g, g.b);
            // Film glows red around a lamp, where its light comes back from behind. The glow as a whole stays as bright.
            const float much = dot(g, float3(0.2126f, 0.7152f, 0.0722f));
            g = mix(g, much * float3(2.08f, 0.75f, 0.31f), 0.3f * saturate(4.0f * much));
        }
        c += g / (1.0f + 2.0f * max3(c.r, c.g, c.b));                    // what is bright itself keeps its drawing
    }
    // The game was made for 0..1 and hardly draws anything above it. With HDR, what shines or mirrors a lamp (lamps, screens, sparks, muzzle
    // flashes, highlights) rises into the range that the display has above white, the more the brighter it is, and gets the colors that lie
    // outside of sRGB. All else is the picture without HDR, to the last bit: HDR is not a brighter picture.
    const float3 Y = float3(0.2126f, 0.7152f, 0.0722f);
    const float peak = k.hdr != 0u ? k.headroom : 1.0f, m = max3(c.r, c.g, c.b), shine = peak > 1.01f ? smoothstep(HDR_FROM, HDR_TO, m) : 0.0f;
    float3 above = 0.0f;
    if (shine > 0.0f) above = mix(float3(dot(c, Y)), c, 1.0f + HDR_COLOR * shine) * mix(1.0f, min(peak, HDR_MOST), shine);
    if (k.gt7 != 0u) {
        const float3x3 to2020 = float3x3(float3(0.6274040f, 0.0690970f, 0.0163916f), float3(0.3292820f, 0.9195400f, 0.0880132f),
                                         float3(0.0433136f, 0.0113612f, 0.8955950f));
        const float3x3 to709 = float3x3(float3(1.6604910f, -0.1245505f, -0.0181508f), float3(-0.5876411f, 1.1328999f, -0.1005789f),
                                        float3(-0.0728499f, -0.0083494f, 1.1187297f));
        // The look of film: what is dark gets deeper, what is lit stands out, and colors are fuller.
        const float light = dot(c, Y);
        c = max(mix(float3(light), c, GT7_COLOR), 0.0f) * pow(clamp(light / 0.18f, 0.3f, 1.0f), GT7_CONTRAST - 1.0f);
        // The middle tones go up into the curve, what is almost white less so: a lit white wall would lose its drawing.
        c = saturate(to709 * gt7(to2020 * c * mix(GT7_GAIN, GT7_WHITE, smoothstep(0.2f, 0.9f, m)) * 2.5f, 2.5f, pq_inv(2.5f)) / 2.5f);
        // The foot of the curve takes light from what is dark already. The game's shadows are as dark as they are meant to be.
        const float got = dot(c, Y);
        if (light < 0.15f && got < light) c *= min(light / max(got, 1e-6f), 4.0f);
        if (shine > 0.0f) above = to709 * gt7(max(to2020 * above, 0.0f) * 2.5f, 2.5f * peak, k.white) / 2.5f;
    } else {
        c = saturate(c);
        const float n = max3(above.r, above.g, above.b);
        if (n > 1.0f) above *= (1.0f + (peak - 1.0f) * (1.0f - exp(-(n - 1.0f) / (peak - 1.0f)))) / n;
    }
    if (shine > 0.0f) c = mix(c, max(above, c), shine);
    return float4(encode(c), 1.0f);
}
