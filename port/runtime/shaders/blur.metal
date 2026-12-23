// Motion blur (gp_enhance.m, motion_blur()), after the reconstruction filter of McGuire et al. 2012 ("A Reconstruction Filter for
// Plausible Motion Blur"), written for this port. Compiled together with enhance.metal and smaa.metal.
//   blur_prep   how far each pixel moves while the shutter is open, in pixels, and its depth
//   blur_tile   the fastest motion in each tile;  blur_near: ... in the 3x3 tiles around it
//   blur_fs     the mean along that motion. A sample counts where its own surface, or the one at the pixel, sweeps over the distance
//               between them; what does not move stays sharp beside what does.
struct BL {
    float4 proj; float4 prev[4];    // as in MO
    uint2 size; uint tile, camera;  // camera 0: only what moves by itself, not what the turning camera moves
    float open, most;               // part of the frame's motion that is seen; longest blur in pixels
    uint held, pad;                 // 1: geo tells the weapon in the player's hands
};
kernel void blur_prep(texture2d<float, access::read> motion [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                      texture2d<uint, access::read> geo [[texture(2)]], constant BL &k [[buffer(0)]], uint2 p [[thread_position_in_grid]])
{
    const uint2 from = p * uint2(motion.get_width(), motion.get_height()) / k.size;          // smaller, if MetalFX has scaled the scene up
    float4 m = motion.read(from);
    float2 v = m.xy;
    // The weapon and the arms go with the camera: what they move on the screen is their own motion, such as reloading, also while the player turns.
    if (k.camera == 0u && !(k.held != 0u && geo_held(geo.read(from).xy))) {
        float4 h = float4(geo_pos(float2(p), m.z, k), 1.0f);
        float3 q = float3(dot(k.prev[0], h), dot(k.prev[1], h), dot(k.prev[3], h));
        float2 own = v;
        if (q.z > 1e-6f) own -= float2(p) / float2(k.size) - float2(q.x / q.z * 0.5f + 0.5f, 0.5f - q.y / q.z * 0.5f);
        // What the camera follows stays sharp, as it does for the eye.
        if (dot(own, own) < dot(v, v)) v = own;
    }
    if (any(abs(v) > 0.4f)) v = 0.0f;                                    // a cut, or something that was put elsewhere
    v *= float2(k.size) * k.open;
    float l = length(v);
    v *= smoothstep(0.6f, 1.8f, l) * min(1.0f, k.most / max(l, 1e-3f));
    out.write(float4(v, m.z, 0.0f), p);
}
kernel void blur_tile(texture2d<float, access::read> speed [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                      constant BL &k [[buffer(0)]], uint2 g [[thread_position_in_grid]])
{
    float2 best = 0.0f; float most = 0.0f;
    uint2 from = g * k.tile, to = min(from + k.tile, k.size);
    for (uint y = from.y; y < to.y; y++) for (uint x = from.x; x < to.x; x++) {
        float2 v = speed.read(uint2(x, y)).xy;
        float l = dot(v, v);
        if (l > most) { most = l; best = v; }
    }
    out.write(float4(best, 0.0f, 0.0f), g);
}
kernel void blur_near(texture2d<float, access::read> tiles [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 g [[thread_position_in_grid]])
{
    int2 hi = int2(tiles.get_width(), tiles.get_height()) - 1;
    float2 best = 0.0f; float most = 0.0f;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float2 v = tiles.read(uint2(clamp(int2(g) + int2(x, y), int2(0), hi))).xy;
        float l = dot(v, v);
        if (l > most) { most = l; best = v; }
    }
    out.write(float4(best, 0.0f, 0.0f), g);
}
fragment float4 blur_fs(FV in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float, access::read> speed [[texture(1)]],
                        texture2d<float, access::read> near [[texture(2)]], constant BL &k [[buffer(0)]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    uint2 p = uint2(in.pos.xy);
    float3 here = scene.read(p).rgb;
    // the borders of the tiles are blended by chance
    float2 at = (float2(p) + (float2(noise(p + uint2(23u, 5u)), noise(p + uint2(7u, 41u))) - 0.5f) * 0.5f * float(k.tile)) / float(k.tile);
    float2 along = near.read(uint2(clamp(at, 0.0f, float2(near.get_width(), near.get_height()) - 1.0f))).xy;
    float far = length(along);
    if (far < 0.5f) return float4(here, 1.0f);
    float3 me = speed.read(p).xyz;
    const float mine = 0.5f * length(me.xy), soft = 1.0f / (2.0f + 0.03f * me.z), turn = noise(p);
    const int n = 2 * clamp(int(far * 0.3f), 4, 9);
    // every other sample follows the pixel's own motion, where it differs from the fastest one around
    const float2 own = mine > 0.5f ? me.xy : along;
    float3 sum = 0.0f; float weight = 0.0f;
    const float2 size = float2(k.size);
    for (int i = 0; i < n; i++) {
        float t = (float(i) + turn) / float(n) - 0.5f;
        float2 way = (i & 1) ? own : along, q = float2(p) + 0.5f + way * t;
        if (any(q < 0.0f) || any(q >= size)) continue;
        float3 s = speed.read(uint2(q)).xyz;
        float dist = abs(t) * length(way), its = 0.5f * length(s.xy);
        float front = saturate(1.0f + (me.z - s.z) * soft), back = saturate(1.0f + (s.z - me.z) * soft);
        float w = min(1.0f, front * saturate(1.5f * (1.0f - dist / (its + 0.5f))) + back * saturate(1.5f * (1.0f - dist / (mine + 0.5f))));
        sum += decode(max(scene.sample(lin, q / size).rgb, 0.0f)) * w; weight += w;
    }
    const float rest = max(float(n) - weight, 0.0f);
    return float4(encode((sum + decode(max(here, 0.0f)) * rest) / (weight + rest)), 1.0f);
}
