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

constexpr sampler s_near(filter::nearest, address::clamp_to_edge);
constexpr sampler s_cmp(filter::linear, address::clamp_to_edge, compare_func::less_equal);

// ------------------------------------------------------------------------------------------------ PCSS
struct PC {
    float4 proj;                    // x scale, y scale, a, b: depth = a + b / view z
    float4 m[3];                    // view space -> light space (point: world axes, origin at the light;
                                    //   directional: texture u, v and depth 0..1)
    float near, far, range, light;  // near and far plane of the cube faces, the light's radius of influence, its size
    uint2 origin, size;             // first pixel of the dispatch, size of the screen
    uint blockers, taps; float texel, limit;   // samples; 1 / map size; largest penumbra (point: of the distance)
    float4 unit;                    // directional: 1 / length of the rows of m (world units per u, v, depth)
    uint2 last;                     // point: the last cell of pcss_search
    float shift, pad;               // SMAA T2x: the scene is drawn this many pixels further right and down
};

// Shadows compare distances closely, for them the shift counts.
template <typename K> static float shift_of(constant K &k) { return 0.0f; }
static float shift_of(constant PC &k) { return k.shift; }

template <typename K> static float3 view_pos(depth2d<float, access::read> zt, int2 p, constant K &k)
{
    p = clamp(p, int2(0), int2(k.size) - 1);
    float z = min(zt.read(uint2(p)), 0.9999999f);
    float w = k.proj.w / (z - k.proj.z);
    // Direct3D 9 puts the pixel centre at the integer position
    float2 at = float2(p) - shift_of(k), ndc = float2(at.x / float(k.size.x) * 2.0f - 1.0f, 1.0f - at.y / float(k.size.y) * 2.0f);
    return float3(ndc * w / k.proj.xy, w);
}
static float3 to_light(float3 v, constant PC &k)
{
    float4 h = float4(v, 1.0f);
    return float3(dot(k.m[0], h), dot(k.m[1], h), dot(k.m[2], h));
}
// Two edges of the surface at the pixel. Depth is linear in screen space across a plane, so of the two sides the one whose
// two pixels extrapolate to this pixel's depth lies on the same surface; the nearer one can belong to the other side of a crease.
template <typename K> static float off_plane(depth2d<float, access::read> zt, int2 p, int2 d, float z, constant K &k)
{
    int2 hi = int2(k.size) - 1;
    int2 q = p + 2 * d;
    if (any(q < 0) || any(q > hi)) return 1.0e9f;
    return abs(2.0f * zt.read(uint2(p + d)) - zt.read(uint2(q)) - z);
}
template <typename K> static void surface(depth2d<float, access::read> zt, int2 p, float3 v, constant K &k, thread float3 &dx, thread float3 &dy)
{
    float z = zt.read(uint2(p));
    int2 x = int2(1, 0), y = int2(0, 1);
    dx = off_plane(zt, p, -x, z, k) < off_plane(zt, p, x, z, k) ? v - view_pos(zt, p - x, k) : view_pos(zt, p + x, k) - v;
    dy = off_plane(zt, p, -y, z, k) < off_plane(zt, p, y, z, k) ? v - view_pos(zt, p - y, k) : view_pos(zt, p + y, k) - v;
}
static float noise(uint2 p) { return fract(52.9829189f * fract(dot(float2(p), float2(0.06711056f, 0.00583715f)))); }
static float2 disk(uint i, uint n, float turn)
{
    float a = float(i) * 2.3999632f + turn, r = sqrt((float(i) + 0.5f) / float(n));
    return float2(cos(a), sin(a)) * r;
}

// a penumbra a few texels wide needs few samples: each one already averages 2x2 texels
static uint tap_count(float texels, constant PC &k) { return clamp(uint(texels * 8.0f), min(12u, k.taps), k.taps); }

static float cube_distance(depthcube<float> map, float3 d, constant PC &k)     // of the nearest caster along d
{
    float z = map.sample(s_near, d);
    float zl = k.near * k.far / (k.far - z * (k.far - k.near));
    float3 a = abs(d);
    return z >= 1.0f ? 1.0e9f : zl * length(d) / max3(a.x, a.y, a.z);
}

// the direction of the centre of the map's texel that q falls into
static float3 texel_centre(float3 q, constant PC &k)
{
    float3 a = abs(q), s = q / max3(a.x, a.y, a.z);
    float3 c = (floor((s * 0.5f + 0.5f) / k.texel) + 0.5f) * k.texel * 2.0f - 1.0f;
    return normalize(select(c, s, abs(s) > 0.999999f));
}

// a pixel as the light sees it
struct LP { float3 P, N, dir, T, B; float dr, pd, bias, turn, z; bool plane; float known; };       // known: 0 or 1 when nothing has to be searched
static LP lit_point(depth2d<float, access::read> zt, uint2 p, constant PC &k)
{
    LP o;
    o.known = 1.0f; o.z = 1.0e9f;
    if (zt.read(p) >= 1.0f) return o;
    float3 v = view_pos(zt, int2(p), k);
    o.P = to_light(v, k); o.dr = length(o.P); o.z = v.z;
    if (o.dr >= k.range || o.dr < 1e-3f) return o;                               // the light does not reach it
    float3 ex, ey;
    surface(zt, int2(p), v, k, ex, ey);
    float3 nv = normalize(cross(ex, ey));
    if (dot(nv, v) > 0.0f) nv = -nv;                                             // toward the camera
    o.N = float3(dot(k.m[0].xyz, nv), dot(k.m[1].xyz, nv), dot(k.m[2].xyz, nv));
    o.dir = o.P / o.dr;
    float facing = -dot(o.N, o.dir);
    o.known = 0.0f;
    if (facing < -0.1f) return o;                                                // turned away from the light
    o.known = -1.0f;
    o.plane = facing > 0.05f;
    o.pd = dot(o.N, o.P);
    o.T = normalize(abs(o.dir.y) < 0.9f ? cross(o.dir, float3(0, 1, 0)) : cross(o.dir, float3(1, 0, 0))); o.B = cross(o.dir, o.T);
    o.turn = noise(p) * 2.0f * M_PI_F;
    // Compared where the map was sampled (texel_centre), the surface needs no allowance for its slope. With one, casters
    // just in front of a surface would be missed.
    float c = clamp(facing, 0.15f, 1.0f), slope = sqrt(1.0f - c * c) / c;
    o.bias = o.plane ? (0.03f + 0.0002f * (o.dr + v.z)) / max(facing, 0.1f) : 0.6f + o.dr * 2.0f * k.texel * (0.75f + slope);
    return o;
}
// distance of the caster in front of the surface at an offset from the pixel; negative: none
static float caster(depthcube<float> map, thread const LP &o, float2 at, constant PC &k)
{
    float3 q = o.P + o.T * at.x + o.B * at.y, h = o.plane ? texel_centre(q, k) : q;
    float tr = o.plane ? clamp(o.pd / min(dot(o.N, h), -0.02f), 0.6f * o.dr, 1.5f * o.dr) : length(q);
    float tb = cube_distance(map, h, k);
    // the plane comes from the depth buffer: a small error of its slope grows with the distance from the pixel
    return tb < tr - o.bias - (o.plane ? 0.012f * length(at) : 0.0f) ? tb : -1.0f;
}
static float search_radius(float dr, constant PC &k) { float ns = 0.15f * dr; return min(k.light * (dr - ns) / ns, k.limit * dr); }
// The blocker search: the part of the map through which the light's area can be seen from the pixel.
// x: 1 fully lit, 0 in the umbra, else between; y: mean distance of the casters, negative: none
static float2 blockers(depthcube<float> map, thread const LP &o, constant PC &k)
{
    float rs = search_radius(o.dr, k), sum = 0.0f, n = 0.0f;
    for (uint i = 0; i < k.blockers; i++) {
        float t = caster(map, o, disk(i, k.blockers, o.turn) * rs, k);
        if (t >= 0.0f) { sum += t; n += 1.0f; }
    }
    return float2(1.0f - n / float(k.blockers), n > 0.0f ? sum / n : -1.0f);
}

// The search runs for one pixel of each 2x2. Most of the screen is fully lit or in the umbra: there pcss_point has nothing to filter.
kernel void pcss_search(depth2d<float, access::read> zt [[texture(0)]], depthcube<float> map [[texture(1)]],
                        texture2d<float, access::write> out [[texture(2)]], constant PC &k [[buffer(0)]],
                        uint2 g [[thread_position_in_grid]])
{
    uint2 cell = g + k.origin / 2u;
    LP o = lit_point(zt, min(cell * 2u, k.size - 1u), k);
    float2 b = o.known >= 0.0f ? float2(o.known, -1.0f) : blockers(map, o, k);
    out.write(float4(b, min(o.z, 6.0e4f), 0.0f), cell);
}

kernel void pcss_point(depth2d<float, access::read> zt [[texture(0)]], depthcube<float> map [[texture(1)]],
                       texture2d<float, access::write> mask [[texture(2)]], texture2d<float, access::read> found [[texture(3)]],
                       constant PC &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    uint2 p = g + k.origin;
    LP o = lit_point(zt, p, k);
    if (o.known >= 0.0f) { mask.write(float4(o.known), p); return; }
    float low = 1.0f, high = 0.0f, sum = 0.0f, n = 0.0f;
    int2 first = int2(k.origin / 2u), last = int2(k.last), at = int2(p / 2u);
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
    if (low == 1.0f || high == 0.0f) { mask.write(float4(low), p); return; }
    float zo = max(sum / n, k.near);
    float radius = clamp(k.light * (o.dr - zo) / zo, o.dr * 1.5f * k.texel, search_radius(o.dr, k));
    uint taps = tap_count(radius / (o.dr * 2.0f * k.texel), k);
    float lit = 0.0f;
    for (uint i = 0; i < taps; i++) lit += caster(map, o, disk(i, taps, o.turn) * radius, k) < 0.0f ? 1.0f : 0.0f;
    mask.write(float4(lit / float(taps)), p);
}

kernel void pcss_directional(depth2d<float, access::read> zt [[texture(0)]], depth2d<float> map [[texture(1)]],
                             texture2d<float, access::write> mask [[texture(2)]], constant PC &k [[buffer(0)]],
                             uint2 g [[thread_position_in_grid]])
{
    uint2 p = g + k.origin;
    if (zt.read(p) >= 1.0f) { mask.write(float4(1.0f), p); return; }
    float3 v = view_pos(zt, int2(p), k), P = to_light(v, k);
    if (any(P.xy < 0.0f) || any(P.xy > 1.0f) || P.z < 0.0f || P.z > 1.0f) { mask.write(float4(1.0f), p); return; }
    float3 ex, ey;
    surface(zt, int2(p), v, k, ex, ey);
    // the receiver's plane in light space: depth as a function of u and v
    float3 lx = float3(dot(k.m[0].xyz, ex), dot(k.m[1].xyz, ex), dot(k.m[2].xyz, ex));
    float3 ly = float3(dot(k.m[0].xyz, ey), dot(k.m[1].xyz, ey), dot(k.m[2].xyz, ey));
    float3 n3 = cross(lx * k.unit.xyz, ly * k.unit.xyz);                         // in world units
    float2 grad = abs(n3.z) > 0.08f * length(n3) ? -n3.xy / n3.z : float2(0.0f);  // depth change per unit
    float dr = P.z * k.unit.z;
    float turn = noise(p) * 2.0f * M_PI_F;
    float texel = max(k.unit.x, k.unit.y) * k.texel;
    float bias = 0.6f + texel * (0.75f + min(length(grad), 6.0f));
    float rs = min(k.light * dr, k.limit);
    float sum = 0.0f, n = 0.0f;
    for (uint i = 0; i < k.blockers; i++) {
        float2 o = disk(i, k.blockers, turn) * rs;
        float zb = map.sample(s_near, P.xy + o / k.unit.xy) * k.unit.z;
        if (zb < dr + dot(grad, o) - bias) { sum += zb; n += 1.0f; }
    }
    if (n == 0.0f || n == float(k.blockers)) { mask.write(float4(n == 0.0f ? 1.0f : 0.0f), p); return; }
    float radius = clamp(k.light * (dr - sum / n), 1.5f * texel, rs);             // parallel light: angle x distance
    uint taps = tap_count(radius / texel, k);
    float lit = 0.0f;
    for (uint i = 0; i < taps; i++) {
        float2 o = disk(i, taps, turn) * radius;
        lit += map.sample_compare(s_cmp, P.xy + o / k.unit.xy, (dr + dot(grad, o) - bias) / k.unit.z);
    }
    mask.write(float4(lit / float(taps)), p);
}

// ------------------------------------------------------------------------------------------------ full-screen passes
struct FV { float4 pos [[position]]; };
vertex FV full_vs(uint vid [[vertex_id]])
{
    float2 p = float2((vid << 1) & 2, vid & 2);
    FV o; o.pos = float4(p * 2.0f - 1.0f, 0.0f, 1.0f); return o;
}
fragment float4 copy_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]], constant float &scale [[buffer(0)]]) { return t.read(uint2(in.pos.xy)) * scale; }
// multiplies the scene (gamma encoded) by the visibility (linear light). The filter of CORTAO takes every third pixel; the mean
// of the 3x3 pixels at the same depth (packed: view depth, 0 at the sky) removes the grid that this leaves.
fragment float4 ao_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]], texture2d<uint, access::read> packed [[texture(1)]])
{
    int2 p = int2(in.pos.xy), hi = int2(t.get_width(), t.get_height()) - 1;
    float z = as_type<float>(packed.read(uint2(p)).r), sum = 0.0f, n = 0.0f;
    if (z <= 0.0f) return float4(1.0f);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        uint2 q = uint2(clamp(p + int2(x, y), int2(0), hi));
        if (abs(as_type<float>(packed.read(q).r) - z) > 0.02f * z) continue;
        sum += t.read(q).r; n += 1.0f;
    }
    return float4(float3(pow(saturate(sum / n), 1.0f / 2.2f)), 1.0f);
}

static float3 decode(float3 c) { return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f); }
static float3 encode(float3 c)                  // sRGB, continued above 1 and mirrored below 0
{
    float3 a = abs(c);
    return sign(c) * select(1.055f * pow(a, 1.0f / 2.4f) - 0.055f, a * 12.92f, a <= 0.0031308f);
}

// ------------------------------------------------------------------------------------------------ screen-space reflections
// The game's materials have a specular map (color of the mirrored light) and a gloss (the exponent of the highlight).
// The game uses them for its lights only; here the same surfaces also mirror the scene on the screen.
//   ssr_trace   one ray per pixel (or per 2x2 pixels) through the depth buffer, refined by bisection. The color comes from
//               a mip level of the scene as wide as the lobe of the surface at the hit.
//   ssr_accum   mean over the last frames, at the place the surface had then, limited to what this frame sees around it
//   ssr_fs      adds the result to the scene: Fresnel term, specular color, gloss
// The march and the history follow the author's port of Singularity (d3d9_enhance.m), rewritten for these inputs.
struct SR {
    float4 proj;                    // as in PC
    float4 prev[4];                 // view space -> clip space of the last frame (rows)
    uint2 size, traced;             // screen, size of the reflection textures
    uint div, steps, frame, valid;  // size / traced; valid: there is a last frame
    float maxd, strength, pad1, pad2;
};
static float gloss_power(float a) { return exp2(a * 8.0f) - 1.0f; }
static float mirror(float a) { return smoothstep(0.24f, 0.64f, a); }                 // exponent 3: nothing, 34: all
template <typename K> static float view_z(float z, constant K &k) { return k.proj.w / (min(z, 0.9999999f) - k.proj.z); }
static float2 to_pixel(float3 v, constant SR &k)
{
    float2 n = v.xy * k.proj.xy / v.z;
    return float2(n.x * 0.5f + 0.5f, 0.5f - n.y * 0.5f) * float2(k.size);
}
template <typename K> static float3 normal_at(depth2d<float, access::read> zt, int2 p, float3 v, constant K &k)
{
    float3 ex, ey;
    surface(zt, p, v, k, ex, ey);
    float3 n = normalize(cross(ex, ey));
    return dot(n, v) > 0.0f ? -n : n;
}

kernel void ssr_trace(depth2d<float, access::read> zt [[texture(0)]], texture2d<float> scene [[texture(1)]],
                      texture2d<float, access::read> mat [[texture(2)]], texture2d<float, access::write> out [[texture(3)]],
                      constant SR &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler tri(filter::linear, mip_filter::linear, address::clamp_to_edge);
    out.write(float4(0.0f), g);
    int2 p = min(int2(g * k.div), int2(k.size) - 1);
    float4 m = mat.read(uint2(p));
    float z = zt.read(uint2(p));
    if (z >= 1.0f || max3(m.r, m.g, m.b) * mirror(m.a) < 0.02f) return;
    float3 v = view_pos(zt, p, k), N = normal_at(zt, p, v, k), I = normalize(v), R = reflect(I, N);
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
    for (uint i = 0; i < k.steps; i++) {
        float f = (float(i) + jit + 0.05f) / float(k.steps), t = t0 + (tmax - t0) * f * mix(f, 1.0f, 0.35f);
        float zr = 1.0f / mix(ia, ib, t);
        float zs = view_z(zt.read(uint2(clamp(pa + d * t + 0.5f, 0.0f, hi))), k);
        float over = zr - zs;
        if (over > 0.0f && over < max(4.0f + 0.02f * zs, 1.3f * abs(zr - zp))) { hit = t; break; }
        lo = t; zp = zr;
    }
    if (hit < 0.0f) return;
    float up = hit;
    for (uint i = 0; i < 5u; i++) {
        float t = 0.5f * (lo + up);
        if (1.0f / mix(ia, ib, t) > view_z(zt.read(uint2(clamp(pa + d * t + 0.5f, 0.0f, hi))), k)) up = t; else lo = t;
    }
    float2 ph = clamp(pa + d * up, 0.0f, hi);
    int2 q = int2(ph + 0.5f);
    q = min(q, int2(k.size) - 1);
    float zq = zt.read(uint2(q));
    if (zq >= 1.0f) return;
    float3 vq = view_pos(zt, q, k), h = a + R * (len * up * ib / max(mix(ia, ib, up), 1e-9f));   // the ray at that depth
    if (abs(vq.z - h.z) > 6.0f + 0.03f * vq.z || dot(normal_at(zt, q, vq, k), R) > 0.1f) return;
    float2 uv = (ph + 0.5f) / float2(k.size), edge = min(uv, 1.0f - uv);
    float w = toward * saturate(min(edge.x, edge.y) * 9.0f) * (1.0f - smoothstep(0.65f, 1.0f, length(h - a) / k.maxd));
    float spread = sqrt(2.0f / (gloss_power(m.a) + 2.0f)) * 0.35f;       // the lobe's half width at the hit, in pixels of `scene`
    float px = spread * length(h - a) / h.z * k.proj.x * 0.5f * float(scene.get_width());
    float3 c = scene.sample(tri, uv, level(clamp(log2(max(px, 1.0f)), 0.0f, 5.0f))).rgb;
    out.write(float4(min(c, 8.0f) * w, w), g);
}

kernel void ssr_accum(texture2d<float, access::read> now [[texture(0)]], texture2d<float> hist [[texture(1)]],
                      texture2d<float> zhist [[texture(2)]], depth2d<float, access::read> zt [[texture(3)]],
                      texture2d<float, access::write> out [[texture(4)]], texture2d<float, access::write> zout [[texture(5)]],
                      constant SR &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    int2 p = min(int2(g * k.div), int2(k.size) - 1), top = int2(k.traced) - 1;
    float z = zt.read(uint2(p));
    float4 c = now.read(g);
    zout.write(float4(z >= 1.0f ? 1.0e9f : view_z(z, k)), g);
    if (k.valid != 0u && z < 1.0f) {
        float4 v = float4(view_pos(zt, p, k), 1.0f);
        float3 q = float3(dot(k.prev[0], v), dot(k.prev[1], v), dot(k.prev[3], v));
        // the pixel p stands for the position (p / size); its texel in the history has its centre at (g + 0.5) / traced
        float2 uv = float2(q.x / q.z * 0.5f + 0.5f, 0.5f - q.y / q.z * 0.5f) + 0.5f / float2(k.traced);
        if (q.z > 0.0f && all(uv > 0.0f) && all(uv < 1.0f) && abs(zhist.sample(s_near, uv).r - q.z) < 1.0f + 0.02f * q.z) {
            float4 m1 = 0.0f, m2 = 0.0f;
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
                float4 s = now.read(uint2(clamp(int2(g) + int2(x, y) * 2, int2(0), top)));
                m1 += s; m2 += s * s;
            }
            m1 /= 9.0f;
            float4 dev = sqrt(max(m2 / 9.0f - m1 * m1, 0.0f)) * 1.5f + 0.004f;
            float moved = length((uv - 0.5f / float2(k.traced)) * float2(k.size) - float2(p));
            c = mix(clamp(hist.sample(lin, uv), m1 - dev, m1 + dev), c, mix(0.08f, 0.3f, saturate(moved / 12.0f)));
        }
    }
    out.write(c, g);
}

fragment float4 ssr_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> refl [[texture(0)]],
                       depth2d<float, access::read> zt [[texture(1)]], texture2d<float, access::read> mat [[texture(2)]],
                       constant SR &k [[buffer(0)]])
{
    int2 p = int2(in.pos.xy);
    float4 m = mat.read(uint2(p));
    float s = mirror(m.a), z = zt.read(uint2(p));
    if (z >= 1.0f || max3(m.r, m.g, m.b) * s < 0.02f) return dst;
    float3 v = view_pos(zt, p, k), N = normal_at(zt, p, v, k);
    float4 r = 0.0f;
    if (k.div == 1u) r = refl.read(uint2(p));
    else {                                                               // the nearby samples that lie on the same surface
        float2 h = float2(p) / float(k.div);
        int2 b = int2(floor(h)), top = int2(k.traced) - 1;
        float2 f = h - float2(b);
        float sum = 0.0f;
        for (int i = 0; i < 4; i++) {
            int2 o = int2(i & 1, i >> 1), q = clamp(b + o, int2(0), top);
            float3 vq = view_pos(zt, q * int(k.div), k);
            float w = (o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y) * saturate(1.0f - abs(dot(vq - v, N)) / (0.5f + 0.004f * v.z)) + 1e-5f;
            r += refl.read(uint2(q)) * w; sum += w;
        }
        r /= sum;
    }
    float fresnel = pow(1.0f - saturate(dot(N, -normalize(v))), 4.0f);
    float3 F = saturate(saturate(m.rgb) * s * (0.22f + 0.78f * fresnel) * k.strength);
    float3 c = decode(max(dst.rgb, 0.0f));
    return float4(encode(c * (1.0f - F * r.a) + r.rgb * F), dst.a);
}
// the scene in linear light, at half size (the ray hits read its mip levels)
struct HP { float2 texel; };
fragment float4 linear_fs(FV in [[stage_in]], texture2d<float> t [[texture(0)]], constant HP &k [[buffer(0)]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float3 c = max(t.sample(lin, in.pos.xy * k.texel).rgb, 0.0f);
    return float4(decode(select(float3(0.0f), min(c, 4.0f), isfinite(c))), 1.0f);
}

// ------------------------------------------------------------------------------------------------ dual Kawase bloom
// M. Bjorge, "Bandwidth-Efficient Rendering" (SIGGRAPH 2015): a chain of half-size passes down with 5 bilinear samples
// each, then up again with 8. The first pass keeps what is brighter than the threshold, with weights that stop single
// bright pixels from flickering (B. Karis).
struct BP { float2 texel, step; float threshold, knee, scale, pad; };    // 1 / size of the output; sample distance
constexpr sampler s_bloom(filter::linear, address::clamp_to_edge);
static float3 bright(texture2d<float> t, float2 uv)
{
    float3 c = t.sample(s_bloom, uv).rgb;
    return decode(select(float3(0.0f), clamp(c, 0.0f, 4.0f), isfinite(c)));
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
    // final contrast, and that toe would halve the brightness of its many dark areas. 1.06 with the brighter
    // middle tones below keeps the darkest areas as the game drew them.
    const float alpha = 0.25f, mid = 0.538f, lin = 0.444f, toe = 1.06f;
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
static float3 gt7(float3 rgb, float target)     // GT7ToneMapping::applyToneMapping
{
    float3 ucs = to_ictcp(rgb);
    float3 sk = float3(gt_curve(rgb.r, target), gt_curve(rgb.g, target), gt_curve(rgb.b, target));
    float cs = 1.0f - gt_ss(ucs.x / to_ictcp(float3(target)).x, 0.98f, 1.16f);
    float3 sc = from_ictcp(float3(to_ictcp(sk).x, ucs.y * cs, ucs.z * cs));
    return min(mix(sk, sc, 0.6f), float3(target));
}

struct TM { uint gt7, hdr; float headroom, exposure; };
// The scene (gamma encoded, lights added without a limit) to the displayable range: 0..1, or 0..headroom for HDR.
// 1.0 stays the display's SDR white, on which the game draws its HUD afterwards.
fragment float4 tonemap_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]], constant TM &k [[buffer(0)]])
{
    float3 c = t.read(uint2(in.pos.xy)).rgb;
    c = select(float3(0.0f), clamp(c, 0.0f, 32.0f), isfinite(c));
    c = decode(c) * k.exposure;
    float peak = k.hdr != 0u ? k.headroom : 1.0f;
    if (peak > 1.01f) {
        // The game was made for 0..1 and hardly draws anything above it. Its bright parts (lamps, windows, sparks, highlights)
        // rise into the range that the display has above white; everything darker stays as it is.
        float gain = min(peak, 5.0f) - 1.0f;
        c *= 1.0f + 0.7f * gain * smoothstep(0.2f, 0.85f, max3(c.r, c.g, c.b));
    }
    if (k.gt7 != 0u) {
        const float3x3 to2020 = float3x3(float3(0.6274040f, 0.0690970f, 0.0163916f), float3(0.3292820f, 0.9195400f, 0.0880132f),
                                         float3(0.0433136f, 0.0113612f, 0.8955950f));
        const float3x3 to709 = float3x3(float3(1.6604910f, -0.1245505f, -0.0181508f), float3(-0.5876411f, 1.1328999f, -0.1005789f),
                                        float3(-0.0728499f, -0.0083494f, 1.1187297f));
        c = to709 * gt7(to2020 * c * 1.3f * 2.5f, 2.5f * peak) / 2.5f;     // brighter middle tones, into the shoulder
    } else if (peak > 1.01f) {
        float m = max3(c.r, c.g, c.b);          // up to SDR white the game's own image; above it a shoulder to the peak
        if (m > 1.0f) c *= (1.0f + (peak - 1.0f) * (1.0f - exp(-(m - 1.0f) / (peak - 1.0f)))) / m;
    }
    if (k.hdr == 0u) c = saturate(c);
    return float4(encode(c), 1.0f);
}
