/* Developer aids for the renderer: screenshots of the back buffer and a compact trace of one frame. */
#import <Metal/Metal.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "gp_debug.h"
#include "gp_enhance.h"
#include "gp_d3d9_state.h"
#include <stdio.h>
#include <time.h>
#include <string.h>
#include <stdlib.h>

/* ------------------------------------------------------------ screenshots */
static char shot_path[1024];
void gp_d3d9_request_shot(const char *path) { snprintf(shot_path, sizeof shot_path, "%s", path); }
bool gp_debug_shot_wanted(void) { return shot_path[0] != 0; }

/* writes a BGRA8 texture to the requested PNG; runs the GPU work recorded so far */
void gp_debug_write_shot(id<MTLTexture> tex)
{
    NSUInteger w = tex.width, h = tex.height;
    if (tex.pixelFormat == MTLPixelFormatRGBA16Float) {                  /* 0..1 of a floating point back buffer; brighter HDR parts clip */
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
        gp_residency_add(t);
        gp_enh_copy(tex, t);
        gp_debug_write_shot(t);
        gp_residency_remove(t);
        return;
    }
    if (tex.pixelFormat != MTLPixelFormatBGRA8Unorm) gp_fatal("screenshot of a texture of format %lu", (unsigned long)tex.pixelFormat);
    id<MTLBuffer> buf = [gp_mtl newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
    gp_residency_add(buf);
    id<MTL4ComputeCommandEncoder> ce = gp_d3d9_blit_encoder();
    [ce copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
               toBuffer:buf destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
    [ce endEncoding];
    gp_d3d9_flush_and_wait();
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(buf.contents, w, h, 8, w * 4, cs, (uint32_t)kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaNoneSkipFirst);
    CGImageRef img = CGBitmapContextCreateImage(cg);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(shot_path)], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (dst) { CGImageDestinationAddImage(dst, img, NULL); CGImageDestinationFinalize(dst); CFRelease(dst); gp_log("screenshot %s", shot_path); }
    else gp_log("screenshot: cannot write %s", shot_path);
    CGImageRelease(img); CGContextRelease(cg); CGColorSpaceRelease(cs);
    gp_residency_remove(buf);
    shot_path[0] = 0;
}

/* ------------------------------------------------------------ compact frame trace: equal consecutive draws share a line */
static int trace_state;                       /* 1 requested, 2 the frame being traced */
static char last_line[400];
static int repeats;
static void flush_line(void) { if (last_line[0]) gp_log("T %4d x %s", repeats, last_line); last_line[0] = 0; repeats = 0; }
void gp_d3d9_request_trace(void) { trace_state = 1; }
void gp_debug_trace_frame_end(void)
{
    static int fps = -1, frames;                /* GP_FPS=1: frame rate and the slowest frame, once per second */
    static uint64_t since, last, worst;
    if (fps < 0) fps = getenv("GP_FPS") != NULL;
    if (fps) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (last && now - last > worst) worst = now - last;
        last = now; frames++;
        if (!since) since = now;
        else if (now - since >= 1000000000ull) {
            gp_log("%.0f frames/s, slowest %.1f ms", frames * 1e9 / (double)(now - since), (double)worst / 1e6);
            since = now; frames = 0; worst = 0;
        }
    }
    if (trace_state == 2) { flush_line(); gp_log("T end of frame"); trace_state = 0; }
    else if (trace_state == 1) trace_state = 2;
}
bool gp_debug_tracing(void) { return trace_state == 2; }
void gp_debug_trace(const char *what)
{
    if (trace_state != 2) return;
    if (getenv("GP_TRACE_LIGHTS")) {
        extern const char *gp_fx_last_technique;
        extern bool gp_fx_applied_param(const char *, uint32_t, uint32_t, float *);
        if (strstr(gp_fx_last_technique, "ShadowVolume") || !strcmp(gp_fx_last_technique, "Directional")) {
            static const struct { const char *n; uint32_t r, c; } q[] = { { "vObjectSpaceLightPos", 1, 3 }, { "fInvLightRadius", 1, 1 }, { "vDirectional_Dir", 1, 3 }, { "fDirectional_FarPlane", 1, 1 },
                { "mObjectToClip", 4, 4 }, { "mObjectToWorld", 4, 4 }, { "mDirectional_ObjectToTex", 4, 4 } };
            for (int i = 0; i < 7; i++) {
                float v[16];
                char l[400]; int n = 0;
                if (!gp_fx_applied_param(q[i].n, q[i].r, q[i].c, v)) { gp_log("P %s %s none", gp_fx_last_technique, q[i].n); continue; }
                for (uint32_t k = 0; k < q[i].r * q[i].c; k++) n += snprintf(l + n, sizeof l - (size_t)n, " %.4g", v[k]);
                gp_log("P %s %s%s", gp_fx_last_technique, q[i].n, l);
            }
        }
    }
    char line[400];
    gp_res *rt = gp_res_at(D.rt[0]), *ds = gp_res_at(D.ds);
    extern const char *gp_fx_last_technique;
    int n = snprintf(line, sizeof line, "%s tech %-22s rt %u(%ux%u f%u) ds %u vp %u,%u %ux%u sc %u z%u%u/%u bl%u(%u,%u,%u) st%u(f%u r%u) cw%x at%u tex", what, gp_fx_last_technique,
                     D.rt[0], rt ? rt->width : 0, rt ? rt->height : 0, rt ? rt->format : 0, ds ? D.ds : 0, D.viewport.x, D.viewport.y, D.viewport.w, D.viewport.h, D.rs[174], D.rs[7], D.rs[14], D.rs[23],
                     D.rs[27], D.rs[19], D.rs[20], D.rs[171], D.rs[52], D.rs[56], D.rs[57], D.rs[168], D.rs[15]);
    for (int s = 0; s < 8 && n < 380; s++) { gp_res *t = gp_res_at(D.textures[s]); if (t && !(t->usage & 1) && getenv("GP_TRACE_TEXTURES")) n += snprintf(line + n, sizeof line - (size_t)n, " %d:%u(%ux%u f%x)", s, D.textures[s], t->width, t->height, t->format); if (t && (t->usage & 1)) n += snprintf(line + n, sizeof line - (size_t)n, " %d:RT%u", s, D.textures[s]); }
    if (!strcmp(line, last_line)) { repeats++; return; }
    flush_line();
    memcpy(last_line, line, sizeof line);
    repeats = 1;
}
