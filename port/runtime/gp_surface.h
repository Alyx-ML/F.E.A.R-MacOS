/* What the surfaces of the game are made of, and finer normal maps for them (gp_surface.m). */
#ifndef GP_SURFACE_H
#define GP_SURFACE_H
#import <Metal/Metal.h>
/* Asks about the material with this color texture and normal map (nil: the engine's blank one). *type: the game's number for what it is
   made of, 0: unknown. detail: *normal receives a normal map with more detail; nil: there is none, or not yet. Renderer thread, for
   each draw. */
void gp_surface_of(id<MTLTexture> color, id<MTLTexture> bumps, bool detail, int *type, id<MTLTexture> *normal);
#endif
