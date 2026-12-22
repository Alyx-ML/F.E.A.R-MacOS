/* ASTC 4x4: blocks of 4x4 pixels in 16 bytes. The encoder of macOS makes the opaque blocks. It gives up the color of pixels that are
   transparent, but the game needs it: the transparency of its faces and weapons is a mask for something else, and the edges of fences
   and leaves blend with the color next to them. So the blocks with transparency are made here, with all four channels of equal weight.
   They use two of the many kinds of blocks (Khronos Data Format Specification, chapter 23), each with one line between two colors:
   - one transparency in the whole block: 8 steps along the line, 192 levels for the ends
   - otherwise: 4 steps, 48 levels, and the transparency has steps of its own */
#import <Foundation/Foundation.h>
#include <AppleTextureEncoder.h>
#include <float.h>
#include <math.h>
#include <string.h>
#include "gp_astc.h"

typedef struct { uint8_t code[256], value[192]; } levels;       /* nearest code of a value; value of a code */
static levels fine, coarse;                                     /* 6 and 4 bits, each and a digit of base 3 */
static uint8_t trits[243];                                      /* five digits of base 3 in 8 bits */
static const uint8_t steps8[8] = { 0, 9, 18, 27, 37, 46, 55, 64 }, steps4[4] = { 0, 21, 43, 64 };
static at_encoder_t encoder;

static void make_levels(levels *l, int bits)
{
    const int n = 3 << bits;
    for (int c = 0; c < n; c++) {
        const int m = c & ((1 << bits) - 1), a = m & 1 ? 0x1ff : 0, b = bits == 6 ? (m >> 1) << 4 | m >> 5 : (m >> 1) << 6 | m >> 1;
        const int t = ((c >> bits) * (bits == 6 ? 5 : 22) + b) ^ a;
        l->value[c] = (uint8_t)((a & 0x80) | t >> 2);
    }
    for (int v = 0; v < 256; v++) {
        int best = 0;
        for (int c = 1; c < n; c++) if (abs(l->value[c] - v) < abs(l->value[best] - v)) best = c;
        l->code[v] = (uint8_t)best;
    }
}
static void make_tables(void)
{
    make_levels(&fine, 6);
    make_levels(&coarse, 4);
    for (int t = 255; t >= 0; t--) {                            /* the smallest wins: groups that are cut short need zeros at the end */
        int c, d[5];
        if ((t >> 2 & 7) == 7) { c = (t >> 5) << 2 | (t & 3); d[4] = d[3] = 2; }
        else { c = t & 31; if ((t >> 5 & 3) == 3) { d[4] = 2; d[3] = t >> 7; } else { d[4] = t >> 7; d[3] = t >> 5 & 3; } }
        if ((c & 3) == 3) { d[2] = 2; d[1] = c >> 4; d[0] = (c >> 3 & 1) << 1 | ((c >> 2 & 1) & ~(c >> 3 & 1)); }
        else if ((c >> 2 & 3) == 3) { d[2] = 2; d[1] = 2; d[0] = c & 3; }
        else { d[2] = c >> 4; d[1] = c >> 2 & 3; d[0] = (c >> 1 & 1) << 1 | ((c & 1) & ~(c >> 1 & 1)); }
        trits[d[0] + 3 * d[1] + 9 * d[2] + 27 * d[3] + 81 * d[4]] = (uint8_t)t;
    }
    encoder = at_encoder_create(at_texel_format_rgba8_unorm, at_alpha_opaque, at_block_format_astc_4x4_ldr, at_alpha_opaque, NULL);
}
static void put(uint8_t *b, int *at, uint32_t v, int n) { for (int i = 0; i < n; i++, ++*at) b[*at >> 3] |= (uint8_t)((v >> i & 1) << (*at & 7)); }

/* The line that fits the channels from..to of the pixels best, and each pixel's step on it. Returns the squared error. */
typedef struct { uint8_t end[2][4], step[16]; } line;
static float fit(const float px[16][4], int from, int to, const levels *l, const uint8_t *steps, int nsteps, line *best)
{
    float mean[4] = {0}, axis[4] = {0}, e[2][4], error = FLT_MAX;
    for (int i = 0; i < 16; i++) for (int k = from; k < to; k++) mean[k] += px[i][k] / 16;
    int far = 0;
    for (float most = -1, i = 0; i < 16; i++) {
        float d = 0;
        for (int k = from; k < to; k++) d += (px[(int)i][k] - mean[k]) * (px[(int)i][k] - mean[k]);
        if (d > most) { most = d; far = (int)i; }
    }
    for (int k = from; k < to; k++) axis[k] = px[far][k] - mean[k];
    for (int round = 0; round < 6; round++) {                   /* towards the direction in which the pixels differ most */
        float next[4] = {0}, len = 0;
        for (int i = 0; i < 16; i++) {
            float d = 0;
            for (int k = from; k < to; k++) d += (px[i][k] - mean[k]) * axis[k];
            for (int k = from; k < to; k++) next[k] += d * (px[i][k] - mean[k]);
        }
        for (int k = from; k < to; k++) len += next[k] * next[k];
        if (len <= 0) break;
        for (int k = from; k < to; k++) axis[k] = next[k] / sqrtf(len);
    }
    float len = 0, low = FLT_MAX, high = -FLT_MAX;
    for (int k = from; k < to; k++) len += axis[k] * axis[k];
    for (int k = from; k < to; k++) axis[k] /= len > 0 ? sqrtf(len) : 1;
    for (int i = 0; i < 16; i++) {
        float d = 0;
        for (int k = from; k < to; k++) d += (px[i][k] - mean[k]) * axis[k];
        low = fminf(low, d); high = fmaxf(high, d);
    }
    for (int k = from; k < to; k++) { e[0][k] = mean[k] + low * axis[k]; e[1][k] = mean[k] + high * axis[k]; }
    for (int round = 0; round < 4; round++) {
        line t = {0};
        float dir[4], dd = 0, sum = 0;
        for (int s = 0; s < 2; s++) for (int k = from; k < to; k++) t.end[s][k] = l->code[(int)(fminf(fmaxf(e[s][k], 0), 255) + 0.5f)];
        for (int k = from; k < to; k++) { dir[k] = (float)l->value[t.end[1][k]] - l->value[t.end[0][k]]; dd += dir[k] * dir[k]; }
        for (int i = 0; i < 16; i++) {
            float d = 0, most = FLT_MAX;
            for (int k = from; k < to; k++) d += (px[i][k] - l->value[t.end[0][k]]) * dir[k];
            const int near = dd > 0 ? (int)(fminf(fmaxf(d / dd, 0), 1) * (float)(nsteps - 1) + 0.5f) : 0;
            for (int s = near > 0 ? near - 1 : 0; s <= near + 1 && s < nsteps; s++) {
                float x = 0;
                for (int k = from; k < to; k++) { const float v = l->value[t.end[0][k]] + dir[k] * steps[s] / 64 - px[i][k]; x += v * v; }
                if (x < most) { most = x; t.step[i] = (uint8_t)s; }
            }
            sum += most;
        }
        if (sum < error) { error = sum; *best = t; } else break;
        /* the best ends for these steps */
        float aa = 0, ab = 0, bb = 0, ap[4] = {0}, bp[4] = {0};
        for (int i = 0; i < 16; i++) {
            const float b = steps[t.step[i]] / 64.0f, a = 1 - b;
            aa += a * a; ab += a * b; bb += b * b;
            for (int k = from; k < to; k++) { ap[k] += a * px[i][k]; bp[k] += b * px[i][k]; }
        }
        const float det = aa * bb - ab * ab;
        if (det < 1e-4f) break;
        for (int k = from; k < to; k++) { e[0][k] = (ap[k] * bb - bp[k] * ab) / det; e[1][k] = (bp[k] * aa - ap[k] * ab) / det; }
    }
    return error;
}
static void block(const uint8_t p[16][4], uint8_t *to)
{
    float px[16][4];
    bool same = true, one = true;                               /* one color; one transparency */
    for (int i = 0; i < 16; i++) {
        for (int k = 0; k < 4; k++) px[i][k] = p[i][k];
        same &= !memcmp(p[i], p[0], 4);
        one &= p[i][3] == p[0][3];
    }
    memset(to, 0, 16);
    if (same) {
        memcpy(to, "\xfc\xfd\xff\xff\xff\xff\xff\xff", 8);
        for (int k = 0; k < 4; k++) to[8 + 2 * k] = to[9 + 2 * k] = p[0][k];
        return;
    }
    const levels *l = one ? &fine : &coarse;
    const int bits = one ? 6 : 4, wbits = one ? 3 : 2;
    line c, a = {0};
    fit(px, 0, 3, l, one ? steps8 : steps4, one ? 8 : 4, &c);
    if (one) c.end[0][3] = c.end[1][3] = l->code[p[0][3]];
    else {
        fit(px, 3, 4, l, steps4, 4, &a);
        c.end[0][3] = a.end[0][3]; c.end[1][3] = a.end[1][3];
    }
    int sum[2] = {0};
    for (int s = 0; s < 2; s++) for (int k = 0; k < 3; k++) sum[s] += l->value[c.end[s][k]];
    const int first = sum[1] < sum[0], last = (1 << wbits) - 1;                 /* the brighter end comes second; the other order means something else */
    int at = 0;
    put(to, &at, one ? 0x053 : 0x442, 11);                      /* 4x4 steps; how many; whether transparency has its own */
    put(to, &at, 0, 2);                                         /* one line */
    put(to, &at, 12, 4);                                        /* between two colors with transparency */
    uint8_t v[10] = {0};
    for (int k = 0; k < 4; k++) { v[2 * k] = c.end[first][k]; v[2 * k + 1] = c.end[!first][k]; }
    for (int g = 0; g < 10; g += 5) {
        int digits = 0;
        for (int i = 4; i >= 0; i--) digits = 3 * digits + (v[g + i] >> bits);
        const uint32_t t = trits[digits];
        static const uint8_t from[5] = { 0, 2, 4, 5, 7 }, count[5] = { 2, 2, 1, 2, 1 };
        for (int i = 0; i < 5 && g + i < 8; i++) { put(to, &at, v[g + i] & ((1u << bits) - 1), bits); put(to, &at, t >> from[i], count[i]); }
    }
    if (!one) { at = 128 - 64 - 2; put(to, &at, 3, 2); }        /* the channel with its own steps */
    at = 127;                                                   /* the steps: from the end, backwards */
    for (int i = 0; i < 16; i++) for (int plane = 0; plane < (one ? 1 : 2); plane++) {
        const int s = plane ? a.step[i] : c.step[i], w = first ? last - s : s;
        for (int b = 0; b < wbits; b++, at--) to[at >> 3] |= (uint8_t)((w >> b & 1) << (at & 7));
    }
}
bool gp_astc_encode(const uint8_t *rgba, uint32_t w, uint32_t h, uint8_t *to)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ make_tables(); });
    if (!encoder) return false;
    at_texel_region_t from = { (void *)rgba, { w, h, 1 }, 4 * (size_t)w, 4 * (size_t)w * h };
    at_block_buffer_t blocks = { to, gp_astc_row(w), gp_astc_bytes(w, h) };
    if (at_encoder_compress_texels(encoder, &from, &blocks, 1 / 8192.0f, at_flags_disable_multithreading | at_flags_skip_error_calculation | at_flags_weight_channels_equally) < 0) return false;
    for (uint32_t y = 0; y < h; y += 4) for (uint32_t x = 0; x < w; x += 4) {
        uint8_t p[16][4];
        uint32_t opaque = 255;
        for (uint32_t i = 0; i < 16; i++) {
            memcpy(p[i], rgba + 4 * ((size_t)MIN(y + i / 4, h - 1) * w + MIN(x + i % 4, w - 1)), 4);
            opaque &= p[i][3];
        }
        if (opaque != 255) block(p, to + y / 4 * gp_astc_row(w) + x / 4 * 16);
    }
    return true;
}
