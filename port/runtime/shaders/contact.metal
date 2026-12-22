// Contact shadows (gp_enhance.m, contact_shadows()): the screen-space shadows of Bend Studio ("Inside Bend: Screen Space
// Shadows", Days Gone), derived from bend_sss_gpu.h. Compiled together with enhance.metal. The dispatch list is in gp_contact.c.
//
//   Copyright 2023 Sony Interactive Entertainment.
//
//   Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in
//   compliance with the License. You may obtain a copy of the License at
//
//       http://www.apache.org/licenses/LICENSE-2.0
//
//   Unless required by applicable law or agreed to in writing, software distributed under the License is
//   distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See
//   the License for the specific language governing permissions and limitations under the License.
//
//   Changes from the original: the shader is written in the Metal shading language and the dispatch list in C (both taken from the
//   author's port of Singularity); depth reads outside the texture give the far depth; pixels at the far depth get no shadow;
//   the shadow fades out with the view distance; the debug outputs are not included; the lights are the game's own, one after
//   the other, inside the part of the screen that each one reaches, and only where pcss_tiles found that light arrives.
#define SSS_WAVE 64
#define SSS_SAMPLES 60
#define SSS_HARD 4                          // samples next to the pixel, whose shadow is not softened
#define SSS_FADE 8                          // samples at the end, which fade out
#define SSS_READS (SSS_SAMPLES / SSS_WAVE + 2)
struct SS {
    float4 light;                           // on the screen: x, y (pixels), depth, sign of w
    int2 offset;                            // of this dispatch's first group (pixels from the light)
    float thickness, bilinear, contrast, fade_start, fade_end, tiled;      // tiled: 1 when pcss_tiles has run for the light
    float4 proj;                            // as in GB
    int4 rect;                              // the pixels that the light may reach
};
static float sss_depth(depth2d<float, access::read> t, int2 q)
{
    return any(q < 0) || q.x >= int(t.get_width()) || q.y >= int(t.get_height()) ? 1.0f : t.read(uint2(q));
}
// Each thread group is a piece of a line that runs to the light, one thread for each pixel of it: the pixels share their depth reads.
kernel void sss_main(depth2d<float, access::read> dt [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], texture2d<float, access::read> tiles [[texture(2)]],
                     constant SS &k [[buffer(0)]], uint3 group [[threadgroup_position_in_grid]], uint thread_index [[thread_index_in_threadgroup]],
                     uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]],
                     threadgroup float *line [[threadgroup(0)]], threadgroup uint *wanted [[threadgroup(1)]])
{
    int3 g = int3(group);
    int2 xy = g.yz * SSS_WAVE + k.offset;
    float2 centre = floor(k.light.xy) + 0.5f, part = k.light.xy - centre;
    bool behind = k.light.w > 0.0f;
    int2 sg = int2(xy > 0) - int2(xy < 0);
    bool horizontal = abs(xy.x + sg.y) < abs(xy.y - sg.x);
    xy += (horizontal ? int2(sg.y, 0) : int2(0, -sg.x)) * g.x;
    float2 from = float2(xy);
    bool x_major = abs(from.x) > abs(from.y);
    float major = x_major ? from.x : from.y, shift = x_major ? part.x : part.y;
    float start_at = abs(major), end_at = abs(major) - float(SSS_WAVE);
    shift = major > 0.0f ? -shift : shift;
    float2 a = from + centre, b = mix(k.light.xy, a, (end_at + shift) / (start_at + shift)), step = a - b;
    float at = float(thread_index ^ (behind ? 0u : uint(SSS_WAVE - 1)));
    float2 pixel = mix(a, b, at / float(SSS_WAVE)), here = floor(pixel);
    int2 w = int2(here);
    bool want = all(w >= k.rect.xy) && all(w < k.rect.zw) && (k.tiled == 0.0f || tile_lit(tiles.read(uint2(w) / 8u).x));
    wanted[simd] = simd_any(want);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint some = 0u;
    for (uint i = 0u; i < simds; i++) some |= wanted[i];
    if (some == 0u) return;
    float away = start_at - at + shift, dir = -k.light.w;
    float first = 0.0f, raw = 0.0f, thick = 1.0f, dist = 1.0f;
    for (int i = 0; i < SSS_READS; i++) {
        int2 q = int2(floor(pixel));
        float beside = fract(x_major ? pixel.y : pixel.x) - 0.5f;
        int side = beside > 0.0f ? 1 : -1;
        float d0 = sss_depth(dt, q), d1 = sss_depth(dt, q + (x_major ? int2(0, side) : int2(side, 0)));
        float t = abs(1.0f - d0);
        float d = mix(d0, d1, abs(d0 - d1) > t * k.bilinear ? 0.0f : abs(beside));     // no mean across an edge
        float s = away + float(SSS_WAVE * i) * dir;
        if (i == 0) { first = d; raw = d0; thick = t; dist = s; }
        line[i * SSS_WAVE + int(thread_index)] = i != 0 && s <= 0.0f ? 1.0e10f : (d - k.light.z) / s;
        pixel += step * dir;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (!want) return;
    if (raw >= 1.0f) { out.write(float4(1.0f), uint2(w)); return; }
    float vz = k.proj.w / (raw - k.proj.z);
    float fade = saturate((vz - k.fade_start) / (k.fade_end - k.fade_start));
    if (fade >= 1.0f) { out.write(float4(1.0f), uint2(w)); return; }
    float scale = min(dist + dir, 1.0f / k.thickness) * dist / thick, start = (first - k.light.z) / dist * scale - 1.0f;
    int next = int(thread_index) + 1;
    float4 soft = 1.0f;
    float hard = 1.0f;
    for (int i = 0; i < SSS_HARD; i++) hard = min(hard, abs(start - line[next + i] * scale));
    for (int i = SSS_HARD; i < SSS_SAMPLES - SSS_FADE; i++) soft[i & 3] = min(soft[i & 3], abs(start - line[next + i] * scale));
    for (int i = SSS_SAMPLES - SSS_FADE; i < SSS_SAMPLES; i++)
        soft[i & 3] = min(soft[i & 3], abs(start - line[next + i] * scale) + float(i + 1 - (SSS_SAMPLES - SSS_FADE)) / float(SSS_FADE + 1) * 0.75f);
    soft = saturate(soft * k.contrast + (1.0f - k.contrast));
    hard = saturate(hard * k.contrast + (1.0f - k.contrast));
    out.write(float4(mix(min(hard, dot(soft, float4(0.25f))), 1.0f, fade)), uint2(w));
}
