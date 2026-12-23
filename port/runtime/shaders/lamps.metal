// What lies between the game's ambient light and its lamps, and what makes both smooth over several frames (gp_enhance.m):
//   ao_accum     the mean of the ambient occlusion over the last frames
//   ao_fs        darkens the ambient light, before any lamp is added; what is colored tints its own corners
//   ao_open      what the ambient occlusion leaves of the lamps' own light: corners keep some darkness when a lamp shines into them
//   mask_accum   the mean of a lamp's shadow mask over the last frames; shown: times ao_open
//   lamp_shade   the shadows of one of the game's fill lamps, which have none of their own, at half size
//   lamp_accum   their mean over the last frames
//   lamp_apply   all of them at full size, times the ambient occlusion: the game's fill lamps are multiplied by it (gp_sm.c, sm_key.lamps)
// The tint is the fit of Jimenez et al. 2016, "Practical Real-Time Strategies for Accurate Indirect Occlusion", equation 13.
struct LM {
    float4 proj;                    // as in GB
    float4 prev[4];                 // view space -> clip space of the last frame (rows)
    uint2 size, half_size;
    int4 rect, rect_was;            // the pixels of this frame's mask and of the last one
    uint valid, count;              // valid: there is a last frame (lamp_accum: a bit for each lamp)
    float pad; uint on;             // 1: with ambient occlusion
    float4 dark[2];                 // what a shadow leaves of each fill lamp
};
// Where the surface at pixel p was in the last frame, from 0 to 1; x < 0: it was not to be seen. moved: by how many pixels
static float2 lamps_before(uint2 p, float z, texture2d<uint, access::read> was, constant LM &k, thread float &moved)
{
    float4 v = float4(geo_pos(float2(p), z, k), 1.0f);
    float3 q = float3(dot(k.prev[0], v), dot(k.prev[1], v), dot(k.prev[3], v));
    float2 uv = float2(q.x / q.z * 0.5f + 0.5f, 0.5f - q.y / q.z * 0.5f) + 0.5f / float2(k.size);
    moved = length((uv - 0.5f / float2(k.size)) * float2(k.size) - float2(p));
    if (!(q.z > 0.0f) || any(uv <= 0.0f) || any(uv >= 1.0f)) return float2(-1.0f);
    uint2 o = was.read(min(uint2(uv * float2(k.size)), k.size - 1u)).xy;
    if (o.y == 0u || geo_held(o) || abs(geo_z(o) - q.z) > 1.0f + 0.02f * q.z) return float2(-1.0f);
    return uv;
}
constexpr sampler s_before(filter::linear, address::clamp_to_edge);

kernel void ao_accum(texture2d<float, access::read> now [[texture(0)]], texture2d<float> hist [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                     texture2d<uint, access::read> geo [[texture(3)]], texture2d<uint, access::read> was [[texture(4)]], constant LM &k [[buffer(0)]],
                     uint2 p [[thread_position_in_grid]])
{
    const uint2 g = geo.read(p).xy;
    if (g.y == 0u) { out.write(float4(1.0f), p); return; }
    // The filter of CORTAO takes every third pixel: the mean of the 3x3 pixels at the same depth removes the grid that this leaves.
    const float z = geo_z(g);
    float sum = 0.0f, sq = 0.0f, n = 0.0f;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        uint2 q = uint2(clamp(int2(p) + int2(x, y), int2(0), int2(k.size) - 1));
        if (abs(geo_z(geo.read(q).xy) - z) > 0.02f * z) continue;
        float s = now.read(q).x;
        sum += s; sq += s * s; n += 1.0f;
    }
    float c = sum / max(n, 1.0f), dev = sqrt(max(sq / max(n, 1.0f) - c * c, 0.0f)) * 1.5f + 0.07f, moved;
    if (k.valid != 0u && !geo_held(g)) {
        const float2 uv = lamps_before(p, z, was, k, moved);
        if (uv.x >= 0.0f) c = mix(clamp(hist.sample(s_before, uv).x, c - dev, c + dev), c, mix(0.08f, 0.25f, saturate(moved / 16.0f)));
    }
    out.write(float4(c), p);
}
fragment float4 ao_fs(FV in [[stage_in]], texture2d<float, access::read> visibility [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]],
                      texture2d<float, access::read> albedo [[texture(2)]])
{
    const uint2 p = uint2(in.pos.xy), g = geo.read(p).xy;
    if (g.y == 0u || geo_held(g)) return float4(1.0f);                   // the weapon has its own: held_shade
    const float v = saturate(visibility.read(p).x);
    const float3 a = decode(albedo.read(p).rgb);
    const float3 x = 2.0404f * a - 0.3324f, y = -4.7951f * a + 0.6417f, w = 2.7552f * a + 0.6903f;
    // the scene is gamma encoded, the visibility is of linear light
    return float4(pow(saturate(max(float3(v), ((v * x + y) * v + w) * v)), 1.0f / 2.2f), 1.0f);
}

kernel void ao_open(texture2d<float, access::read> visibility [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], texture2d<uint, access::read> geo [[texture(2)]],
                    uint2 p [[thread_position_in_grid]])
{
    const uint2 g = geo.read(p).xy;
    // the scene is gamma encoded; what is as good as open stays as bright as it was
    out.write(float4(g.y == 0u || geo_held(g) ? 1.0f : pow(mix(1.0f, saturate(visibility.read(p).x / 0.9f), 0.8f), 1.0f / 2.2f)), p);
}
kernel void mask_accum(texture2d<float, access::read> now [[texture(0)]], texture2d<float> hist [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                       texture2d<uint, access::read> geo [[texture(3)]], texture2d<uint, access::read> was [[texture(4)]], texture2d<float, access::read> open [[texture(5)]],
                       texture2d<float, access::write> shown [[texture(6)]], constant LM &k [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    const int2 p = int2(at) + k.rect.xy;
    float c = now.read(uint2(p)).x;
    const uint2 g = geo.read(uint2(p)).xy;
    if (g.y == 0u || geo_held(g)) { out.write(float4(c), uint2(p)); shown.write(float4(c), uint2(p)); return; }
    float sum = 0.0f, sq = 0.0f, low = 1.0f, high = 0.0f;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float s = now.read(uint2(clamp(p + int2(x, y) * 2, k.rect.xy, k.rect.zw - 1))).x;
        sum += s; sq += s * s; low = min(low, s); high = max(high, s);
    }
    if (k.valid != 0u && high > low) {                                   // else there is nothing to smooth
        float moved;
        const float2 uv = lamps_before(uint2(p), geo_z(g), was, k, moved), q = uv * float2(k.size);
        if (uv.x >= 0.0f && all(q >= float2(k.rect_was.xy) + 1.0f) && all(q <= float2(k.rect_was.zw) - 1.0f)) {
            const float m = sum / 9.0f, dev = sqrt(max(sq / 9.0f - m * m, 0.0f)) * 1.25f + 0.01f;
            c = mix(clamp(hist.sample(s_before, uv).x, max(m - dev, low), min(m + dev, high)), c, mix(0.12f, 0.35f, saturate(moved / 16.0f)));
        }
    }
    out.write(float4(c), uint2(p));
    shown.write(float4(k.on != 0u ? c * open.read(uint2(p)).x : c), uint2(p));
}

// The nearer of what stands still around the lamp and what is on the screen now and moves, as caster()
static float lamp_caster(depthcube<float> map, depthcube<float> moving, thread const LP &o, float2 at, constant PC &k)
{
    const float a = caster(map, o, at, k);
    if (k.contact == 0u) return a;                                       // nothing moves
    const float b = caster(moving, o, at, k);
    return a < 0.0f ? b : b < 0.0f ? a : min(a, b);
}
kernel void lamp_shade(texture2d<uint, access::read> geo [[texture(0)]], depthcube<float> map [[texture(1)]], depthcube<float> moving [[texture(2)]],
                       texture2d_array<float, access::write> out [[texture(3)]], constant PC &k [[buffer(0)]], constant uint &slice [[buffer(1)]],
                       uint2 g [[thread_position_in_grid]])
{
    LP o = lit_point(geo.read(g, 1u).xy, g * 2u, k);
    if (o.known >= 0.0f) { out.write(float4(o.known), g, slice); return; }
    Disk search(o.angle, search_radius(o.dr, k), k.blockers);
    float sum = 0.0f, n = 0.0f;
    for (uint i = 0; i < k.blockers; i++) {
        const float t = lamp_caster(map, moving, o, search.at(i), k);
        if (t >= 0.0f) { sum += t; n += 1.0f; }
    }
    if (n == 0.0f || n == float(k.blockers)) { out.write(float4(n == 0.0f ? 1.0f : 0.0f), g, slice); return; }
    const float zo = max(sum / n, k.near);
    Disk disk(o.angle, clamp(k.light * (o.dr - zo) / zo, o.dr * 1.5f * k.texel, search_radius(o.dr, k)), k.taps);
    float lit = 0.0f;
    for (uint i = 0; i < k.taps; i++) lit += lamp_caster(map, moving, o, disk.at(i), k) < 0.0f ? 1.0f : 0.0f;
    out.write(float4(lit / float(k.taps)), g, slice);
}
kernel void lamp_accum(texture2d_array<float, access::read> now [[texture(0)]], texture2d_array<float> hist [[texture(1)]], texture2d_array<float, access::write> out [[texture(2)]],
                       texture2d<uint, access::read> geo [[texture(3)]], texture2d<uint, access::read> was [[texture(4)]], constant LM &k [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]])
{
    const uint2 g = geo.read(p, 1u).xy;
    float moved = 0.0f;
    const float2 uv = g.y == 0u || geo_held(g) || k.valid == 0u ? float2(-1.0f) : lamps_before(p * 2u, geo_z(g), was, k, moved);
    // its texel here has its centre at p + 0.5 for the pixel 2 p
    const float2 to = uv - 0.5f / float2(k.size) + 0.5f / float2(k.half_size);
    for (uint s = 0; s < k.count; s++) {
        float c = now.read(p, s).x;
        if (uv.x >= 0.0f && (k.valid >> s & 1u) != 0u) {
            float sum = 0.0f, sq = 0.0f;
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
                float q = now.read(uint2(clamp(int2(p) + int2(x, y) * 2, int2(0), int2(k.half_size) - 1)), s).x;
                sum += q; sq += q * q;
            }
            const float m = sum / 9.0f, dev = sqrt(max(sq / 9.0f - m * m, 0.0f)) * 1.25f + 0.02f;
            c = mix(clamp(hist.sample(s_before, to, s).x, m - dev, m + dev), c, mix(0.08f, 0.3f, saturate(moved / 16.0f)));
        }
        out.write(float4(c), p, s);
    }
}
kernel void lamp_apply(texture2d_array<float, access::read> lit [[texture(0)]], texture2d_array<float, access::write> out [[texture(1)]],
                       texture2d<uint, access::read> geo [[texture(2)]], texture2d<float, access::read> visibility [[texture(3)]], constant LM &k [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]])
{
    const uint2 g = geo.read(p).xy;
    if (g.y == 0u) { out.write(float4(1.0f), p, 0u); out.write(float4(1.0f), p, 1u); return; }
    const float z = geo_z(g), same = 1.0f / (0.5f + 0.004f * z);
    const Plane beside(geo_pos(float2(p), z, k), geo_normal(g), k);
    const int2 b = int2(p) >> 1, top = int2(k.half_size) - 1;
    const float2 f = float2(p & 1u) * 0.5f;
    float w[4], n = 0.0f;
    uint2 at[4];
    for (int i = 0; i < 4; i++) {                                        // the nearby samples that lie on the same surface
        const int2 o = int2(i & 1, i >> 1), q = min(b + o, top);
        const uint2 s = geo.read(uint2(q), 1u).xy;
        at[i] = uint2(q);
        w[i] = s.y == 0u ? 0.0f : ((o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y) + 0.01f) * (exp(-abs(beside(float2(q * 2), geo_z(s))) * same) + 1e-4f);
        n += w[i];
    }
    const float open = (k.on & 1u) != 0u && !geo_held(g) ? pow(saturate(visibility.read(p).x), 1.0f / 2.2f) : 1.0f;
    float4 all[2] = { float4(1.0f), float4(1.0f) };
    for (uint s = 0; s < k.count; s++) {
        float c = 0.0f;
        for (int i = 0; i < 4; i++) c += lit.read(at[i], s).x * w[i];
        all[s >> 2][s & 3u] = n > 0.0f ? mix(k.dark[s >> 2][s & 3u], 1.0f, saturate(c / n)) : 1.0f;
    }
    out.write(all[0] * open, p, 0u);
    out.write(all[1] * open, p, 1u);
}
