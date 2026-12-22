/* Sharper color textures (gp_upscale.m). */
#ifndef GP_UPSCALE_H
#define GP_UPSCALE_H
#include "gp_d3d9_device.h"
/* The texture to draw with in place of the game's texture r (resource number index): twice as large, or r's own while there is none.
   Renderer thread, for each draw. */
id<MTLTexture> gp_upscaled(gp_res *r, uint32_t index);
void gp_upscale_forget(gp_res *r);                         /* the game releases or changes the texture */
#endif
