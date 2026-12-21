// CORTAO (Circular Occluder Ray-Traced Ambient Occlusion) for Metal.
//
// This file is a Metal port of the CORTAO reference implementation v1.0.3 (https://github.com/theagentd/CORTAO),
// MIT License, Copyright (c) 2026 Daniel Isheden. See LICENSE-CORTAO.txt.
// The normal from the depth (view_z, vpos, edges_of and the normal in ct_pre) comes from a Metal port of XeGTAO,
// MIT License, Copyright (C) 2016-2021, Intel Corporation. See LICENSE-XeGTAO.txt.
//
// The kernels: ct_pre (prepass), ct_main (main pass), ct_filter (filter pass). CortaoMetal.m sets the parameters
// (struct CTC) and dispatches the kernels. README.md gives the conventions and the limits.
//
// The port uses these settings of the reference: perspective projection, 32-bit calculations, 10 bits of packed
// normal, CT_RAYS rays without the lookup tables (each occluder is tested against each ray), the large symmetric
// filter. The view space is that of CORTAO: x right, y up, z toward the camera. The texture reads replace the
// samplers of the reference: the nearest mip level (round) and texel, 0 outside the texture (border). The gather is
// the four texels left of and above the pixel corner, in the gather order.
//
// Additions of this port:
// - The input normal comes from the depth of the neighbors (as in XeGTAO).
// - The pixels without depth (depth 1, the sky) get the visibility 1. The reference writes nothing there.
// - Contact occlusion: the occluders nearer than CT_NEAR x the sampling radius also set a second bitmask. The output
//   is v x vn^cpow (v: the visibility of all occluders, vn: the visibility of the near occluders only).
//   If cpow is 0, the output is v, as in the reference.
#include <metal_stdlib>
using namespace metal;
// the occluder samples per pixel (8: low, 12: medium, 16: high)
constant uint CT_SAMPLES [[function_constant(0)]];
#define SKY 1.0e6
struct CTC {
  float4 unproj, proj;
  float radius, nbias, maxc, mipb;
  float islope, bft, bfb, dsens;
  float nsens, cpow; uint seed, mips;
  float da, db, px, py;
};
// the view depth (positive, away from the camera) of a depth buffer value; SKY at depth 1
static float view_z(float z, constant CTC &k) {
  if (z >= 1.0) return SKY;
  float den = z - k.da;
  float w = abs(den) < 1e-12 ? SKY : k.db / den;
  return clamp(w, 1e-4, SKY);
}
// the XeGTAO view position (x right, y up, z away from the camera) of the screen position sp (0 .. 1, y down)
static float3 vpos(float2 sp, float z, constant CTC &k) {
  return float3((k.unproj.xy * sp + k.unproj.zw) * z, z);
}
// edges (1 = no edge) on the left, right, top and bottom sides
static float4 edges_of(float z, float l, float r, float t, float b) {
  float4 e = float4(l, r, t, b) - z;
  float slr = (e.y - e.x) * 0.5, stb = (e.w - e.z) * 0.5;
  float4 es = e + float4(slr, -slr, stb, -stb);
  e = min(abs(e), abs(es));
  return saturate(1.25 - e / (z * 0.011));
}
#define CT_RAYS 16u
#define CT_GOLDEN 2.3999632297286533
// contact occlusion: the occluders nearer than CT_NEAR x the sampling radius (their occlusion gets the power cpow too)
#define CT_NEAR 0.25
static uint ct_seed(uint2 p) { uint2 q = p * uint2(1719413u * 929u, 140473u * 2467u * 11u); return q.x ^ q.y; }
static uint ct_hash(uint n) { return n * (n ^ (n >> 15u)); }
static uint2 ct_hash2(uint2 n) { return n * (n ^ (n >> 15u)); }
// the sphere-map normal in 2 x 5 bits (cortao_encodeNormal, cortao_decodeNormal)
static uint ct_enc(float3 n, float2 d) {
  float2 e = n.xy * rsqrt(fma(n.z, 2.0, 2.0));
  uint2 u = as_type<uint2>(int2(floor(fma(e, float2(15.0), d)))) & 31u;
  return u.x | (u.y << 5u);
}
static float3 ct_dec(uint pd) {
  int2 v = as_type<int2>(uint2(pd) << uint2(27u, 22u)) >> 27;
  float2 e = float2(v) * (1.0 / 15.0);
  float z = fma(-e.x, e.x, fma(-e.y, e.y, 1.0));
  return float3(e * (2.0 * sqrt(max(z, 0.0))), fma(z, 2.0, -1.0));
}
// the prepass: the view normal (nt) and the packed data with its mips (pm): the linear depth with the packed normal
// in its low bits, 0 at the sky
kernel void ct_pre(depth2d<float, access::read> dt [[texture(0)]], texture2d<float, access::write> nt [[texture(1)]],
  array<texture2d<uint, access::write>, 8> pm [[texture(2)]], constant CTC &k [[buffer(0)]],
  uint2 p [[thread_position_in_grid]]) {
  uint2 res = uint2(dt.get_width(), dt.get_height());
  if (p.x >= res.x || p.y >= res.y) return;
  int2 ip = int2(p), mx = int2(res) - 1;
  float z0 = dt.read(p);
  float lin = z0 < 1.0 ? k.db / (z0 - k.da) : 0.0;
  float3 n = float3(0.0, 0.0, 1.0);
  uint pd = 0u;
  if (lin > 0.0 && isfinite(lin)) {
    float zc = view_z(z0, k);
    float zl = view_z(dt.read(uint2(clamp(ip + int2(-1, 0), int2(0), mx))), k);
    float zr = view_z(dt.read(uint2(clamp(ip + int2(1, 0), int2(0), mx))), k);
    float zt = view_z(dt.read(uint2(clamp(ip + int2(0, -1), int2(0), mx))), k);
    float zb = view_z(dt.read(uint2(clamp(ip + int2(0, 1), int2(0), mx))), k);
    float4 e = edges_of(zc, zl, zr, zt, zb);
    float2 px = float2(k.px, k.py), sp = (float2(p) + 0.5) * px;
    float3 C = vpos(sp, zc, k);
    float3 nl = normalize(vpos(sp + float2(-px.x, 0.0), zl, k) - C);
    float3 nr = normalize(vpos(sp + float2(px.x, 0.0), zr, k) - C);
    float3 nu = normalize(vpos(sp + float2(0.0, -px.y), zt, k) - C);
    float3 nd = normalize(vpos(sp + float2(0.0, px.y), zb, k) - C);
    float4 acc = saturate(float4(e.x * e.z, e.z * e.y, e.y * e.w, e.w * e.x) + 0.01);
    float3 N = normalize(acc.x * cross(nl, nu) + acc.y * cross(nu, nr) + acc.z * cross(nr, nd) + acc.w * cross(nd, nl));
    n = float3(N.xy, -N.z);
    uint s = ct_hash(ct_seed(p) + k.seed);
    float2 d = float2(float(s & 0xFFFFu), float(s >> 16u)) * (1.0 / 65535.0);
    pd = (as_type<uint>(lin) & ~1023u) | (ct_enc(n, d) & 1023u);
  }
  nt.write(float4(n, 0.0), p);
  pm[0].write(uint4(pd), p);
  // the mips: each level keeps one of the four pixels below it, chosen by the seed
  uint2 q = p;
  for (uint l = 1u; l < 8u; l++) {
    uint2 nq = q >> 1u;
    uint2 dd = uint2(k.seed) >> uint2(l * 2u, l * 2u + 1u);
    bool wrong = (((q.x ^ nq.y ^ dd.x) | (q.y ^ nq.x ^ dd.y)) & 1u) != 0u;
    q = nq; res = max(res >> 1u, uint2(1u));
    if (l >= k.mips || wrong || q.x >= res.x || q.y >= res.y) return;
    pm[l].write(uint4(pd), q);
  }
}
static uint ct_load(texture2d<uint, access::read> pk, float2 uv, float mip, uint mips) {
  uint l = uint(clamp(floor(mip + 0.5), 0.0, float(mips - 1u)));
  float2 s = float2(float(pk.get_width(l)), float(pk.get_height(l)));
  float2 t = floor(uv * s);
  if (!(all(t >= 0.0) && all(t < s))) return 0u;
  return pk.read(uint2(t), l).r;
}
static float3 ct_unproj(float4 up, float2 uv, float d, float3 o) {
  return fma(float3(fma(uv, up.xy, up.zw), -1.0), float3(d), o);
}
static float3 ct_ray(uint i) {
  float a = float(i) * CT_GOLDEN, r = sqrt((float(i) + 0.5) / float(CT_RAYS));
  return float3(cos(a) * r, sin(a) * r, sqrt(1.0 - r * r));
}
// the order of the pixels in a group of 16 x 16 threads (a Morton curve, for the cache)
static uint2 ct_deint(uint i) {
  uint2 p = uint2(i, i) >> uint2(0u, 1u);
  p &= 0x5555u; p = (p ^ (p >> 1u)) & 0x3333u; p = (p ^ (p >> 2u)) & 0x0f0fu; p = (p ^ (p >> 4u)) & 0x00ffu;
  return p;
}
// the main pass: CT_SAMPLES circular occluders from the packed data, the CT_RAYS rays of the hemisphere against them
kernel void ct_main(texture2d<uint, access::read> pk [[texture(0)]], texture2d<float, access::read> nt [[texture(1)]],
  texture2d<float, access::write> ao [[texture(2)]], constant CTC &k [[buffer(0)]],
  uint li [[thread_index_in_threadgroup]], uint2 tg [[threadgroup_position_in_grid]]) {
  uint2 p = tg * 16u + ct_deint(li);
  uint2 res = uint2(ao.get_width(), ao.get_height());
  if (p.x >= res.x || p.y >= res.y) return;
  float2 uv = (float2(p) + 0.5) / float2(res);
  float ld = as_type<float>(pk.read(p).r);
  if (ld == 0.0) { ao.write(float4(1.0), p); return; }
  float3 n = nt.read(p).xyz;
  float3 vp = ct_unproj(k.unproj, uv, ld, float3(0.0));
  uint2 rnd = ct_hash2(uint2(ct_seed(p)) + uint2(k.seed & 0xFFFFu, k.seed >> 16u));
  float rsr = float(rnd.x) * (2.0 * M_PI_F / 4294967295.0);
  float dith = float(rnd.y) * (1.0 / 4294967295.0);
  float rtr = float(rnd.x ^ rnd.y ^ k.seed) * (2.0 * M_PI_F / 4294967295.0);
  float2 srot = float2(sin(rsr), cos(rsr));
  // the sampling circle: the radius at most maxc x the depth; enlarged to see the whole sphere near the camera
  float crad = min(k.radius, ld * k.maxc);
  float acr = crad * rsqrt(ld * ld - crad * crad), cr = acr * ld;
  float3 vd = -normalize(vp);
  float bmb = log2(acr * rsqrt(vd.z)) + k.mipb;
  vp = fma(n, float3(k.nbias * ld), vp);
  float2 sr = srot * cr;
  float3x3 rs = float3x3(float3(sr.x, -sr.y, 0.0), float3(sr.y, sr.x, 0.0), float3(0.0, 0.0, 1.0));
  float3 right, up;
  { float a = 1.0 / (1.0 + vd.z), b = vd.x * vd.y * a;
    right = float3(fma(vd.x * vd.x, a, -1.0), b, vd.x); up = float3(b, fma(vd.y * vd.y, a, -1.0), vd.y); }
  if ((rnd.x & 1u) == 0u) right = -right;
  float3x3 pj = float3x3(float3(k.proj.x, 0.0, 0.0), float3(0.0, k.proj.y, 0.0), float3(k.proj.zw, -1.0));
  float3x3 ot = pj * (float3x3(right, up, vp) * rs);
  // the tangent space of the rays, turned by a random angle around the normal
  float3 t0, b0;
  { float a = 1.0 / (1.0 + n.z), b = n.x * n.y * a;
    t0 = float3(fma(n.x * n.x, a, -1.0), b, n.x); b0 = float3(b, fma(n.y * n.y, a, -1.0), n.y); }
  float rs0 = sin(rtr), rc0 = cos(rtr);
  float3x3 ts = float3x3(rc0 * t0 + rs0 * b0, rc0 * b0 - rs0 * t0, n);
  uint bits = 0u, nbits = 0u;
  float cn2 = crad * crad * (CT_NEAR * CT_NEAR);
  for (uint i = 0u; i < CT_SAMPLES; i++) {
    float a = float(i) * CT_GOLDEN;
    float2 spi = float2(cos(a), sin(a));
    float ir = pow(float(i) / float(CT_SAMPLES), 1.75), orr = pow(float(i + 1u) / float(CT_SAMPLES), 1.75);
    float2 isp = spi * ir, osp = spi * orr;
    float sw = sqrt(orr * orr - ir * ir);
    float3 pc = ot * float3(fma(osp - isp, float2(dith), isp), 1.0);
    float2 sc = pc.xy / pc.z;
    uint sd = ct_load(pk, sc, bmb + log2(orr), k.mips);
    float3 dp = ct_unproj(k.unproj, sc, as_type<float>(sd), -vp);
    float l2 = dot(dp, dp);
    if (l2 < crad * crad && dot(dp, n) > 0.0) {
      float il = rsqrt(l2);
      float3 dir = dp * il;
      float3 sn = ct_dec(sd);
      float slc = rsqrt(max(dot(sn, vd), k.islope));
      float orad = (crad * sw) * (slc * il);
      if (dot(sn, dir) < k.bft) {
        // a front face: the circle moves one radius into the occluder (no self-occlusion)
        float off = -orad / max(1.0 - orad * orad * 0.5, 0.000001);
        dir = normalize(fma(sn, float3(off), dir));
      } else orad *= mix(1.0, slc, k.bfb);
      float3 hd = dir * ts;
      float oc = max(0.0, 1.0 - orad * orad * 0.5);
      uint m = 0u;
      for (uint j = 0u; j < CT_RAYS; j++) if (dot(ct_ray(j), hd) > oc) m |= 1u << j;
      bits |= m;
      if (l2 < cn2) nbits |= m;
    }
  }
  float v = fma(float(popcount(bits)), -1.0 / float(CT_RAYS), 1.0);
  float vn = fma(float(popcount(nbits)), -1.0 / float(CT_RAYS), 1.0);
  ao.write(float4(k.cpow > 0.0 ? v * (vn > 0.0 ? pow(vn, k.cpow) : 0.0) : v), p);
}
// the filter pass: each thread filters the 2 x 2 pixels around the corner p (the gather)
static uint4 ct_g4(texture2d<uint, access::read> t, int2 p, int2 o) {
  int2 s = int2(t.get_width(), t.get_height()), b = p + o;
  int2 q[4] = {b + int2(-1, 0), b, b + int2(0, -1), b + int2(-1, -1)};
  uint4 r;
  for (int i = 0; i < 4; i++) r[i] = all(q[i] >= int2(0)) && all(q[i] < s) ? t.read(uint2(q[i])).r : 0u;
  return r;
}
static float4 ct_g4f(texture2d<float, access::read> t, int2 p, int2 o) {
  int2 s = int2(t.get_width(), t.get_height()), b = p + o;
  int2 q[4] = {b + int2(-1, 0), b, b + int2(0, -1), b + int2(-1, -1)};
  float4 r;
  for (int i = 0; i < 4; i++) r[i] = all(q[i] >= int2(0)) && all(q[i] < s) ? t.read(uint2(q[i])).r : 0.0;
  return r;
}
static int4 ct_nx(uint4 pd) { return as_type<int4>(pd << 27u) >> 27; }
static int4 ct_ny(uint4 pd) { return as_type<int4>(pd << 22u) >> 27; }
static float4 ct_w(uint4 pd, int2 o, float4 dm, float doff, float4 dx, float4 dy, int4 cx, int4 cy, float nem) {
  float4 sd = fma(as_type<float4>(pd), dm, float4(doff));
  float4 er = abs(fma(dx, float4(float(o.x)), fma(dy, float4(float(o.y)), sd)));
  int4 nx = ct_nx(pd) - cx, ny = ct_ny(pd) - cy;
  er = fma(float4(nx * nx + ny * ny), float4(nem), er);
  return exp2(-er);
}
kernel void ct_filter(texture2d<uint, access::read> pk [[texture(0)]], texture2d<float, access::read> ai [[texture(1)]],
  texture2d<float, access::write> ao [[texture(2)]], constant CTC &k [[buffer(0)]], uint2 t [[thread_position_in_grid]]) {
  int2 res = int2(ao.get_width(), ao.get_height());
  int2 p = int2(t) * 2 + 1;
  if (p.x > res.x || p.y > res.y) return;
  int2 oc[4] = {int2(p.x - 1, p.y), p, int2(p.x, p.y - 1), p - 1};
  uint4 cp = ct_g4(pk, p, int2(0));
  float4 sum = float4(1.0);
  if (any(cp != 0u)) {
    float4 cd = as_type<float4>(cp), icd = 1.0 / cd;
    float4 dx = (cd.xxww - cd.yyzz) * icd * k.dsens, dy = (cd.wzzw - cd.xyyx) * icd * k.dsens;
    float4 dm = k.dsens * icd;
    int4 cx = ct_nx(cp), cy = ct_ny(cp);
    float nem = k.nsens * (1.0 / 32.0);
    float4 ws = float4(1.0);
    sum = ct_g4f(ai, p, int2(0));
    const int2 off[6] = {int2(3, 0), int2(6, 0), int2(3, 3), int2(0, 3), int2(0, 6), int2(3, -3)};
    for (int i = 0; i < 6; i++) {
      int2 o = off[i];
      float4 mw = min(ct_w(ct_g4(pk, p, -o), -o, dm, -k.dsens, dx, dy, cx, cy, nem),
                      ct_w(ct_g4(pk, p, o), o, dm, -k.dsens, dx, dy, cx, cy, nem));
      ws = fma(mw, float4(2.0), ws);
      sum = fma(ct_g4f(ai, p, -o), mw, sum);
      sum = fma(ct_g4f(ai, p, o), mw, sum);
    }
    sum /= ws;
  }
  for (int i = 0; i < 4; i++)
    if (oc[i].x < res.x && oc[i].y < res.y) ao.write(float4(cp[i] != 0u ? sum[i] : 1.0), uint2(oc[i]));
}
