// Skin and eyes under the light of a lamp (gp_sm.c, sm_key.pbr 3). `plain` is what sm_pbr says about the surface, c its color, uv its
// place on the texture. Skin is warm and neither gray like hair nor red like blood; eyes, teeth and wet lips are pale or shine.
// Light goes through skin, red the farthest: it passes the edge of the shadow and sees less of the relief (d'Eon et al. 2007, with
// the relief per color of Penner 2011). r.y is the diffuse light of red, `tint` what is left of the others and what the pores swallow.
// The sheen has two lobes, a wide and a narrow one (Weyrich et al. 2006), broken up by pores that are made here: the game's
// textures are too coarse for them.
constant float PORE = 0.0042f;
static inline uint sm_hash(int2 p) { uint h = uint(p.x) * 73856093u ^ uint(p.y) * 19349663u; h ^= h >> 13; h *= 0x5bd1e995u; return h ^ h >> 15; }
// xy: the slope, z: how deep, 0..1; dents of different sizes, one somewhere in each cell
static inline float3 sm_pores(float2 p) {
  p = float2(0.8f * p.x - 0.6f * p.y, 0.6f * p.x + 0.8f * p.y);                 // turned, so that no rows line up with the texture
  int2 b = int2(floor(p - 0.5f)); float3 s = 0.0f;
  for (int i = 0; i < 4; i++) {
    int2 q = b + int2(i & 1, i >> 1); uint h = sm_hash(q);
    float2 d = p - (float2(q) + 0.5f + 0.7f * (float2(h & 255u, h >> 8 & 255u) / 255.0f - 0.5f));
    float size = 0.16f + 0.16f * float(h >> 16 & 255u) / 255.0f, g = float(h >> 24 & 255u) / 255.0f * exp(-dot(d, d) / (size * size));
    s += float3(d / size * g, g);
  }
  s.xy = float2(0.8f * s.x + 0.6f * s.y, 0.8f * s.y - 0.6f * s.x);
  return s; }
static inline float sm_blotch(float2 p) {
  int2 b = int2(floor(p)); float2 f = p - float2(b); f = f * f * (3.0f - 2.0f * f);
  float4 h = float4(sm_hash(b) & 255u, sm_hash(b + int2(1, 0)) & 255u, sm_hash(b + int2(0, 1)) & 255u, sm_hash(b + 1) & 255u) / 255.0f;
  return mix(mix(h.x, h.y, f.x), mix(h.z, h.w, f.x), f.y); }
static inline float2 sm_skin(float2 plain, float3 n, float3 h, float3 l, float p, float len, float s, float3 c, float2 uv, float w, thread float3 &tint) {
  float top = max3(c.r, c.g, c.b), low = min3(c.r, c.g, c.b), gray = (top - low) / max(top, 0.01f);
  float skin = smoothstep(0.12f, 0.28f, top) * smoothstep(0.08f, 0.18f, gray) * (1.0f - smoothstep(0.55f, 0.7f, gray)) * step(c.g, c.r) * step(0.85f * c.b, c.g);
  float wet = smoothstep(0.05f, 0.12f, s) * max((1.0f - smoothstep(0.12f, 0.24f, gray)) * smoothstep(0.35f, 0.5f, top),
                                               smoothstep(0.0f, 0.04f, c.b - c.r) * smoothstep(0.1f, 0.2f, top));
  wet = max(wet, smoothstep(0.6f, 0.85f, s)); skin *= 1.0f - wet;
  // the pores keep their size on the face, however the texture lies on it: two sizes of cells, mixed (w: 1 / distance)
  float2 dx = dfdx(uv), dy = dfdy(uv); float across = sqrt(max(min(dot(dx, dx), dot(dy, dy)), 1e-14f));      // of the texture, per pixel
  float level = clamp(log2(PORE / (across * max(w, 1e-5f))), 6.0f, 11.0f), fine = floor(level), cells = exp2(fine);
  float near = 1.0f - smoothstep(0.2f, 0.45f, cells * max(length(dx), length(dy)));                          // finer than a pixel: gone
  float3 pore = mix(sm_pores(uv * cells), sm_pores(uv * cells * 2.0f + 7.3f), level - fine) * near * skin;
  float spots = sm_blotch(uv * 23.0f) * 0.6f + sm_blotch(uv * 61.0f) * 0.4f - 0.5f;
  float3 flat = float3(0.0f, 0.0f, 1.0f), m = normalize(n + float3(0.6f * pore.xy, 0.0f));
  float3 at = float3(dot(normalize(mix(n, flat, 0.55f)), l), dot(normalize(mix(m, flat, 0.2f)), l), dot(m, l));
  const float3 round = float3(0.30f, 0.14f, 0.08f);
  float3 lit = saturate((at + round) / (1.0f + round)); lit = lit * mix(float3(1.0f), lit, round) * 0.92f;
  tint = mix(float3(1.0f), lit / max(lit.r, 0.001f) * (1.0f - 0.12f * float3(0.6f, 1.0f, 1.1f) * min(pore.z, 1.0f)) * (1.0f + spots * float3(0.0f, -0.16f, -0.12f)), skin);
  float base = max(s, 0.36f), more = base / max(s, 0.03f), lh = saturate(dot(l, h)), nv = saturate(dot(n, 2.0f * lh * h - l));
  float sheen = more * (0.55f * sm_pbr(m, h, l, 14.0f, len, base, 0.0f).x + 0.45f * sm_pbr(m, h, l, 60.0f, len, base, 0.0f).x) * (1.0f - 0.7f * min(pore.z, 1.0f));
  sheen = min(sheen, 0.62f * more) * mix(1.0f, 0.2f, smoothstep(0.55f, 0.1f, nv));                   // at a flat angle it would glow
  float3 e = normalize(mix(n, flat, 0.6f));
  float eh = saturate(dot(e, h)); float glint = min(1.0f / max(s, 0.1f), 6.0f) * (2.5f * pow(eh, 260.0f) + 0.8f * pow(eh, 50.0f)) * step(0.0f, dot(e, l));
  float2 r = float2(mix(plain.x, sheen, skin), mix(saturate(dot(n, l)) * plain.y, lit.r, skin));
  return float2(r.x + wet * glint, r.y); }
