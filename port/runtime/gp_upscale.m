/* Sharper color textures. The game's textures are small by today's standards, and their compression left blocks and stains. A network
   for the textures of old games, PBRify by Kim2091 (third_party/PBRify), redraws them at four times their size on the player's own Mac;
   half of that is kept, because a texture of four times the size takes sixteen times the memory. In memory they are ASTC (gp_astc.m).
   Only the color textures of materials are redrawn: no effects, menus, or pictures of the HUD. A texture is drawn as it is until its
   sharper version is ready. The results are kept as JPEG files in the caches folder, under a hash of the texture's pixels; the
   transparency comes from the game's texture each time. */
#import <CoreGraphics/CoreGraphics.h>
#import <CoreML/CoreML.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#include <os/lock.h>
#include "gp_upscale.h"
#include "gp_astc.h"
#include "gp_surface.h"
#include "gp_d3d9_state.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>

#pragma clang diagnostic ignored "-Wc23-extensions"          /* #embed */
static const uint8_t manifest[] = {
#embed "../third_party/PBRify/upscaler.mlpackage/Manifest.json"
}, layers[] = {
#embed "../third_party/PBRify/upscaler.mlpackage/Data/com.apple.CoreML/model.mlmodel"
}, weights[] = {
#embed "../third_party/PBRify/upscaler.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
};
enum { GROUPS = 4, INNER = 128, EDGE = 16, FADE = 8, TILE = INNER + 2 * EDGE,       /* neighbors overlap by 2 * FADE and are blended there */
       LARGEST = 1024, SMALLEST = 64, VERSION = 1 };

/* ------------------------------------------------------------- the network (upscaler thread) */
/* It runs on the Neural Engine, which the game leaves idle; on the GPU it would take the time of the game's frames. Core ML prepares
   it for this Mac once and keeps the result in the caches folder. */
static MLModel *model;
static MLMultiArray *tile_in;
static bool make_network(void)
{
    static bool tried;
    if (tried) return model != nil;
    tried = true;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *ready = [NSURL fileURLWithPath:[gp_surface_folder(@"Upscaler") stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%016llx.mlmodelc", gp_surface_hash(layers, sizeof layers, 0, 0) ^ gp_surface_hash(weights, sizeof weights, 0, 0)]]];
    MLModelConfiguration *c = [MLModelConfiguration new];
    c.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
    NSError *e = nil;
    model = [fm fileExistsAtPath:ready.path] ? [MLModel modelWithContentsOfURL:ready configuration:c error:&e] : nil;
    if (!model) {
        NSURL *package = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mlpackage"]]];
        NSURL *data = [package URLByAppendingPathComponent:@"Data/com.apple.CoreML"];
        [fm createDirectoryAtURL:[data URLByAppendingPathComponent:@"weights"] withIntermediateDirectories:YES attributes:nil error:nil];
        const bool written = [[NSData dataWithBytesNoCopy:(void *)manifest length:sizeof manifest freeWhenDone:NO] writeToURL:[package URLByAppendingPathComponent:@"Manifest.json"] options:0 error:&e] &&
            [[NSData dataWithBytesNoCopy:(void *)layers length:sizeof layers freeWhenDone:NO] writeToURL:[data URLByAppendingPathComponent:@"model.mlmodel"] options:0 error:&e] &&
            [[NSData dataWithBytesNoCopy:(void *)weights length:sizeof weights freeWhenDone:NO] writeToURL:[data URLByAppendingPathComponent:@"weights/weight.bin"] options:0 error:&e];
        __block NSURL *compiled = nil;
        __block NSError *problem = e;
        if (written) {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            [MLModel compileModelAtURL:package completionHandler:^(NSURL *u, NSError *x) { compiled = u; problem = x; dispatch_semaphore_signal(done); }];
            dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        }
        [fm removeItemAtURL:package error:nil];
        e = problem;
        if (compiled) {
            /* one that does not load, and those of other versions of the app */
            NSURL *folder = ready.URLByDeletingLastPathComponent;
            for (NSURL *old in [fm contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil options:0 error:nil])
                if ([old.pathExtension isEqualToString:@"mlmodelc"]) [fm removeItemAtURL:old error:nil];
            if ([fm moveItemAtURL:compiled toURL:ready error:&e]) model = [MLModel modelWithContentsOfURL:ready configuration:c error:&e];
        }
    }
    if (model) tile_in = [[MLMultiArray alloc] initWithShape:@[@1, @3, @(TILE), @(TILE)] dataType:MLMultiArrayDataTypeFloat16 error:&e];
    if (!tile_in) { model = nil; gp_log("sharper textures: not available: %s", e.localizedDescription.UTF8String); }
    return model != nil;
}
/* the values of an output without the gaps between its rows */
static bool values_of(id<MLFeatureProvider> r, NSString *name, int channels, float *to)
{
    MLMultiArray *a = [r featureValueForName:name].multiArrayValue;
    if (a.dataType != MLMultiArrayDataTypeFloat16 || a.count != channels * TILE * TILE) return false;
    [a getBytesWithHandler:^(const void *bytes, NSInteger size) {
        const NSInteger plane = a.strides[1].integerValue, row = a.strides[2].integerValue, step = a.strides[3].integerValue;
        for (int c = 0; c < channels; c++) for (int y = 0; y < TILE; y++) {
            const __fp16 *p = (const __fp16 *)bytes + c * plane + y * row;
            float *q = to + (c * TILE + y) * TILE;
            for (int x = 0; x < TILE; x++) q[x] = p[x * step];
        }
    }];
    return true;
}
/* one tile from tile_in to 2 * TILE rows of 2 * TILE colors. The network ends with sixteen new pixels for each old one; a new pixel is
   the sum of one lookup in each group of its output, at places the network chose. */
static bool run_tile(float *out)
{
    static float *y, *at;
    if (!y) { y = malloc(3 * GROUPS * TILE * TILE * sizeof *y); at = malloc(32 * GROUPS * TILE * TILE * sizeof *at); }
    NSError *e = nil;
    id<MLFeatureProvider> r = [model predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithDictionary:@{ @"x": tile_in } error:&e] error:&e];
    if (!r || !y || !at || !values_of(r, @"y", 3 * GROUPS, y) || !values_of(r, @"at", 32 * GROUPS, at)) {
        gp_log("sharper textures: the network failed: %s", e.localizedDescription.UTF8String);
        return false;
    }
    enum { N = TILE * TILE };
    memset(out, 0, 3 * 4 * N * sizeof *out);
    for (int v = 0; v < TILE; v++) for (int u = 0; u < TILE; u++) for (int k = 0; k < 16; k++) {
        float color[3] = {0};
        for (int g = 0; g < GROUPS; g++) {
            const float *o = at + (g * 16 + k) * N + v * TILE + u;
            const float px = fminf(fmaxf((float)u + o[0], 0), TILE - 1), py = fminf(fmaxf((float)v + o[16 * GROUPS * N], 0), TILE - 1);
            const int x0 = MIN((int)px, TILE - 2), y0 = MIN((int)py, TILE - 2);
            const float fx = px - (float)x0, fy = py - (float)y0;
            for (int c = 0; c < 3; c++) {
                const float *q = y + (3 * g + c) * N + y0 * TILE + x0;
                color[c] += (q[0] * (1 - fx) + q[1] * fx) * (1 - fy) + (q[TILE] * (1 - fx) + q[TILE + 1] * fx) * fy;
            }
        }
        float *q = out + 3 * ((2 * v + k / 8) * 2 * TILE + 2 * u + k % 4 / 2);             /* four of them make one of the pixels that are kept */
        for (int c = 0; c < 3; c++) q[c] += 0.25f * fminf(fmaxf(color[c], 0), 1);
    }
    return true;
}

/* ------------------------------------------------------------- a whole texture; textures repeat beyond their edges */
/* the network shifts the colors a little: what differs over some distance is put back. lo: the new texture at the old size */
static bool put_back_colors(float *px, const uint8_t *rgba, uint32_t w, uint32_t h)
{
    enum { R = 18 };                                       /* three times the width of the blur */
    float k[2 * R + 1], sum = 0;
    for (int i = -R; i <= R; i++) sum += k[i + R] = expf(-0.5f * (float)(i * i) / 36.0f);
    const size_t n = (size_t)w * h;
    float *a = calloc(n * 3, sizeof *a), *b = calloc(n * 3, sizeof *b);
    if (!a || !b) { free(a); free(b); return false; }
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) for (uint32_t c = 0; c < 3; c++) {
        const float *q = px + 4 * ((size_t)2 * y * 2 * w + 2 * x) + c;
        a[3 * ((size_t)y * w + x) + c] = rgba[4 * ((size_t)y * w + x) + c] / 255.0f - 0.25f * (q[0] + q[4] + q[8 * w] + q[8 * w + 4]);
    }
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) for (int i = -R; i <= R; i++) {
        const float *q = a + 3 * ((size_t)y * w + (x + (uint32_t)(i + R) + w * R - R) % w), f = k[i + R] / sum;
        float *o = b + 3 * ((size_t)y * w + x);
        o[0] += f * q[0]; o[1] += f * q[1]; o[2] += f * q[2];
    }
    memset(a, 0, n * 3 * sizeof *a);
    for (uint32_t y = 0; y < h; y++) for (int i = -R; i <= R; i++) {
        const float *q = b + 3 * (size_t)((y + (uint32_t)(i + R) + h * R - R) % h) * w, f = k[i + R] / sum;
        float *o = a + 3 * (size_t)y * w;
        for (uint32_t x = 0; x < 3 * w; x++) o[x] += f * q[x];
    }
    for (uint32_t y = 0; y < 2 * h; y++) for (uint32_t x = 0; x < 2 * w; x++) {
        const uint32_t x0 = x / 2, y0 = y / 2, x1 = (x & 1 ? x0 + 1 : x0 + w - 1) % w, y1 = (y & 1 ? y0 + 1 : y0 + h - 1) % h;
        for (uint32_t c = 0; c < 3; c++)
            px[4 * ((size_t)y * 2 * w + x) + c] += 0.5625f * a[3 * ((size_t)y0 * w + x0) + c] + 0.1875f * (a[3 * ((size_t)y0 * w + x1) + c] + a[3 * ((size_t)y1 * w + x0) + c]) + 0.0625f * a[3 * ((size_t)y1 * w + x1) + c];
    }
    free(a); free(b);
    return true;
}
/* RGBA8, 2w x 2h, opaque; the caller frees it */
static uint8_t *redraw(const uint8_t *rgba, uint32_t w, uint32_t h)
{
    enum { N = 2 * (INNER + 2 * FADE), SKIP = 2 * (EDGE - FADE), OUT = 2 * TILE };
    const size_t n = (size_t)w * h * 4;
    float *out = malloc(3 * OUT * OUT * sizeof *out), *px = calloc(n * 4, sizeof *px), ramp[N];        /* red, green, blue, weight */
    uint8_t *result = malloc(n * 4);
    bool ok = out && px && result && make_network();
    for (int i = 0; i < N; i++) ramp[i] = fminf(1.0f, (fminf((float)i, (float)(N - 1 - i)) + 0.5f) / (4 * FADE));
    for (uint32_t ty = 0; ok && ty < h; ty += INNER) for (uint32_t tx = 0; ok && tx < w; tx += INNER) @autoreleasepool {
        [tile_in getMutableBytesWithHandler:^(void *bytes, NSInteger size, NSArray<NSNumber *> *strides) {
            const NSInteger plane = strides[1].integerValue, row = strides[2].integerValue;
            for (uint32_t y = 0; y < TILE; y++) for (uint32_t x = 0; x < TILE; x++) {
                const uint8_t *p = rgba + 4 * ((size_t)((ty + y + h * EDGE - EDGE) % h) * w + (tx + x + w * EDGE - EDGE) % w);
                for (NSInteger k = 0; k < 3; k++) ((__fp16 *)bytes)[k * plane + (NSInteger)y * row + x] = p[k] / 255.0f;
            }
        }];
        if (!(ok = run_tile(out))) break;
        for (uint32_t y = 0; y < N; y++) for (uint32_t x = 0; x < N; x++) {
            float *q = px + 4 * ((size_t)((2 * ty + y + 2 * h * FADE - 2 * FADE) % (2 * h)) * 2 * w + (2 * tx + x + 2 * w * FADE - 2 * FADE) % (2 * w));
            const float f = ramp[x] * ramp[y];
            const float *o = out + 3 * ((y + SKIP) * OUT + x + SKIP);
            for (uint32_t k = 0; k < 3; k++) q[k] += f * o[k];
            q[3] += f;
        }
    }
    for (size_t i = 0; ok && i < n; i++) for (int k = 0; k < 3; k++) px[4 * i + (size_t)k] /= px[4 * i + 3];
    if (ok) ok = put_back_colors(px, rgba, w, h);
    for (size_t i = 0; ok && i < n; i++) {
        for (int k = 0; k < 3; k++) { const float v = px[4 * i + (size_t)k] * 255.0f + 0.5f; result[4 * i + (size_t)k] = v > 0 ? v < 255 ? (uint8_t)v : 255 : 0; }       /* NaN: 0 */
        result[4 * i + 3] = 255;
    }
    free(out); free(px);
    if (!ok) { free(result); result = NULL; }
    return result;
}

/* ------------------------------------------------------------- files */
static CGColorSpaceRef colors(void) { static CGColorSpaceRef c; if (!c) c = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); return c; }
static CGContextRef drawing(uint8_t *p, uint32_t w, uint32_t h) { return CGBitmapContextCreate(p, w, h, 8, 4 * (size_t)w, colors(), (CGBitmapInfo)kCGImageAlphaNoneSkipLast); }
static uint8_t *read_file(NSURL *file, uint32_t w, uint32_t h)
{
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL);
    CGImageRef i = s ? CGImageSourceCreateImageAtIndex(s, 0, NULL) : NULL;
    uint8_t *p = i && CGImageGetWidth(i) == w && CGImageGetHeight(i) == h ? malloc((size_t)w * h * 4) : NULL;
    CGContextRef c = p ? drawing(p, w, h) : NULL;
    if (c) { CGContextSetBlendMode(c, kCGBlendModeCopy); CGContextDrawImage(c, CGRectMake(0, 0, w, h), i); CGContextRelease(c); }
    else { free(p); p = NULL; }
    if (i) CGImageRelease(i);
    if (s) CFRelease(s);
    return p;
}
static void write_file(NSURL *file, uint8_t *p, uint32_t w, uint32_t h)
{
    CGContextRef c = drawing(p, w, h);
    CGImageRef i = c ? CGBitmapContextCreateImage(c) : NULL;
    NSMutableData *d = [NSMutableData new];
    CGImageDestinationRef o = i ? CGImageDestinationCreateWithData((__bridge CFMutableDataRef)d, CFSTR("public.jpeg"), 1, NULL) : NULL;
    if (o) {
        CGImageDestinationAddImage(o, i, (__bridge CFDictionaryRef)@{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.95 });
        if (CGImageDestinationFinalize(o)) [d writeToURL:file atomically:YES];
        CFRelease(o);
    }
    if (i) CGImageRelease(i);
    if (c) CGContextRelease(c);
}

/* ------------------------------------------------------------- the finished texture */
static void put_alpha(uint8_t *p, uint32_t w, uint32_t h, const uint8_t *from)       /* from: the same size */
{
    for (size_t i = 0; i < (size_t)w * h; i++) p[4 * i + 3] = from[4 * i + 3];
}
/* p: overwritten. The transparency of the first level is that of the game's between its pixels, and of each smaller one the game's own. */
static id<MTLTexture> texture_from(uint8_t *p, id<MTLTexture> game, const uint8_t *rgba)
{
    const uint32_t gw = (uint32_t)game.width, gh = (uint32_t)game.height;
    uint32_t w = 2 * gw, h = 2 * gh;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatASTC_4x4_LDR width:w height:h mipmapped:YES];
    d.storageMode = MTLStorageModeShared; d.usage = MTLTextureUsageShaderRead;
    d.mipmapLevelCount = MIN(d.mipmapLevelCount, game.mipmapLevelCount + 1);
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    void *blocks = NULL;
    if (!t || posix_memalign(&blocks, 16, gp_astc_bytes(w, h))) return nil;
    bool holes = false;
    for (size_t i = 0; !holes && i < (size_t)gw * gh; i++) holes = rgba[4 * i + 3] != 255;
    if (holes) for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
        const uint32_t x0 = x / 2, y0 = y / 2, x1 = (x & 1 ? x0 + 1 : x0 + gw - 1) % gw, y1 = (y & 1 ? y0 + 1 : y0 + gh - 1) % gh;
#define AT(x, y) rgba[4 * ((size_t)(y) * gw + (x)) + 3]
        p[4 * ((size_t)y * w + x) + 3] = (uint8_t)((9 * AT(x0, y0) + 3 * AT(x1, y0) + 3 * AT(x0, y1) + AT(x1, y1) + 8) / 16);
#undef AT
    }
    for (uint32_t level = 0; ; level++) {
        if (holes && level) {
            __attribute__((objc_precise_lifetime)) id<MTLBuffer> b = gp_surface_pixels(game, level - 1);
            if (b) put_alpha(p, w, h, b.contents);
        }
        const bool ok = gp_astc_encode(p, w, h, blocks);
        if (ok) [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level withBytes:blocks bytesPerRow:gp_astc_row(w)];
        if (!ok || level + 1 == t.mipmapLevelCount) { free(blocks); return ok ? t : nil; }
        const uint32_t nw = w > 1 ? w / 2 : 1, nh = h > 1 ? h / 2 : 1;
        for (uint32_t y = 0; y < nh; y++) for (uint32_t x = 0; x < nw; x++) for (uint32_t k = 0; k < 4; k++) {   /* in place: never ahead of what is read */
            const size_t x0 = w > 1 ? 2 * x : 0, x1 = w > 1 ? x0 + 1 : 0, y0 = h > 1 ? 2 * y : 0, y1 = h > 1 ? y0 + 1 : 0;
            const uint32_t sum = p[4 * (y0 * w + x0) + k] + p[4 * (y0 * w + x1) + k] + p[4 * (y1 * w + x0) + k] + p[4 * (y1 * w + x1) + k];
            p[4 * ((size_t)y * nw + x) + k] = (uint8_t)((sum + 2) / 4);
        }
        w = nw; h = nh;
    }
}

/* ------------------------------------------------------------- what the renderer asks for */
/* The game loads the same picture into several textures as a level goes on: one sharper version for all of them, by the hash of its pixels. */
typedef struct { uint64_t hash; id<MTLTexture> tex; uint32_t users; bool resident; } picture;
typedef struct { uint32_t index, since; uint64_t hash; } answer;           /* hash 0: this texture stays as it is */
enum { PICTURES = 4096, ANSWERS = 16384 };
static picture *pictures;                                  /* all under the lock; users and resident: only the renderer thread */
static uint32_t npictures;
static answer *answers;
static uint32_t nanswers;
static size_t memory;
static uint32_t waiting, made, kept, refused;
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static atomic_bool news;
static dispatch_queue_t upscaler;
/* gp_res.fine: 0 not asked yet, 1 seen, 2 asked, 3 stays as it is, 4 and more: a picture's place + 4 */
enum { FRESH, SEEN, ASKED, PLAIN, PICTURE };

static uint32_t place_of(uint64_t hash)                    /* PICTURES: none. Under the lock */
{
    for (uint32_t i = 0; i < npictures; i++) if (pictures[i].tex && pictures[i].hash == hash) return i;
    return PICTURES;
}
static size_t allowed(void) { return gp_mtl.recommendedMaxWorkingSetSize / 8; }
/* worker threads: what became of a texture. t: its new picture, nil if there is one already, or none (hash 0) */
static void answer_with(uint32_t index, uint32_t since, uint64_t hash, id<MTLTexture> t)
{
    os_unfair_lock_lock(&lock);
    if (t && place_of(hash) == PICTURES) {
        uint32_t i = 0;
        while (i < npictures && pictures[i].tex) i++;
        if (i < PICTURES) { pictures[i] = (picture){ hash, t, 0, false }; memory += t.allocatedSize; if (i == npictures) npictures++; }
        else hash = 0;
    }
    if (nanswers < ANSWERS) answers[nanswers++] = (answer){ index, since, hash };
    const bool last = !--waiting;
    uint32_t held = 0;
    for (uint32_t i = 0; last && i < npictures; i++) held += pictures[i].tex != nil;
    const size_t bytes = memory;
    os_unfair_lock_unlock(&lock);
    atomic_store(&news, true);
    if (last) gp_log("sharper textures: %u made, %u from the cache; %u in memory (%zu of at most %zu MB), %u left as they are for lack of memory", made, kept, held, bytes >> 20, allowed() >> 20, refused);
}
/* true: the picture is there already, or there is no room for it */
static bool settled(id<MTLTexture> t, uint32_t index, uint32_t since, uint64_t hash)
{
    os_unfair_lock_lock(&lock);
    const bool there = place_of(hash) != PICTURES, full = !there && memory + t.width * t.height * 6 > allowed();
    refused += full;
    os_unfair_lock_unlock(&lock);
    if (there || full) answer_with(index, since, there ? hash : 0, nil);
    return there || full;
}
static void ask(id<MTLTexture> t, uint32_t index, uint32_t since)
{
    os_unfair_lock_lock(&lock);
    waiting++;
    os_unfair_lock_unlock(&lock);
    dispatch_async(gp_surface_worker(), ^{ @autoreleasepool {
        const uint32_t w = (uint32_t)t.width, h = (uint32_t)t.height;
        id<MTLBuffer> px = gp_surface_is_color(t) ? gp_surface_pixels(t, 0) : nil;
        if (!px) { answer_with(index, since, 0, nil); return; }
        const uint64_t x = gp_surface_hash(px.contents, (size_t)w * h * 4, w, h), hash = x ? x : 1;
        if (settled(t, index, since, hash)) return;
        static NSString *folder;
        if (!folder) folder = gp_surface_folder(@"Sharper Textures");
        NSURL *file = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx-%ux%u-%d.jpg", hash, w, h, VERSION]]];
        uint8_t *p = read_file(file, 2 * w, 2 * h);
        if (p) {
            kept++;
            id<MTLTexture> n = texture_from(p, t, px.contents);
            free(p);
            answer_with(index, since, n ? hash : 0, n);
            return;
        }
        dispatch_async(upscaler, ^{ @autoreleasepool {       /* takes seconds: not in the way of what only has to be read */
            __attribute__((objc_precise_lifetime)) id<MTLBuffer> pixels = px;
            if (settled(t, index, since, hash)) return;
            uint8_t *q = redraw(pixels.contents, w, h);
            id<MTLTexture> n = nil;
            if (q) { write_file(file, q, 2 * w, 2 * h); n = texture_from(q, t, pixels.contents); free(q); made++; }
            answer_with(index, since, n ? hash : 0, n);
        } });
    } });
}
static void drop(uint32_t i)                               /* under the lock */
{
    picture *p = &pictures[i];
    if (p->users || !p->tex) return;
    memory -= p->tex.allocatedSize;
    if (p->resident) gp_d3d9_release_texture_later(p->tex);
    *p = (picture){0};
}
static void take_answers(void)
{
    os_unfair_lock_lock(&lock);
    for (uint32_t k = 0; k < nanswers; k++) {
        const answer a = answers[k];
        gp_res *r = gp_res_at(a.index);
        const uint32_t i = a.hash ? place_of(a.hash) : PICTURES;
        if (r && r->fine == ASKED && r->fine_since == a.since) {      /* else the game has released the texture in the meantime */
            if (i == PICTURES) r->fine = a.hash ? FRESH : PLAIN;          /* FRESH: its picture has just left with another texture */
            else {
                if (!pictures[i].resident) { gp_residency_add(pictures[i].tex); pictures[i].resident = true; }
                pictures[i].users++;
                r->fine = PICTURE + i;
            }
        } else if (i != PICTURES) drop(i);
    }
    nanswers = 0;
    os_unfair_lock_unlock(&lock);
}
void gp_upscale_forget(gp_res *r)
{
    if (r->fine >= PICTURE) {
        os_unfair_lock_lock(&lock);
        const uint32_t i = r->fine - PICTURE;
        pictures[i].users--;
        drop(i);
        os_unfair_lock_unlock(&lock);
    }
    r->fine = FRESH;
}
id<MTLTexture> gp_upscaled(gp_res *r, uint32_t index)
{
    if (atomic_exchange(&news, false)) take_answers();
    if (r->fine >= PICTURE) return pictures[r->fine - PICTURE].tex;
    if (r->fine == PLAIN || r->fine == ASKED) return r->tex;
    if (r->fine == FRESH) {
        const MTLPixelFormat f = r->tex.pixelFormat;
        const bool fits = r->kind == R_TEXTURE && r->levels > 1 && r->width >= SMALLEST && r->height >= SMALLEST && r->width <= LARGEST && r->height <= LARGEST &&
            !(r->width & (r->width - 1)) && !(r->height & (r->height - 1)) &&
            (f == MTLPixelFormatBC1_RGBA || f == MTLPixelFormatBC2_RGBA || f == MTLPixelFormatBC3_RGBA || f == MTLPixelFormatBGRA8Unorm) && !(r->tex.usage & MTLTextureUsageRenderTarget);
        r->fine = fits ? SEEN : PLAIN;
        r->fine_since = (uint32_t)D.frame_serial;
    } else if ((uint32_t)D.frame_serial - r->fine_since > 8) {               /* its pixels have reached the GPU */
        static uint32_t number;
        if (!pictures) {
            pictures = (picture *)calloc(PICTURES, sizeof *pictures); answers = calloc(ANSWERS, sizeof *answers);
            upscaler = dispatch_queue_create("upscaler", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        }
        r->fine = ASKED;
        r->fine_since = ++number;
        ask(r->tex, index, number);
    }
    return r->tex;
}
