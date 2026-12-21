// Shaders of the Mac graphics enhancements (gp_enhance.m): PCSS soft shadows, the application of the ambient
// occlusion, GT7 tone mapping with SDR or EDR (HDR) output.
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
};

static float3 view_pos(depth2d<float, access::read> zt, int2 p, constant PC &k)
{
    p = clamp(p, int2(0), int2(k.size) - 1);
    float z = min(zt.read(uint2(p)), 0.9999999f);
    float w = k.proj.w / (z - k.proj.z);
    // Direct3D 9 puts the pixel centre at the integer position
    float2 ndc = float2(float(p.x) / float(k.size.x) * 2.0f - 1.0f, 1.0f - float(p.y) / float(k.size.y) * 2.0f);
    return float3(ndc * w / k.proj.xy, w);
}
static float3 to_light(float3 v, constant PC &k)
{
    float4 h = float4(v, 1.0f);
    return float3(dot(k.m[0], h), dot(k.m[1], h), dot(k.m[2], h));
}
// Two edges of the surface at the pixel. Depth is linear in screen space across a plane, so of the two sides the one whose
// two pixels extrapolate to this pixel's depth lies on the same surface; the nearer one can belong to the other side of a crease.
static float off_plane(depth2d<float, access::read> zt, int2 p, int2 d, float z, constant PC &k)
{
    int2 hi = int2(k.size) - 1;
    int2 q = p + 2 * d;
    if (any(q < 0) || any(q > hi)) return 1.0e9f;
    return abs(2.0f * zt.read(uint2(p + d)) - zt.read(uint2(q)) - z);
}
static void surface(depth2d<float, access::read> zt, int2 p, float3 v, constant PC &k, thread float3 &dx, thread float3 &dy)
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
static uint tap_count(float texels, constant PC &k) { return clamp(uint(texels * 5.0f), min(8u, k.taps), k.taps); }

static float cube_distance(depthcube<float> map, float3 d, constant PC &k)     // of the nearest caster along d
{
    float z = map.sample(s_near, d);
    float zl = k.near * k.far / (k.far - z * (k.far - k.near));
    float3 a = abs(d);
    return z >= 1.0f ? 1.0e9f : zl * length(d) / max3(a.x, a.y, a.z);
}

kernel void pcss_point(depth2d<float, access::read> zt [[texture(0)]], depthcube<float> map [[texture(1)]],
                       texture2d<float, access::write> mask [[texture(2)]], constant PC &k [[buffer(0)]],
                       uint2 g [[thread_position_in_grid]])
{
    uint2 p = g + k.origin;
    if (zt.read(p) >= 1.0f) { mask.write(float4(1.0f), p); return; }
    float3 v = view_pos(zt, int2(p), k), P = to_light(v, k);
    float dr = length(P);
    if (dr >= k.range || dr < 1e-3f) { mask.write(float4(1.0f), p); return; }     // the light does not reach it
    float3 ex, ey;
    surface(zt, int2(p), v, k, ex, ey);
    float3 nv = normalize(cross(ex, ey));
    if (dot(nv, v) > 0.0f) nv = -nv;                                             // toward the camera
    float3 N = float3(dot(k.m[0].xyz, nv), dot(k.m[1].xyz, nv), dot(k.m[2].xyz, nv));
    float3 dir = P / dr;
    float facing = -dot(N, dir);
    if (facing < -0.1f) { mask.write(float4(0.0f), p); return; }                // turned away from the light
    bool plane = facing > 0.05f;
    float pd = dot(N, P);
    float3 T = normalize(abs(dir.y) < 0.9f ? cross(dir, float3(0, 1, 0)) : cross(dir, float3(1, 0, 0))), B = cross(dir, T);
    float turn = noise(p) * 2.0f * M_PI_F;
    float c = clamp(facing, 0.15f, 1.0f), slope = sqrt(1.0f - c * c) / c;
    float bias = 0.6f + dr * 2.0f * k.texel * (0.75f + slope);

    // blocker search: the part of the map through which the light's area can be seen from the pixel
    float ns = 0.15f * dr;
    float rs = min(k.light * (dr - ns) / ns, k.limit * dr);
    float sum = 0.0f, n = 0.0f;
    for (uint i = 0; i < k.blockers; i++) {
        float2 o = disk(i, k.blockers, turn) * rs;
        float3 q = P + T * o.x + B * o.y, h = normalize(q);
        float tr = plane ? clamp(pd / min(dot(N, h), -0.02f), 0.6f * dr, 1.5f * dr) : length(q);
        float tb = cube_distance(map, q, k);
        if (tb < tr - bias) { sum += tb; n += 1.0f; }
    }
    if (n == 0.0f || n == float(k.blockers)) { mask.write(float4(n == 0.0f ? 1.0f : 0.0f), p); return; }     // fully lit or in the umbra
    float zo = max(sum / n, k.near);
    float radius = clamp(k.light * (dr - zo) / zo, dr * 1.5f * k.texel, rs);

    uint taps = tap_count(radius / (dr * 2.0f * k.texel), k);
    float lit = 0.0f;
    for (uint i = 0; i < taps; i++) {
        float2 o = disk(i, taps, turn) * radius;
        float3 q = P + T * o.x + B * o.y, h = normalize(q), a = abs(h);
        float tr = plane ? clamp(pd / min(dot(N, h), -0.02f), 0.6f * dr, 1.5f * dr) : length(q);
        float zf = max((tr - bias) * max3(a.x, a.y, a.z), k.near * 1.0001f);
        lit += map.sample_compare(s_cmp, q, k.far / (k.far - k.near) * (1.0f - k.near / zf));
    }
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
// multiplies the scene (gamma encoded) by the visibility (linear light)
fragment float4 ao_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]])
{
    return float4(float3(pow(saturate(t.read(uint2(in.pos.xy)).r), 1.0f / 2.2f)), 1.0f);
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
    // final contrast, and the toe would halve the brightness of its many dark areas. 1.0 leaves everything below the
    // shoulder as the game drew it.
    const float alpha = 0.25f, mid = 0.538f, lin = 0.444f, toe = 1.0f;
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
static float3 decode(float3 c) { return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f); }
static float3 encode(float3 c)                  // sRGB, continued above 1 and mirrored below 0
{
    float3 a = abs(c);
    return sign(c) * select(1.055f * pow(a, 1.0f / 2.4f) - 0.055f, a * 12.92f, a <= 0.0031308f);
}
// The scene (gamma encoded, lights added without a limit) to the displayable range: 0..1, or 0..headroom for HDR.
// 1.0 stays the display's SDR white, on which the game draws its HUD afterwards.
fragment float4 tonemap_fs(FV in [[stage_in]], texture2d<float, access::read> t [[texture(0)]], constant TM &k [[buffer(0)]])
{
    float3 c = t.read(uint2(in.pos.xy)).rgb;
    c = select(float3(0.0f), clamp(c, 0.0f, 32.0f), isfinite(c));
    c = decode(c) * k.exposure;
    float peak = k.hdr != 0u ? k.headroom : 1.0f;
    if (k.gt7 != 0u) {
        const float3x3 to2020 = float3x3(float3(0.6274040f, 0.0690970f, 0.0163916f), float3(0.3292820f, 0.9195400f, 0.0880132f),
                                         float3(0.0433136f, 0.0113612f, 0.8955950f));
        const float3x3 to709 = float3x3(float3(1.6604910f, -0.1245505f, -0.0181508f), float3(-0.5876411f, 1.1328999f, -0.1005789f),
                                        float3(-0.0728499f, -0.0083494f, 1.1187297f));
        c = to709 * gt7(to2020 * c * 2.5f, 2.5f * peak) / 2.5f;
    } else if (peak > 1.01f) {
        float m = max3(c.r, c.g, c.b);          // up to SDR white the game's own image; above it a shoulder to the peak
        if (m > 1.0f) c *= (1.0f + (peak - 1.0f) * (1.0f - exp(-(m - 1.0f) / (peak - 1.0f)))) / m;
    }
    if (k.hdr == 0u) c = saturate(c);
    return float4(encode(c), 1.0f);
}
