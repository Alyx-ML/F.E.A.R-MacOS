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
    uint shadow, steps; float hands, stride; // shadow: there is a map. steps: at most, stride: their length. hands: above 0 when the light is in the player's hands: 1 / PC.focus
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
            float r = length(k.hands > 0.0f ? q * float3(k.hands, k.hands, 1.0f) : q), m = max3(a.x, a.y, a.z), s = r / k.light.w, along = (p.z * ray - ahead) / max(r, 1.0f), on = saturate(0.5f - 0.5f * along);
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
            float r = length(k.hands > 0.0f ? q * float3(k.hands, k.hands, 1.0f) : q), m = max3(a.x, a.y, a.z), s = r / k.light.w;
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
