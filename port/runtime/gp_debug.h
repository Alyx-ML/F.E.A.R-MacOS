/* Developer aids for the renderer (gp_debug.m); driven by the headless input script in gp_window.m. */
#ifndef GP_DEBUG_H
#define GP_DEBUG_H
#import <Metal/Metal.h>
#include <stdbool.h>
void gp_d3d9_request_shot(const char *path);
bool gp_debug_shot_wanted(void);
void gp_debug_write_shot(id<MTLTexture> tex);
void gp_d3d9_request_trace(void);
void gp_debug_trace_frame_end(void);
bool gp_debug_tracing(void);
void gp_debug_trace(const char *what);
#endif
