/* Presentation of the Direct3D back buffer to the window: plain copy, MetalFX upscale, expanded-SDR "HDR". */
#ifndef GP_PRESENT_H
#define GP_PRESENT_H
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

/* configure the layer for the chosen mode; game_w/h is the back buffer size */
void gp_present_setup(CAMetalLayer *layer, uint32_t game_w, uint32_t game_h);
void gp_present_window_changed(void);            /* full screen or window: MetalFX scales to the new size */
/* encode back buffer -> drawable into the frame's command buffer */
void gp_present_encode(id<MTL4CommandBuffer> cmd, id<MTLTexture> back_buffer, id<CAMetalDrawable> drawable);
extern uint32_t gp_present_width, gp_present_height;

/* MetalFX: the finished 3D scene, drawn smaller, into the back buffer's own resolution. Both sRGB encoded; hdr: may exceed 1 */
void gp_present_scale_scene(id<MTL4CommandBuffer> cmd, id<MTLTexture> src, id<MTLTexture> dst, bool hdr);
/* The same with the frames before (temporal scaler); src and dst may be the same texture. motion: to the place in the last frame, 0..1;
   depth: 0 is far away; mask: 1 where the last frames do not count; jitter: how far the scene was drawn to the right and down, in pixels */
bool gp_present_can_combine(void);
void gp_present_combine_scene(id<MTL4CommandBuffer> cmd, id<MTLTexture> src, id<MTLTexture> dst, id<MTLTexture> motion, id<MTLTexture> depth, id<MTLTexture> mask,
                              const float jitter[2], bool first);
#endif
