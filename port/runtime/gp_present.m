/* Presentation of the Direct3D back buffer to the window.
   Plain:   draw the back buffer into a same-sized drawable.
   MetalFX: spatial upscale of the back buffer to the window's pixel size (Apple's MetalFX, Metal 4).
   HDR:     the back buffer is floating point (gp_enhance.m): sRGB encoded, 1.0 = SDR white, brighter parts above 1. It
            is decoded into an extended-range linear drawable, which macOS shows with the display's EDR headroom.
   MetalFX also scales up the 3D scene when it is drawn smaller than the game's resolution (gp_present_scale_scene).
   Less banding: the back buffer has 16 bits per channel; the step to the display's 8 bits is dithered.
   The settings come from the game's options menu (gp_enhance.h). */
#import <AppKit/AppKit.h>
#import <MetalFX/MetalFX.h>
#include "gp_present.h"
#include "gp_d3d9_state.h"
#include "gp_window.h"
#include "gp_enhance.h"

static bool want_hdr, want_metalfx;
static id<MTL4Compiler> compiler;
typedef struct {
    id<MTL4FXSpatialScaler> scaler;
    id<MTLTexture> converted, scaled;                          /* its input, when the source has another format; its output */
    NSUInteger in_w, in_h, out_w, out_h;
    MTLPixelFormat format;
} upscaler;
static upscaler for_window, for_scene;
static id<MTL4ArgumentTable> table;
static id<MTLSamplerState> sampler;

void gp_present_setup(CAMetalLayer *layer, uint32_t game_w, uint32_t game_h)
{
    want_hdr = gp_enh.hdr;
    want_metalfx = gp_enh.metalfx > 0;
    uint32_t out_w = game_w, out_h = game_h;
    if (want_metalfx) {
        gp_window_pixel_size(gp_game_hwnd(), &out_w, &out_h);            /* the window's size in real pixels */
        if (out_w < game_w || out_h < game_h) { out_w = game_w; out_h = game_h; }
    }
    layer.pixelFormat = want_hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
    layer.drawableSize = CGSizeMake(out_w, out_h);
    layer.wantsExtendedDynamicRangeContent = want_hdr;
    if (@available(macOS 26.0, *)) layer.preferredDynamicRange = want_hdr ? CADynamicRangeHigh : CADynamicRangeStandard;
    if (want_hdr) {
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        layer.colorspace = cs;
        CGColorSpaceRelease(cs);
        float headroom = gp_enh_headroom();
        gp_log("HDR on; display headroom %.2fx%s", headroom, headroom <= 1.05f ? " (this display has no HDR headroom now: no brighter highlights)" : "");
    } else layer.colorspace = NULL;                                       /* as before HDR was turned on */
    if (want_metalfx) gp_log("MetalFX spatial upscaling %ux%u -> %ux%u", game_w, game_h, out_w, out_h);
}

void gp_present_window_changed(void) { if (D.layer && want_metalfx) gp_present_setup(D.layer, D.width, D.height); }

static const char *present_msl =
    "#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { float4 pos [[position]]; float2 uv; };\n"
    "struct U { float mode, scale, dither; uint frame; };\n"                  /* mode 1: from sRGB to linear light, 2: back */
    "vertex V present_vs(uint vid [[vertex_id]]) {\n"
    "    float2 p = float2((vid << 1) & 2, vid & 2);\n"                       /* fullscreen triangle */
    "    V o; o.pos = float4(p * 2.0f - 1.0f, 0.0f, 1.0f); o.uv = float2(p.x, 1.0f - p.y); return o; }\n"
    "float3 srgb_to_linear(float3 c) { return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f); }\n"
    "fragment float4 present_fs(V in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {\n"
    "    float3 c = tex.sample(s, in.uv).rgb;\n"
    "    if (u.dither > 0.0f) {\n"                                          /* triangular noise of one step of the output */
    "        uint2 q = uint2(in.pos.xy);\n"
    "        uint h = (q.x * 0x8da6b343u) ^ (q.y * 0xd8163841u) ^ (u.frame * 0xcb1ab31fu); h ^= h >> 15; h *= 0x2c1b3c6du; h ^= h >> 12; h *= 0x297a2d39u; h ^= h >> 15;\n"
    "        uint g = h * 0x9e3779b1u; g ^= g >> 15;\n"
    "        c += (float3(h & 1023u, (h >> 10) & 1023u, (h >> 20) & 1023u) - float3(g & 1023u, (g >> 10) & 1023u, (g >> 20) & 1023u)) / 1024.0f * u.dither;\n"
    "    }\n"
    "    float3 a = abs(c);\n"
    "    if (u.mode > 1.5f) c = sign(c) * select(1.055f * pow(a, 1.0f / 2.4f) - 0.055f, a * 12.92f, a <= 0.0031308f);\n"
    "    else if (u.mode > 0.5f) c = sign(c) * srgb_to_linear(a);\n"
    "    return float4(c * u.scale, 1.0f); }\n";

static id<MTLRenderPipelineState> pipeline(MTLPixelFormat format)
{
    static struct { MTLPixelFormat format; id<MTLRenderPipelineState> p; } cache[6];
    int n = 0;
    for (; n < 6 && cache[n].p; n++) if (cache[n].format == format) return cache[n].p;
    if (n == 6) gp_fatal("too many presentation formats");
    NSError *e = nil;
    id<MTLLibrary> lib = [gp_mtl newLibraryWithSource:@(present_msl) options:nil error:&e];
    if (!lib) gp_fatal("present shader compile failed: %s", e.localizedDescription.UTF8String);
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"present_vs"];
    d.fragmentFunction = [lib newFunctionWithName:@"present_fs"];
    d.colorAttachments[0].pixelFormat = format;
    cache[n].p = [gp_mtl newRenderPipelineStateWithDescriptor:d error:&e];
    if (!cache[n].p) gp_fatal("present pipeline creation failed: %s", e.localizedDescription.UTF8String);
    cache[n].format = format;
    if (!table) {
        MTL4ArgumentTableDescriptor *td = [MTL4ArgumentTableDescriptor new];
        td.maxBufferBindCount = 1; td.maxTextureBindCount = 1; td.maxSamplerStateBindCount = 1;
        table = [gp_mtl newArgumentTableWithDescriptor:td error:&e];
        if (!table) gp_fatal("present argument table failed: %s", e.localizedDescription.UTF8String);
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
        sd.supportArgumentBuffers = YES;
        sampler = [gp_mtl newSamplerStateWithDescriptor:sd];
    }
    return cache[n].p;
}

/* draws src into the centre of dst, w x h pixels large. DECODE: from sRGB to linear light, ENCODE: back. scale: factor of the
   result; dither: amplitude in the source's units, 0: none */
enum { COPY, DECODE, ENCODE };
static void draw_image(id<MTL4CommandBuffer> cmd, id<MTLTexture> src, id<MTLTexture> dst, double w, double h, int mode, float scale, float dither)
{
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;      /* black bars */
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTL4RenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) gp_fatal("Metal: cannot open the present pass");
    GP_SYNC_BARRIER(enc);
    [enc setViewport:(MTLViewport){ floor((dst.width - w) / 2), floor((dst.height - h) / 2), w, h, 0, 1 }];
    [enc setRenderPipelineState:pipeline(dst.pixelFormat)];
    static uint32_t frame;
    struct { float mode, scale, dither; uint32_t frame; } u = { (float)mode, scale, dither, frame++ };
    [table setAddress:gp_transient(&u, sizeof u, 256, NULL) atIndex:0];
    [table setTexture:src.gpuResourceID atIndex:0];
    [table setSamplerState:sampler.gpuResourceID atIndex:0];
    [enc setArgumentTable:table atStages:MTLRenderStageFragment];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
}

/* the MetalFX scaler and its textures for these sizes; made again when they change. linear: linear light, may exceed 1 */
static void prepare_upscaler(upscaler *u, id<MTLTexture> src, NSUInteger out_w, NSUInteger out_h, bool linear)
{
    const MTLPixelFormat format = linear || src.pixelFormat != MTLPixelFormatBGRA8Unorm ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
    const NSUInteger in_w = src.width, in_h = src.height;
    static bool was_linear[2];
    bool *mode = &was_linear[u == &for_scene];
    if (u->scaler && u->format == format && *mode == linear && u->in_w == in_w && u->in_h == in_h && u->out_w == out_w && u->out_h == out_h) return;
    if (u->scaled) { gp_d3d9_release_texture_later(u->scaled); u->scaled = nil; }
    if (u->converted) { gp_d3d9_release_texture_later(u->converted); u->converted = nil; }
    NSError *e = nil;
    if (!compiler) {
        compiler = [gp_mtl newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&e];
        if (!compiler) gp_fatal("Metal compiler for MetalFX failed: %s", e.localizedDescription.UTF8String);
    }
    MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
    d.colorTextureFormat = d.outputTextureFormat = format;
    d.inputWidth = in_w; d.inputHeight = in_h; d.outputWidth = out_w; d.outputHeight = out_h;
    d.colorProcessingMode = linear ? MTLFXSpatialScalerColorProcessingModeHDR : MTLFXSpatialScalerColorProcessingModePerceptual;
    u->scaler = [d newSpatialScalerWithDevice:gp_mtl compiler:compiler];
    if (!u->scaler) gp_fatal("MetalFX spatial scaler %lux%lu -> %lux%lu is not supported", (unsigned long)in_w, (unsigned long)in_h, (unsigned long)out_w, (unsigned long)out_h);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:out_w height:out_h mipmapped:NO];
    td.usage = u->scaler.outputTextureUsage | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    u->scaled = [gp_mtl newTextureWithDescriptor:td];
    if (!u->scaled) gp_fatal("cannot create the MetalFX output texture");
    gp_residency_add(u->scaled);
    if (linear || src.pixelFormat != format) {
        td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:in_w height:in_h mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        u->converted = [gp_mtl newTextureWithDescriptor:td];
        if (!u->converted) gp_fatal("cannot create the MetalFX input texture");
        gp_residency_add(u->converted);
    }
    *mode = linear;
    u->in_w = in_w; u->in_h = in_h; u->out_w = out_w; u->out_h = out_h; u->format = format;
}
/* returns the larger image: gamma encoded like src, or linear light */
static id<MTLTexture> upscale(id<MTL4CommandBuffer> cmd, upscaler *u, id<MTLTexture> src, NSUInteger out_w, NSUInteger out_h, bool linear)
{
    prepare_upscaler(u, src, out_w, out_h, linear);
    if (u->converted) { draw_image(cmd, src, u->converted, src.width, src.height, linear ? DECODE : COPY, 1, 0); src = u->converted; }
    id<MTL4ComputeCommandEncoder> before = [cmd computeCommandEncoder];    /* the scaler must see the finished image */
    GP_SYNC_BARRIER(before);
    [before endEncoding];
    u->scaler.colorTexture = src;
    u->scaler.outputTexture = u->scaled;
    u->scaler.inputContentWidth = src.width; u->scaler.inputContentHeight = src.height;
    [u->scaler encodeToCommandBuffer:cmd];
    return u->scaled;
}
void gp_present_scale_scene(id<MTL4CommandBuffer> cmd, id<MTLTexture> src, id<MTLTexture> dst, bool hdr)
{
    draw_image(cmd, upscale(cmd, &for_scene, src, dst.width, dst.height, hdr), dst, dst.width, dst.height, hdr ? ENCODE : COPY, 1, 0);
}

bool gp_present_can_combine(void)
{
    static int can = -1;
    if (can < 0 && gp_mtl) can = [MTLFXTemporalScalerDescriptor supportsMetal4FX:gp_mtl];       /* the options are read before there is a device */
    return can > 0;
}
void gp_present_combine_scene(id<MTL4CommandBuffer> cmd, id<MTLTexture> src, id<MTLTexture> dst, id<MTLTexture> motion, id<MTLTexture> depth, id<MTLTexture> mask,
                              const float jitter[2], bool first)
{
    static id<MTL4FXTemporalScaler> scaler;
    static id<MTLTexture> color, combined;                     /* in linear light */
    if (!scaler || scaler.inputWidth != src.width || scaler.inputHeight != src.height || scaler.outputWidth != dst.width || scaler.outputHeight != dst.height) {
        NSError *e = nil;
        if (!compiler) compiler = [gp_mtl newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&e];
        if (!compiler) gp_fatal("Metal compiler for MetalFX failed: %s", e.localizedDescription.UTF8String);
        MTLFXTemporalScalerDescriptor *d = [MTLFXTemporalScalerDescriptor new];
        d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
        d.depthTextureFormat = depth.pixelFormat; d.motionTextureFormat = motion.pixelFormat;
        d.reactiveMaskTextureEnabled = YES; d.reactiveMaskTextureFormat = mask.pixelFormat;
        d.inputWidth = src.width; d.inputHeight = src.height; d.outputWidth = dst.width; d.outputHeight = dst.height;
        static id<MTL4FXTemporalScaler> old[8];                /* frames on their way still use it */
        static int at;
        old[at++ % 8] = scaler;
        scaler = [d newTemporalScalerWithDevice:gp_mtl compiler:compiler];
        if (!scaler) gp_fatal("MetalFX temporal scaler %lux%lu -> %lux%lu is not supported", (unsigned long)src.width, (unsigned long)src.height, (unsigned long)dst.width, (unsigned long)dst.height);
        if (color) gp_d3d9_release_texture_later(color);
        if (combined) gp_d3d9_release_texture_later(combined);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:src.width height:src.height mipmapped:NO];
        td.usage = scaler.colorTextureUsage | MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        color = [gp_mtl newTextureWithDescriptor:td];
        td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:dst.width height:dst.height mipmapped:NO];
        td.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        combined = [gp_mtl newTextureWithDescriptor:td];
        if (!color || !combined) gp_fatal("cannot create the MetalFX textures");
        gp_residency_add(color); gp_residency_add(combined);
        gp_log("MetalFX: the last frames are combined, %lux%lu to %lux%lu", (unsigned long)src.width, (unsigned long)src.height, (unsigned long)dst.width, (unsigned long)dst.height);
        first = true;
    }
    draw_image(cmd, src, color, src.width, src.height, DECODE, 1, 0);
    id<MTL4ComputeCommandEncoder> before = [cmd computeCommandEncoder];    /* the scaler must see the finished images */
    GP_SYNC_BARRIER(before);
    [before endEncoding];
    scaler.colorTexture = color; scaler.depthTexture = depth; scaler.motionTexture = motion; scaler.reactiveMaskTexture = mask; scaler.outputTexture = combined;
    scaler.inputContentWidth = src.width; scaler.inputContentHeight = src.height;
    scaler.jitterOffsetX = jitter[0]; scaler.jitterOffsetY = jitter[1];
    scaler.motionVectorScaleX = (float)src.width; scaler.motionVectorScaleY = (float)src.height;
    scaler.depthReversed = YES;
    scaler.reset = first;
    [scaler encodeToCommandBuffer:cmd];
    draw_image(cmd, combined, dst, dst.width, dst.height, ENCODE, 1, 0);
}

uint32_t gp_present_width, gp_present_height;                                    /* the game's image, for the pointer */
void gp_present_encode(id<MTL4CommandBuffer> cmd, id<MTLTexture> bb, id<CAMetalDrawable> drawable)
{
    gp_present_width = (uint32_t)bb.width; gp_present_height = (uint32_t)bb.height;
    id<MTLTexture> out = drawable.texture;
    const bool hdr = out.pixelFormat == MTLPixelFormatRGBA16Float;               /* a linear drawable */
    const float paper = hdr ? gp_enh_paper_white() : 1.0f;
    const float dither = !gp_enh.banding || bb.pixelFormat == MTLPixelFormatBGRA8Unorm ? 0.0f : hdr ? 1.0f / 1023.0f : 1.0f / 255.0f;
    double k = fmin((double)out.width / bb.width, (double)out.height / bb.height);      /* keep the game's aspect ratio */
    double vw = floor(bb.width * k), vh = floor(bb.height * k);
    if (!want_metalfx || (vw <= bb.width && vh <= bb.height)) { draw_image(cmd, bb, out, vw, vh, hdr ? DECODE : COPY, paper, dither); return; }
    draw_image(cmd, upscale(cmd, &for_window, bb, (NSUInteger)vw, (NSUInteger)vh, hdr), out, vw, vh, COPY, paper, hdr ? 0.0f : dither);
}
