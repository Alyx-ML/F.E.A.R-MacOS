// Indirect light (gp_enhance.m, indirect_light()): the light that lit surfaces on the screen throw onto their surroundings.
// Compiled together with enhance.metal. The method is the visibility bitmask of O. Therrien, Y. Levesque, G. Gilet, "Screen
// Space Indirect Lighting with Visibility Bitmask" (2023); the code is written for this port.
//   gi_prep   normal and view depth at half size, packed into 64 bits (every pass reads them many times)
//   gi_trace  walks away from the pixel in a few directions on the screen. Each sample covers a range of angles above the
//             surface; the part of it that no nearer sample has covered sends the light of the sample to the pixel.
//   gi_accum  mean over the last frames, at the place the surface had then
//   gi_blur   smooths what is left of the noise along the surface; three passes with a growing distance
//   gi_fs     adds the result, times the color of the surface (tDiffuseMap), to the scene
struct GI {
    float4 proj;                    // as in PC
    float4 prev[4];                 // view space -> clip space of the last frame (rows)
    uint2 size, traced;             // screen, half size
    uint slices, steps, frame, valid;
    float radius, intensity, thickness; uint show;
};
constant int GI_DIV = 2;
static float3 gi_pos(int2 g, float z, constant GI &k)
{
    float2 ndc = float2(float(g.x * GI_DIV) / float(k.size.x) * 2.0f - 1.0f, 1.0f - float(g.y * GI_DIV) / float(k.size.y) * 2.0f);
    return float3(ndc * z / k.proj.xy, z);
}

static uint2 gi_pack(float3 n, float z)                                 // octahedral normal
{
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    float2 e = n.z >= 0.0f ? n.xy : (1.0f - abs(n.yx)) * select(float2(-1.0f), float2(1.0f), n.xy >= 0.0f);
    return uint2(pack_float_to_snorm2x16(e), as_type<uint>(z));
}
static float gi_depth(uint2 g) { return as_type<float>(g.y); }
static float3 gi_normal(uint2 g)
{
    float2 e = unpack_snorm2x16_to_float(g.x);
    float3 n = float3(e, 1.0f - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += select(float2(t), float2(-t), n.xy >= 0.0f);
    return normalize(n);
}

kernel void gi_prep(depth2d<float, access::read> zt [[texture(0)]], texture2d<uint, access::write> out [[texture(1)]],
                    constant GI &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    int2 p = min(int2(g) * GI_DIV, int2(k.size) - 1);
    if (zt.read(uint2(p)) >= 1.0f) { out.write(uint4(0u), g); return; }        // sky: depth 0
    float3 v = view_pos(zt, p, k);
    out.write(uint4(gi_pack(normal_at(zt, p, v, k), v.z), 0u, 0u), g);
}

kernel void gi_trace(texture2d<uint, access::read> geo [[texture(0)]], texture2d<float> scene [[texture(1)]],
                     texture2d<float, access::write> out [[texture(2)]], texture2d<float> last [[texture(3)]],
                     texture2d<float> albedo [[texture(4)]], constant GI &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    constexpr sampler tri(filter::linear, mip_filter::linear, address::clamp_to_edge);
    uint2 cg = geo.read(g).xy;
    float4 c = float4(gi_normal(cg), gi_depth(cg));
    if (c.w <= 0.0f) { out.write(float4(0.0f), g); return; }
    float3 P = gi_pos(int2(g), c.w, k), V = -normalize(P), N = c.xyz;
    P += N * (0.2f + 0.001f * c.w);
    const int2 hi = int2(k.traced) - 1;
    float reach = clamp(k.radius * k.proj.x * 0.5f * float(k.traced.x) / c.w, 8.0f, 0.4f * float(k.traced.x));       // pixels
    // near the edges of the screen half of a wide reach would see nothing
    float2 at = (float2(g) + 0.5f) / float2(k.traced), rim = min(at, 1.0f - at);
    reach = max(reach * saturate(10.0f * min(rim.x, rim.y) + 0.6f), 8.0f);
    uint2 seed = g + uint2(5, 11) * (k.frame % 64u);
    float turn = noise(seed), jit = fract(noise(seed + uint2(37, 17)) + 0.61803399f * float(k.frame % 64u));
    float thick = k.thickness + 0.01f * c.w;
    float3 sum = 0.0f;
    float weight = 0.0f;
    for (uint s = 0; s < k.slices; s++) {
        float phi = (float(s) + turn) * M_PI_F / float(k.slices);
        float2 dir = float2(cos(phi), sin(phi));                         // on the screen, y down
        float3 d3 = float3(dir.x, -dir.y, 0.0f), od = d3 - dot(d3, V) * V, axis = normalize(cross(od, V));
        float3 pn = N - axis * dot(N, axis);
        float len = length(pn);
        if (len < 1e-4f) continue;
        float n = sign(dot(od, pn)) * acos(clamp(dot(pn, V) / len, -1.0f, 1.0f));        // angle of the normal in the slice
        uint covered = 0u;
        for (int side = -1; side <= 1; side += 2) for (uint i = 0; i < k.steps; i++) {
            float f = (float(i) + jit) / float(k.steps), dist = 1.0f + reach * f * f;
            int2 q = int2(floor(float2(g) + 0.5f + dir * dist * float(side)));
            if (any(q < 0) || any(q > hi)) break;
            uint2 o = geo.read(uint2(q)).xy;
            if (o.y == 0u) continue;
            float3 D = gi_pos(q, gi_depth(o), k) - P, l = normalize(D);
            float a = float(side) * acos(clamp(dot(l, V), -1.0f, 1.0f)), b = float(side) * acos(clamp(dot(normalize(D - V * thick), V), -1.0f, 1.0f));
            float2 u = saturate((float2(min(a, b), max(a, b)) - n) / M_PI_F + 0.5f);
            uint first = min(uint(u.x * 32.0f), 31u), count = min(uint(round((u.y - u.x) * 32.0f)), 32u - first);
            if (count == 0u) continue;
            uint bits = (0xffffffffu >> (32u - count)) << first, fresh = bits & ~covered;
            covered |= bits;
            if (fresh == 0u) continue;
            float w = float(popcount(fresh)) / 32.0f * saturate(dot(N, l)) * smoothstep(0.0f, 0.15f, -dot(gi_normal(o), l));
            if (w <= 0.0f) continue;
            float lod = clamp(log2(max(2.0f * reach * f / float(k.steps), 1.0f)), 0.0f, 5.0f);
            float2 uq = (float2(q) + 0.5f) / float2(k.traced);
            float3 L = scene.sample(tri, uq, level(lod)).rgb;
            if (k.valid != 0u) {                                         // what the surface over there received in the last frame: further bounces
                float4 h = float4(gi_pos(q, gi_depth(o), k), 1.0f);
                float3 r = float3(dot(k.prev[0], h), dot(k.prev[1], h), dot(k.prev[3], h));
                float2 uv = float2(r.x / r.z * 0.5f + 0.5f, 0.5f - r.y / r.z * 0.5f) + 0.5f / float2(k.traced);
                if (r.z > 0.0f && all(uv > 0.0f) && all(uv < 1.0f)) {
                    float4 b = last.sample(lin, uv);
                    if (abs(b.a - r.z) < 1.0f + 0.03f * r.z) L += 1.5f * min(b.rgb, 2.0f) * decode(albedo.sample(lin, uq).rgb);
                }
            }
            // a single very bright sample would flicker: the mean is taken of L / (1 + luminance) and turned back below
            sum += L * w / (1.0f + dot(L, float3(0.2126f, 0.7152f, 0.0722f)));
            weight += w;
        }
    }
    if (weight > 0.0f) {
        sum /= weight;
        sum *= weight / max(1.0f - dot(sum, float3(0.2126f, 0.7152f, 0.0722f)), 0.1f);
    }
    out.write(float4(sum * (0.5f * M_PI_F) / float(k.slices), c.w), g);
}

kernel void gi_accum(texture2d<float, access::read> now [[texture(0)]], texture2d<float> hist [[texture(1)]],
                     texture2d<float, access::write> out [[texture(2)]], constant GI &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float4 c = now.read(g);
    if (k.valid != 0u && c.w > 0.0f) {
        float4 h = float4(gi_pos(int2(g), c.w, k), 1.0f);
        float3 q = float3(dot(k.prev[0], h), dot(k.prev[1], h), dot(k.prev[3], h));
        float2 uv = float2(q.x / q.z * 0.5f + 0.5f, 0.5f - q.y / q.z * 0.5f) + 0.5f / float2(k.traced);
        if (q.z > 0.0f && all(uv > 0.0f) && all(uv < 1.0f) && abs(hist.sample(s_near, uv).a - q.z) < 1.0f + 0.03f * q.z) {
            // lights of this game flicker: the history may not leave the range of the pixels around
            float3 m1 = 0.0f, m2 = 0.0f;
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
                float3 s = now.read(uint2(clamp(int2(g) + int2(x, y) * 3, int2(0), int2(k.traced) - 1))).rgb;
                m1 += s; m2 += s * s;
            }
            m1 /= 9.0f;
            float3 dev = sqrt(max(m2 / 9.0f - m1 * m1, 0.0f)) + 0.002f;
            c.rgb = mix(clamp(hist.sample(lin, uv).rgb, m1 - dev, m1 + dev), c.rgb, 0.07f);
        }
    }
    out.write(c, g);
}

kernel void gi_blur(texture2d<float, access::read> in [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]],
                    texture2d<float, access::write> out [[texture(2)]], constant GI &k [[buffer(0)]], constant int &gap [[buffer(1)]],
                    uint2 g [[thread_position_in_grid]])
{
    uint2 cg = geo.read(g).xy;
    float4 c = float4(gi_normal(cg), gi_depth(cg));
    if (c.w <= 0.0f) { out.write(float4(0.0f), g); return; }
    float3 v = gi_pos(int2(g), c.w, k), sum = 0.0f;
    float n = 0.0f;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 q = int2(g) + int2(x, y) * gap;
        if (any(q < 0) || any(q >= int2(k.traced))) continue;
        uint2 o = geo.read(uint2(q)).xy;
        if (o.y == 0u) continue;
        float f = saturate(dot(gi_normal(o), c.xyz)); f *= f; f *= f;
        float w = (x == 0 ? 0.5f : 0.25f) * (y == 0 ? 0.5f : 0.25f) * f * f *
                  exp(-abs(dot(gi_pos(q, gi_depth(o), k) - v, c.xyz)) / (0.5f + 0.004f * c.w));
        sum += in.read(uint2(q)).rgb * w; n += w;
    }
    out.write(float4(n > 1e-5f ? sum / n : in.read(g).rgb, c.w), g);
}

fragment float4 gi_fs(FV in [[stage_in]], float4 dst [[color(0)]], texture2d<float, access::read> light [[texture(0)]],
                      depth2d<float, access::read> zt [[texture(1)]], texture2d<float, access::read> albedo [[texture(2)]], constant GI &k [[buffer(0)]])
{
    int2 p = int2(in.pos.xy);
    if (zt.read(uint2(p)) >= 1.0f) return k.show != 0u ? float4(0.0f, 0.0f, 0.0f, dst.a) : dst;
    float3 v = view_pos(zt, p, k), N = normal_at(zt, p, v, k), sum = 0.0f;
    float2 h = float2(p) / float(GI_DIV);
    int2 b = int2(floor(h)), top = int2(k.traced) - 1;
    float2 f = h - float2(b);
    float n = 0.0f;
    for (int i = 0; i < 4; i++) {                                        // the nearby samples that lie on the same surface
        int2 o = int2(i & 1, i >> 1), q = clamp(b + o, int2(0), top);
        float4 s = light.read(uint2(q));
        float w = ((o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y) + 0.01f) * (s.a > 0.0f ? exp(-abs(dot(gi_pos(q, s.a, k) - v, N)) / (0.5f + 0.004f * v.z)) + 1e-4f : 0.0f);
        sum += s.rgb * w; n += w;
    }
    float3 e = n > 0.0f ? sum / n * k.intensity : float3(0.0f);
    e = max(mix(float3(dot(e, float3(0.2126f, 0.7152f, 0.0722f))), e, 1.35f), 0.0f);          // the color of the light shows better
    e /= 1.0f + 0.6f * max3(e.r, e.g, e.b);                              // next to bright surfaces the light levels off
    if (k.show != 0u) return float4(encode(e), dst.a);
    return float4(encode(decode(max(dst.rgb, 0.0f)) + e * decode(albedo.read(uint2(p)).rgb)), dst.a);
}
