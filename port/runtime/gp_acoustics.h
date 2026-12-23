/* Steam Audio (Valve, Apache-2.0) behind the sound mixer: each sound at its place around the head, muffled by what is in between, and the
   echo of the room that the player is in, traced against the level's own walls. */
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { GP_AC_FRAMES = 256 };                                  /* at 48 kHz; the library works in blocks of one size */

void gp_ac_start(void);                                       /* loads the library on another thread */
bool gp_ac_ready(void);                                       /* false: the mixer does without */
void gp_ac_headphones(bool on);                               /* a head's own hearing makes sense only there; else left and right */

/* On the sound thread, once per block and voice. serial: another one for each start of the sound. direction: to the right, up, ahead, of any
   length; meters. blend: 1 all from there, 0 all around. band: what is left of low, middle and high tones; echo: how much goes to the room. False: too many voices. */
bool gp_ac_voice(int slot, uint32_t serial, const float mono[GP_AC_FRAMES], const float direction[3], float meters, float blend, const float band[3], float echo);
/* ends the block and adds everything to stereo (left, right, ...). front, top: of the listener, in the game's axes */
void gp_ac_finish(float *stereo, const float front[3], const float top[3], float room);

/* From the renderer. A part of the level that is drawn: positions are the first 12 bytes of each vertex, in centimeters. Each part once. */
void gp_ac_level(uint64_t level, const void *vertices, uint32_t stride, uint32_t nvertices, const uint16_t *indices, uint32_t count, int32_t base);
void gp_ac_camera(const double position[3]);
