/* Sharper color textures (gp_upscale.m). */
#ifndef GP_UPSCALE_H
#define GP_UPSCALE_H
#include "gp_d3d9_device.h"
/* The texture to draw with in place of the game's texture r (resource number index): twice as large, or r's own while there is none.
   Renderer thread, for each draw. */
id<MTLTexture> gp_upscaled(gp_res *r, uint32_t index);
/* What fills the screen is made sharper first. In some frames the passes of the back buffer count pixels into this buffer (nil: not in
   this one); then gp_upscale_drawn() before each draw, with the resource number of its color texture, 0: not of interest. */
id<MTLBuffer> gp_upscale_counter(void);
void gp_upscale_drawn(uint32_t index);
void gp_upscale_frame(void);                               /* before each frame */
uint8_t *gp_upscale_finer(uint64_t hash, uint32_t w, uint32_t h);      /* any thread: the redrawn picture of twice the size, if there is one; the caller frees it */
void gp_upscale_forget(gp_res *r);                         /* the game releases or changes the texture */
int gp_upscale_all(bool only_count);                       /* no game: makes a sharper version of every texture in gp_game_dir. Writes how far it is as the converter does; 0: all done */
#endif
