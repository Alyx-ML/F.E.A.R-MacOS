/* gp_astc.m -- compresses textures to ASTC 4x4, a quarter of the size of RGBA8 */
#ifndef GP_ASTC_H
#define GP_ASTC_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
static inline size_t gp_astc_row(uint32_t w) { return ((size_t)w + 3) / 4 * 16; }                          /* bytes in a row of blocks */
static inline size_t gp_astc_bytes(uint32_t w, uint32_t h) { return gp_astc_row(w) * (((size_t)h + 3) / 4); }
/* rgba: w * h pixels; to: gp_astc_bytes(w, h), aligned to 16. Any thread. False: this Mac's encoder failed. */
bool gp_astc_encode(const uint8_t *rgba, uint32_t w, uint32_t h, uint8_t *to);
#endif
