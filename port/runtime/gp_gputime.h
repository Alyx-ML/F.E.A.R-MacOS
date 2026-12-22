/* Developer aid: the GPU time of every pass (gp_gputime.m). "gpu" in the headless input script measures the next 60 frames. */
#ifndef GP_GPUTIME_H
#define GP_GPUTIME_H
#import <Metal/Metal.h>
#include <stdbool.h>
void gp_gputime_request(void);
void gp_gputime_begin(void);              /* a frame's command buffer was opened */
void gp_gputime_mark(const char *what);   /* between two encoders: what was encoded since the last mark. Keeps the pointer */
void gp_gputime_mark_in(id<MTL4ComputeCommandEncoder> ce, const char *what);      /* the same between two dispatches */
void gp_gputime_end(void);                /* before the command buffer ends */
#endif
