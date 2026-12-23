// Indirect light (gp_enhance.m, indirect_light()): the light that lit surfaces on the screen throw onto their surroundings.
// Compiled together with enhance.metal. The method is the visibility bitmask of O. Therrien, Y. Levesque, G. Gilet, "Screen
// Space Indirect Lighting with Visibility Bitmask" (2023); the code is written for this port.
//   half_scene  (enhance.metal) the light that the surfaces send: the scene at half size, with mip levels
//   gi_trace    walks away from the pixel in a few directions on the screen. Each sample covers a range of angles above the
//               surface; the part of it that no nearer sample has covered sends the light of the sample to the pixel.
//   gi_accum    mean over the last frames, at the place the surface had then
//   gi_blur     smooths what is left of the noise along the surface; three passes with a growing distance
//   apply_fs    (enhance.metal) adds the result, times the color of the surface (tDiffuseMap), to the scene
struct GI {
    float4 proj;                    // as in GB
    float4 prev[4];                 // view space -> clip space of the last frame (rows)
    uint2 size, traced;             // screen, half size
    uint slices, steps, frame, valid;
    float radius, intensity, thickness; uint show;
};
static float3 gi_pos(int2 g, float z, constant GI &k) { return geo_pos(float2(g * 2), z, k); }
static float2 gi_acos(float2 c)                                          // within 0.01, a tenth of a sector
{
    float2 a = abs(c), r = sqrt(max(1.0f - a, 0.0f)) * (1.5707963f - 0.156583f * a);
    return select(r, M_PI_F - r, c < 0.0f);
}

kernel void gi_trace(texture2d<uint, access::read> geo [[texture(0)]], texture2d<float> scene [[texture(1)]],
                     texture2d<float, access::write> out [[texture(2)]], texture2d<float> far_l [[texture(3)]], texture2d<float> far_d [[texture(4)]],
                     constant GI &k [[buffer(0)]], constant DD &dd [[buffer(1)]], device const Probe *probes [[buffer(2)]], uint2 g [[thread_position_in_grid]])
{
    constexpr sampler tri(filter::linear, mip_filter::linear, address::clamp_to_edge);
    uint2 cg = geo.read(g, 1u).xy;
    float4 c = float4(geo_normal(cg), geo_z(cg));
    if (cg.y == 0u) { out.write(float4(0.0f), g); return; }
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
    uint open = 0u;                                                      // parts of the view above the surface where the screen shows nothing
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
            // samples far from each other come from smaller levels, which stay in the cache
            float lod = log2(max(2.0f * reach * f / float(k.steps), 1.0f));
            uint mip = uint(clamp(int(lod) - 1, 0, 2));
            q = (q >> mip) << mip;
            uint2 o = geo.read(uint2(q) >> mip, 1u + mip).xy;
            if (o.y == 0u) {                                             // the sky, also behind a window: it covers what lies between two samples
                float3 l = normalize(gi_pos(q, 1.0f, k));
                float u = saturate((float(side) * gi_acos(float2(clamp(dot(l, V), -1.0f, 1.0f))).x - n) / M_PI_F + 0.5f);
                uint first = min(uint(u * 32.0f), 31u), bits = (7u << first) & ~covered;
                float w = float(popcount(bits)) / 32.0f * saturate(dot(N, l));
                covered |= bits;
                if (w <= 0.0f) continue;
                float3 L = scene.sample(tri, (float2(q) + 0.5f) / float2(k.traced), level(min(lod, 5.0f))).rgb;
                sum += L * w / (1.0f + dot(L, float3(0.2126f, 0.7152f, 0.0722f)));
                weight += w;
                continue;
            }
            float3 D = gi_pos(q, geo_z(o), k) - P;
            float dd = dot(D, D), dv = dot(D, V), il = rsqrt(max(dd, 1e-8f));
            float3 l = D * il;
            // the angles to the front of the sample and to its back, `thick` behind it
            float2 ab = float(side) * gi_acos(clamp(float2(dv * il, (dv - thick) * rsqrt(max(dd - 2.0f * thick * dv + thick * thick, 1e-8f))), -1.0f, 1.0f));
            float2 u = saturate((float2(min(ab.x, ab.y), max(ab.x, ab.y)) - n) / M_PI_F + 0.5f);
            uint first = min(uint(u.x * 32.0f), 31u), count = min(uint(round((u.y - u.x) * 32.0f)), 32u - first);
            if (count == 0u) continue;
            uint bits = (0xffffffffu >> (32u - count)) << first, fresh = bits & ~covered;
            covered |= bits;
            if (fresh == 0u) continue;
            float w = float(popcount(fresh)) / 32.0f * saturate(dot(N, l)) * smoothstep(0.0f, 0.15f, -dot(geo_normal(o), l));
            if (w <= 0.0f) continue;
            float3 L = scene.sample(tri, (float2(q) + 0.5f) / float2(k.traced), level(min(lod, 5.0f))).rgb;
            // a single very bright sample would flicker: the mean is taken of L / (1 + luminance) and turned back below
            sum += L * w / (1.0f + dot(L, float3(0.2126f, 0.7152f, 0.0722f)));
            weight += w;
        }
        open += popcount(~covered);
    }
    if (weight > 0.0f) {
        sum /= weight;
        sum *= weight / max(1.0f - dot(sum, float3(0.2126f, 0.7152f, 0.0722f)), 0.1f);
    }
    sum *= (0.5f * M_PI_F) / float(k.slices);
    if (dd.count != 0u && open != 0u) sum += far_light(gi_pos(int2(g), c.w, k), N, dd, probes, far_l, far_d) * float(open) / float(32u * k.slices);
    out.write(float4(sum, c.w), g);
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
    uint2 cg = geo.read(g, 1u).xy;
    float4 c = float4(geo_normal(cg), geo_z(cg));
    if (c.w <= 0.0f) { out.write(float4(0.0f), g); return; }
    float3 sum = 0.0f;
    float n = 0.0f, same = 1.0f / (0.5f + 0.004f * c.w);
    const Plane beside(gi_pos(int2(g), c.w, k), c.xyz, k);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 q = int2(g) + int2(x, y) * gap;
        if (any(q < 0) || any(q >= int2(k.traced))) continue;
        uint2 o = geo.read(uint2(q), 1u).xy;
        if (o.y == 0u) continue;
        float f = saturate(dot(geo_normal(o), c.xyz)); f *= f; f *= f;
        float w = (x == 0 ? 0.5f : 0.25f) * (y == 0 ? 0.5f : 0.25f) * f * f *
                  exp(-abs(beside(float2(q * 2), geo_z(o))) * same);
        sum += in.read(uint2(q)).rgb * w; n += w;
    }
    out.write(float4(n > 1e-5f ? sum / n : in.read(g).rgb, c.w), g);
}
