/* Presentation of the Direct3D back buffer to the window.
   Plain:   copy the back buffer into a same-sized drawable.
   MetalFX: spatial upscale of the back buffer to the window's pixel size (Apple's MetalFX, Metal 4).
   HDR:     the back buffer is floating point (gp_enhance.m): sRGB encoded, 1.0 = SDR white, brighter parts above 1. It
            is decoded into an extended-range linear drawable, which macOS shows with the display's EDR headroom.
   Settings: MetalFX from the launcher (NSUserDefaults "MetalFX") or GP_METALFX = 0 or 1; HDR from the game's options
   menu (gp_enhance.h). */
#import <AppKit/AppKit.h>
#import <MetalFX/MetalFX.h>
#include "gp_present.h"
#include "gp_d3d9_state.h"
#include "gp_window.h"
#include "gp_enhance.h"

static bool want_hdr, want_metalfx;
static id<MTL4Compiler> compiler;
static id<MTL4FXSpatialScaler> scaler;
static id<MTLTexture> scaled;
static NSUInteger scaler_in_w, scaler_in_h, scaler_out_w, scaler_out_h;
static MTLPixelFormat scaler_format;
static id<MTLTexture> converted;
static id<MTL4ArgumentTable> table;
static id<MTLSamplerState> sampler;

static bool setting(const char *env, NSString *key)
{
    const char *e = getenv(env);
    if (e) return e[0] == '1';
    return [NSUserDefaults.standardUserDefaults boolForKey:key];
}

void gp_present_setup(CAMetalLayer *layer, uint32_t game_w, uint32_t game_h)
{
    want_hdr = gp_enh.hdr;
    want_metalfx = setting("GP_METALFX", @"MetalFX");
    uint32_t out_w = game_w, out_h = game_h;
    if (want_metalfx) {
        gp_window_pixel_size(gp_game_hwnd(), &out_w, &out_h);            /* the window's size in real pixels */
        if (out_w < game_w || out_h < game_h) { out_w = game_w; out_h = game_h; }
    }
    layer.pixelFormat = want_hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
    layer.drawableSize = CGSizeMake(out_w, out_h);
    layer.wantsExtendedDynamicRangeContent = want_hdr;
    if (want_hdr) {
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        layer.colorspace = cs;
        CGColorSpaceRelease(cs);
        float headroom = gp_enh_headroom();
        gp_log("HDR on; display headroom %.2fx%s", headroom, headroom <= 1.05f ? " (this display has no HDR headroom now: no brighter highlights)" : "");
    } else layer.colorspace = NULL;                                       /* as before HDR was turned on */
    if (want_metalfx) gp_log("MetalFX spatial upscaling %ux%u -> %ux%u", game_w, game_h, out_w, out_h);
}

static const char *present_msl =
    "#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { float4 pos [[position]]; float2 uv; };\n"
    "struct U { float decode; };\n"
    "vertex V present_vs(uint vid [[vertex_id]]) {\n"
    "    float2 p = float2((vid << 1) & 2, vid & 2);\n"                       /* fullscreen triangle */
    "    V o; o.pos = float4(p * 2.0f - 1.0f, 0.0f, 1.0f); o.uv = float2(p.x, 1.0f - p.y); return o; }\n"
    "float3 srgb_to_linear(float3 c) { return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f); }\n"
    "fragment float4 present_fs(V in [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {\n"
    "    float3 c = tex.sample(s, in.uv).rgb;\n"
    "    return float4(u.decode < 0.5f ? c : sign(c) * srgb_to_linear(abs(c)), 1.0f); }\n";

static id<MTLRenderPipelineState> pipeline(MTLPixelFormat format)
{
    static struct { MTLPixelFormat format; id<MTLRenderPipelineState> p; } cache[4];
    int n = 0;
    for (; n < 4 && cache[n].p; n++) if (cache[n].format == format) return cache[n].p;
    if (n == 4) gp_fatal("too many presentation formats");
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

/* draws src into the centre of dst, w x h pixels large; decode: from sRGB to linear light */
static void draw_image(id<MTL4CommandBuffer> cmd, id<MTLTexture> src, id<MTLTexture> dst, double w, double h, bool decode)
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
    float u = decode ? 1.0f : 0.0f;
    [table setAddress:gp_transient(&u, sizeof u, 256, NULL) atIndex:0];
    [table setTexture:src.gpuResourceID atIndex:0];
    [table setSamplerState:sampler.gpuResourceID atIndex:0];
    [enc setArgumentTable:table atStages:MTLRenderStageFragment];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
}

/* create the MetalFX scaler (and its output texture) for these sizes; recreated when they change */
static void ensure_scaler(NSUInteger in_w, NSUInteger in_h, NSUInteger out_w, NSUInteger out_h, MTLPixelFormat format)
{
    if (scaler && scaler_format == format && scaler_in_w == in_w && scaler_in_h == in_h && scaler_out_w == out_w && scaler_out_h == out_h) return;
    if (scaled) { gp_d3d9_release_texture_later(scaled); scaled = nil; }
    NSError *e = nil;
    if (!compiler) {
        compiler = [gp_mtl newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&e];
        if (!compiler) gp_fatal("Metal compiler for MetalFX failed: %s", e.localizedDescription.UTF8String);
    }
    MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
    const bool hdr = format == MTLPixelFormatRGBA16Float;                       /* then the image is linear light */
    d.colorTextureFormat = d.outputTextureFormat = format;
    d.inputWidth = in_w; d.inputHeight = in_h; d.outputWidth = out_w; d.outputHeight = out_h;
    d.colorProcessingMode = hdr ? MTLFXSpatialScalerColorProcessingModeHDR : MTLFXSpatialScalerColorProcessingModePerceptual;
    scaler = [d newSpatialScalerWithDevice:gp_mtl compiler:compiler];
    if (!scaler) gp_fatal("MetalFX spatial scaler %lux%lu -> %lux%lu is not supported", (unsigned long)in_w, (unsigned long)in_h, (unsigned long)out_w, (unsigned long)out_h);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:out_w height:out_h mipmapped:NO];
    td.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    scaled = [gp_mtl newTextureWithDescriptor:td];
    if (!scaled) gp_fatal("cannot create the MetalFX output texture");
    gp_residency_add(scaled);
    scaler_in_w = in_w; scaler_in_h = in_h; scaler_out_w = out_w; scaler_out_h = out_h; scaler_format = format;
}

uint32_t gp_present_width, gp_present_height;                                    /* the game's image, for the pointer */
void gp_present_encode(id<MTL4CommandBuffer> cmd, id<MTLTexture> bb, id<CAMetalDrawable> drawable)
{
    gp_present_width = (uint32_t)bb.width; gp_present_height = (uint32_t)bb.height;
    id<MTLTexture> out = drawable.texture;
    if (!want_metalfx && bb.pixelFormat == out.pixelFormat && !want_hdr && bb.width == out.width && bb.height == out.height) {
        id<MTL4ComputeCommandEncoder> ce = [cmd computeCommandEncoder];
        GP_SYNC_BARRIER(ce);
        [ce copyFromTexture:bb toTexture:out];
        [ce endEncoding];
        return;
    }
    const bool hdr = out.pixelFormat == MTLPixelFormatRGBA16Float;               /* a linear drawable */
    double k = fmin((double)out.width / bb.width, (double)out.height / bb.height);      /* keep the game's aspect ratio */
    double vw = floor(bb.width * k), vh = floor(bb.height * k);
    if (!want_metalfx || (vw <= bb.width && vh <= bb.height)) { draw_image(cmd, bb, out, vw, vh, hdr); return; }

    /* the scaler takes 0..1 gamma encoded or, for HDR, linear light */
    MTLPixelFormat format = hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
    id<MTLTexture> src = bb;
    if (hdr || bb.pixelFormat != format) {
        if (converted && (converted.pixelFormat != format || converted.width != bb.width || converted.height != bb.height)) { gp_d3d9_release_texture_later(converted); converted = nil; }
        if (!converted) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:bb.width height:bb.height mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            td.storageMode = MTLStorageModePrivate;
            converted = [gp_mtl newTextureWithDescriptor:td];
            if (!converted) gp_fatal("cannot create the MetalFX input texture");
            gp_residency_add(converted);
        }
        draw_image(cmd, bb, converted, bb.width, bb.height, hdr);
        src = converted;
    }
    ensure_scaler(bb.width, bb.height, (NSUInteger)vw, (NSUInteger)vh, format);
    id<MTL4ComputeCommandEncoder> fence = [cmd computeCommandEncoder];    /* the scaler must see the finished image */
    GP_SYNC_BARRIER(fence);
    [fence endEncoding];
    scaler.colorTexture = src;
    scaler.outputTexture = scaled;
    scaler.inputContentWidth = src.width; scaler.inputContentHeight = src.height;
    [scaler encodeToCommandBuffer:cmd];
    draw_image(cmd, scaled, out, vw, vh, false);
}
