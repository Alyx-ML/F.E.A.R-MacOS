// The look of a film camera (gp_enhance.m, film_look() and depth_of_field()). Compiled together with enhance.metal.
//   film_focus  what the camera looks at, and whether there is a weapon in the picture
//   dof_fs      what lies far behind that gets soft, as with a lens. Nothing in front of it does, nor the weapon
//   film_sum    the brightness of the picture before and after the grading; from it the point that the contrast turns around
//   film_fs     contrast in the middle tones, cool shadows and warm lights, darker corners, a little grain. The picture as a whole stays
//               as bright as it was. Drawn before the HUD
struct FM {
    uint2 size;                     // of the picture
    float aim, slow;                // 0..1: how far the player has zoomed in; slow motion
    float passed, scale;            // seconds since the last frame; pixels per pixel of a 1080 lines high picture
    uint grain, fresh;              // changes 24 times a second; 1: nothing is known from the last frame
};
struct FilmFocus { float near, story; };                                 // 1 / distance in meters; 1: a scene without a weapon in the hands
struct FilmTone { float pivot; uint valid; };

// ------------------------------------------------------------------------------------------------ depth of field
// 256 threads look at a few places each, and the first adds up what they have found
kernel void film_focus(texture2d<uint, access::read> geo [[texture(0)]], constant FM &k [[buffer(0)]], device FilmFocus &s [[buffer(1)]],
                       threadgroup float3 *part [[threadgroup(0)]], uint g [[thread_index_in_threadgroup]])
{
    // the middle of the picture; what is near counts for more than what is behind it
    const float2 cell = float2(g & 15u, g >> 4u) + 0.5f, o = cell / 8.0f - 1.0f;
    uint2 at = geo.read(uint2((0.5f + o * float2(0.16f, 0.2f)) * float2(k.size))).xy;
    float3 found = 0.0f;
    if (!geo_held(at)) {
        const float w = exp(-1.5f * dot(o, o)), n = at.y == 0u ? 0.0f : 100.0f / max(geo_z(at), 20.0f);
        found.xy = float2(w * n * n * n, w);
    }
    for (uint i = 0; i < 2u; i++) {                                      // the weapon, all over the picture
        at = geo.read(uint2((cell + float2(i == 0u ? -0.25f : 0.25f, 0.0f)) / 16.0f * float2(k.size))).xy;
        found.z += geo_held(at) ? 1.0f : 0.0f;
    }
    part[g] = found;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (g != 0u) return;
    for (uint i = 1; i < 256u; i++) found += part[i];
    const float near = found.y > 0.0f ? pow(found.x / found.y, 1.0f / 3.0f) : s.near, story = found.z < 3.0f && k.aim < 0.05f ? 1.0f : 0.0f;
    const bool fresh = k.fresh != 0u || !isfinite(s.near) || !isfinite(s.story);
    s.near = fresh ? near : mix(s.near, near, 1.0f - exp(-k.passed / 0.22f));
    s.story = fresh ? 0.0f : mix(s.story, story, 1.0f - exp(-k.passed / (story > s.story ? 0.6f : 0.2f)));
}
// the radius of the blur in pixels, as a lens draws what is behind the point it is set to: it grows with 1 / distance
static float film_blur(uint2 g, constant FM &k, device const FilmFocus &s)
{
    if (geo_held(g)) return 0.0f;
    const float behind = 10.0f * max(s.near * 0.85f - 0.03f - (g.y == 0u ? 0.0f : 100.0f / geo_z(g)), 0.0f);
    return k.scale * max3(min(1.7f * behind, 7.0f) * s.story, min(1.3f * behind, 3.5f) * k.slow, min(behind, 2.5f) * k.aim);
}
fragment float4 dof_fs(FV in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<uint, access::read> geo [[texture(1)]],
                       constant FM &k [[buffer(0)]], device const FilmFocus &s [[buffer(1)]])
{
    const uint2 p = uint2(in.pos.xy);
    const float4 here = scene.read(p);
    const float own = film_blur(geo.read(p).xy, k, s);
    if (own < 0.5f) return here;
    // in light, not in the picture's encoding, so that lamps become discs
    float3 c = clamp(select(float3(0.0f), here.rgb, isfinite(here.rgb)), 0.0f, 8.0f), sum = c * c;
    float all = 1.0f;
    const int n = clamp(int(0.55f * own * own) + 10, 14, 64);
    for (int i = 0; i < n; i++) {
        const float r = own * sqrt((float(i) + 0.5f) / float(n)), a = 2.3999632f * float(i);
        const float2 at = clamp(in.pos.xy + r * float2(cos(a), sin(a)), 0.5f, float2(k.size) - 0.5f);
        // only what is blurred this far itself: nothing sharp in front runs into the background
        const float w = saturate(film_blur(geo.read(uint2(at)).xy, k, s) - r + 1.0f);
        if (w <= 0.0f) continue;
        c = scene.sample(s_bloom, at / float2(k.size)).rgb;
        c = clamp(select(float3(0.0f), c, isfinite(c)), 0.0f, 8.0f);
        sum += w * c * c; all += w;
    }
    return float4(mix(here.rgb, sqrt(sum / all), smoothstep(0.5f, 1.3f, own)), here.a);
}

// ------------------------------------------------------------------------------------------------ grading
constant float3 FILM_Y = float3(0.2126f, 0.7152f, 0.0722f);
constant float FILM_CONTRAST = 1.12f, FILM_CORNER = 0.16f;
// Of light these are 0.915 1 1.15 and 1.06 1 0.89, with the brightness of 1 each. All here is done in the picture's own encoding, which is
// near enough to light to the power of 1 / 2.2 and saves the way there and back.
constant float3 FILM_COOL = float3(0.9641f, 1.0037f, 1.0696f), FILM_WARM = float3(1.0258f, 0.9990f, 0.9475f);
// c: as the picture has it, 1 is white. at: -1..1 on the screen
static float3 film(float3 c, float2 at, float pivot)
{
    const float m = max3(c.r, c.g, c.b), v = min(sqrt(dot(c * c, FILM_Y)), 1.0f);
    if (v <= 1e-3f) return c;
    // the curve above the pivot is the one below it, turned around
    const bool low = v < pivot;
    const float part = pow(low ? v / pivot : (1.0f - v) / (1.0f - pivot), FILM_CONTRAST);
    float gain = max(low ? pivot * part : 1.0f - (1.0f - pivot) * part, 0.975f * v) / v;           // dark places stay as readable as they were
    if (gain > 1.0f) gain = clamp(max(m, 0.985f) / m, 1.0f, gain);       // nothing gets clipped that was not
    const float3 tone = mix(mix(FILM_COOL, FILM_WARM, smoothstep(0.12f, 0.62f, v)), float3(1.0f), smoothstep(0.85f, 1.0f, v));
    const float r = dot(at, at) * 0.5f;                                  // 1 in the corners; a dim room keeps them
    return c * gain * tone * (1.0f - 0.46f * FILM_CORNER * smoothstep(0.08f, 0.28f, pivot) * r * r * (3.0f - 2.0f * r));
}
kernel void film_sum(texture2d<float, access::read> t [[texture(0)]], constant FM &k [[buffer(0)]], device FilmTone &s [[buffer(1)]],
                     threadgroup float3 *part [[threadgroup(0)]], uint g [[thread_index_in_threadgroup]])
{
    const float pivot = k.fresh != 0u || s.valid == 0u || !isfinite(s.pivot) ? 0.2f : s.pivot;
    float3 found = 0.0f;
    for (uint i = 0; i < 6u; i++) {
        const float2 uv = (float2((g & 15u) * 3u + i % 3u, (g >> 4u) * 2u + i / 3u) + 0.5f) / float2(48.0f, 32.0f);
        float3 c = t.read(uint2(uv * float2(k.size))).rgb;
        c = clamp(select(float3(0.0f), c, isfinite(c)), 0.0f, 1.0f);
        found.xy += float2(dot(decode_near(c), FILM_Y), dot(decode_near(film(c, uv * 2.0f - 1.0f, pivot)), FILM_Y));
    }
    part[g] = found;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (g != 0u) return;
    for (uint i = 1; i < 256u; i++) found += part[i];
    s.valid = 1u;
    s.pivot = found.x > 0.05f ? clamp(pivot + (1.0f - exp(-k.passed / 0.25f)) * clamp(2.0f * (found.y / found.x - 1.0f), -0.2f, 0.2f), 0.04f, 0.7f) : pivot;
}
static float film_hash(int2 p, uint n) { uint h = uint(p.x) * 73856093u ^ uint(p.y) * 19349663u ^ n * 83492791u; h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15; return float((h & 0xffffu) + (h >> 16)) / 65535.0f - 1.0f; }
fragment float4 film_fs(FV in [[stage_in]], float4 dst [[color(0)]], constant FM &k [[buffer(0)]], device const FilmTone &s [[buffer(1)]])
{
    const float2 size = float2(k.size);
    float3 c = select(float3(0.0f), max(dst.rgb, 0.0f), isfinite(dst.rgb));
    c = film(c, in.pos.xy / size * 2.0f - 1.0f, s.pivot);
    // As large as on film, whatever the resolution, and gone in the black and in what shines
    const float2 at = in.pos.xy / max(k.scale, 1.0f); const int2 b = int2(floor(at)); const float2 f = at - float2(b);
    const float n = mix(mix(film_hash(b, k.grain), film_hash(b + int2(1, 0), k.grain), f.x), mix(film_hash(b + int2(0, 1), k.grain), film_hash(b + 1, k.grain), f.x), f.y);
    const float v = dot(c, FILM_Y);
    c *= 1.0f + 0.014f * n * smoothstep(0.02f, 0.2f, v) * (1.0f - smoothstep(0.55f, 0.95f, v));
    return float4(c, dst.a);
}
