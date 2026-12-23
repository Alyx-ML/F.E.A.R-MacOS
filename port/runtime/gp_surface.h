/* What the surfaces of the game are made of, and finer normal maps for them (gp_surface.m). */
#ifndef GP_SURFACE_H
#define GP_SURFACE_H
#import <Metal/Metal.h>
/* Asks about the material with this color texture and normal map (nil: the engine's blank one). *type: the game's number for what it is
   made of, 0: unknown. detail: *normal receives a normal map with more detail; nil: there is none, or not yet. Renderer thread, for
   each draw. */
void gp_surface_of(id<MTLTexture> color, id<MTLTexture> bumps, bool detail, int *type, id<MTLTexture> *normal);

/* shared with gp_upscale.m */
dispatch_queue_t gp_surface_worker(void);                              /* serial, low priority; from the renderer thread */
enum { SURFACE_OTHER, SURFACE_THING, SURFACE_CLOTHED, SURFACE_PERSON };        /* clothed: uniforms and gear, with some skin; person: faces and hands */
int gp_surface_colors(id<MTLTexture> t);                               /* worker: whose color texture it is; other: an effect, or none */
id<MTLBuffer> gp_surface_pixels(id<MTLTexture> t, uint32_t level);     /* RGBA8; waits for the GPU */
uint64_t gp_surface_hash(const void *data, size_t n, uint32_t w, uint32_t h);
NSString *gp_surface_folder(NSString *name);                           /* in the caches folder; made if missing */
#endif
