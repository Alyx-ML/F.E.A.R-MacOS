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
// What the edge of a shadow is on skin: light that enters beside it comes out inside it, red from the farthest, so that the edge is soft and
// turns red (the profile of d'Eon and Luebke 2007, wider, so that it shows). Looked for around the pixel in the light's shadow mask; how far apart two
// places are is measured in the room, in centimeters, so that nothing comes from another surface. pos: the pixel, w: 1 / its distance
constant float3 BLEED = float3(0.42f, 0.17f, 0.08f);
static inline float3 sm_skin_shadow(texture2d<float, access::read> mask, texture2d<uint, access::read> geo, float2 pos, float w, float skin, float4 rect, float per_unit) {
  const float here = mask.read(uint2(pos)).x, wide = per_unit * w, reach = min(0.85f * wide, 40.0f);          // pixels
  if (skin < 0.02f || !(reach > 1.0f)) return float3(here);
  const float z = as_type<float>(geo.read(uint2(pos)).y), turn = 6.2831853f * fract(52.9829189f * fract(dot(floor(pos), float2(0.06711056f, 0.00583715f))));
  float3 sum = here * 0.1f, all = 0.1f;
  for (int i = 0; i < 22; i++) {
    const float r = reach * (float(i) + 0.5f) / 22.0f, a = turn + 2.3999632f * float(i); const float2 at = pos + r * float2(cos(a), sin(a));
    if (any(at < rect.xy) || any(at >= rect.zw)) continue;
    const float gap = as_type<float>(geo.read(uint2(at)).y) - z, d = r / wide;
    const float3 k = (float(i) + 0.5f) / 22.0f * exp(-(d * d + gap * gap) / (2.0f * BLEED * BLEED));
    sum += k * mask.read(uint2(at)).x; all += k;
  }
  float3 lit = sum / all; lit.g = max(lit.g, lit.b); lit.r = max(lit.r, lit.g);                     // the lit side of the edge would turn blue
  return mix(float3(here), lit, skin); }
// Light that shines through: a lamp behind an ear, a nostril or a finger makes it glow red. The lamp's shadow map knows where its light goes in,
// and so how much flesh lies between there and the pixel (Jimenez et al. 2010). Red comes the farthest; through a head or an arm nothing does.
// at: the pixel, z: its distance; v: from those to the light's space (sm_ps_misc.through); up: the light's height above the smooth surface
// (nothing where the map has no surface before the pixel: then it does not know this one)
static inline float3 sm_flesh(float cm) { return cm < -1.0f ? float3(0.0f) : float3(0.62f, 0.17f, 0.085f) * exp(-max(cm, 0.25f) * float3(1.15f, 2.6f, 3.6f)); }
// where a round surface turns away from the lamp little lies in between, too, but sm_skin() has that light already
static inline float sm_behind(float up) { return smoothstep(0.1f, 0.65f, -up); }
static inline float3 sm_through(depthcube<float> map, float2 at, float z, constant float4 *v, float up) {
  const float back = sm_behind(up); if (!(back > 0.0f) || !(v[0].w > 0.0f)) return float3(0.0f);
  constexpr sampler near_s(filter::nearest, address::clamp_to_edge);
  const float3 P = z * (v[0].xyz * at.x + v[1].xyz * at.y + v[2].xyz) + v[3].xyz, wide = float3(v[2].w, v[2].w, 1.0f); const float far = length(P);
  const float3 dir = P / max(far, 1e-3f), T = normalize(abs(dir.y) < 0.9f ? cross(dir, float3(0, 1, 0)) : cross(dir, float3(1, 0, 0))), B = cross(dir, T);
  const float r = max(0.7f, 1.5f * v[3].w * far / v[2].w); float3 sum = 0.0f;
  for (int i = 0; i < 12; i++) {
    const float a = 2.3999632f * float(i), l = r * sqrt((float(i) + 0.5f) / 12.0f); const float3 q = P + l * (cos(a) * T + sin(a) * B), m = q * wide, h = m / max3(abs(m.x), abs(m.y), abs(m.z));
    const float d = v[0].w * v[1].w / (v[1].w - map.sample(near_s, h) * (v[1].w - v[0].w));
    sum += sm_flesh(length(q) - d * length(h / wide));
  }
  return back / 12.0f * sum; }
static inline float3 sm_through(depth2d<float> map, float2 at, float z, constant float4 *v, float up) {         // of the sun; [0].w: units per depth, [1].w: of the map per unit
  const float back = sm_behind(up); if (!(back > 0.0f) || !(v[0].w > 0.0f)) return float3(0.0f);
  constexpr sampler near_s(filter::nearest, address::clamp_to_edge);
  const float3 P = z * (v[0].xyz * at.x + v[1].xyz * at.y + v[2].xyz) + v[3].xyz; if (any(P < 0.0f) || any(P > 1.0f)) return float3(0.0f);
  float3 sum = 0.0f;
  for (int i = 0; i < 12; i++) {
    const float a = 2.3999632f * float(i), l = max(0.7f * v[1].w, 1.5f * v[3].w) * sqrt((float(i) + 0.5f) / 12.0f);
    sum += sm_flesh((P.z - map.sample(near_s, P.xy + l * float2(cos(a), sin(a)))) * v[0].w);
  }
  return back / 12.0f * sum; }
// clothed: the texture is mostly clothes, with some skin, and what is tan or white in it is cloth
static inline float2 sm_skin(bool clothed, float2 plain, float3 n, float3 h, float3 l, float p, float len, float s, float3 c, float2 uv, float w, thread float4 &tint) {
  float top = max3(c.r, c.g, c.b), low = min3(c.r, c.g, c.b), gray = (top - low) / max(top, 0.01f);
  float skin = smoothstep(0.12f, 0.28f, top) * smoothstep(0.08f, 0.18f, gray) * (1.0f - smoothstep(0.55f, 0.7f, gray)) * step(c.g, c.r) * step(0.85f * c.b, c.g);
  float wet = smoothstep(0.05f, 0.12f, s) * max((1.0f - smoothstep(0.12f, 0.24f, gray)) * smoothstep(0.35f, 0.5f, top),
                                               smoothstep(0.0f, 0.04f, c.b - c.r) * smoothstep(0.1f, 0.2f, top));
  wet = clothed ? 0.0f : max(wet, smoothstep(0.6f, 0.85f, s)); skin *= 1.0f - wet;
  if (clothed) { const float red = (c.r - c.g) / max(c.r, 0.01f); skin *= smoothstep(0.3f, 0.45f, top) * smoothstep(0.12f, 0.18f, red) * (1.0f - smoothstep(0.5f, 0.62f, red)); }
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
  tint.w = skin;
  tint.xyz = mix(float3(1.0f), lit / max(lit.r, 0.001f) * (1.0f - 0.12f * float3(0.6f, 1.0f, 1.1f) * min(pore.z, 1.0f)) * (1.0f + spots * float3(0.0f, -0.16f, -0.12f)), skin);
  float base = max(s, 0.36f), more = base / max(s, 0.03f), lh = saturate(dot(l, h)), nv = saturate(dot(n, 2.0f * lh * h - l));
  float sheen = more * (0.55f * sm_pbr(m, h, l, 14.0f, len, base, 0.0f).x + 0.45f * sm_pbr(m, h, l, 60.0f, len, base, 0.0f).x) * (1.0f - 0.7f * min(pore.z, 1.0f));
  sheen = min(sheen, 0.62f * more) * mix(1.0f, 0.2f, smoothstep(0.55f, 0.1f, nv));                   // at a flat angle it would glow
  float3 e = normalize(mix(n, flat, 0.6f));
  float eh = saturate(dot(e, h)); float glint = min(1.0f / max(s, 0.1f), 6.0f) * (2.5f * pow(eh, 260.0f) + 0.8f * pow(eh, 50.0f)) * step(0.0f, dot(e, l));
  float2 r = float2(mix(plain.x, sheen, skin), mix(saturate(dot(n, l)) * plain.y, lit.r, skin));
  return float2(r.x + wet * glint, r.y); }
