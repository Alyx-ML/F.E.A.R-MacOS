/* Sharper color textures. The game's textures are small by today's standards, and their compression left blocks and stains. Two networks
   for the textures of old games, PBRify by Kim2091 (third_party/PBRify), redraw them at four times their size on the player's own Mac.
   Version 3 takes a second for a texture and is used first. Version 4 draws more detail but takes thirteen times as long: it replaces
   the textures one after the other while the game is played, but not skin, which it makes blotchy. Both begin with what fills most
   of the screen: about once a second the GPU counts the pixels of each surface. Half of the new size is kept, because a texture of four times the size takes sixteen times the memory;
   only the weapon and the arms before the camera go through version 4 a second time and keep all of it. In memory they are ASTC (gp_astc.m).
   All pictures on surfaces are redrawn, with what shines by itself, such as signs and screens, and the paintings of the menus (gp_surface.m
   finds them): no smoke, fire or flashes, which are soft on purpose, no HUD, and no maps that hold numbers instead of colors.
   A texture is drawn as it is until its sharper version is ready. The best result of each is kept as a HEIC file in the caches folder,
   under a hash of the texture's pixels; the transparency comes from the game's texture each time.
   gp_upscale_all() does the same for every texture of the game at once, without the game (--sharpen, for developers). */
#import <CoreGraphics/CoreGraphics.h>
#import <CoreML/CoreML.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <QuartzCore/QuartzCore.h>
#include <os/lock.h>
#include "gp_upscale.h"
#include "gp_astc.h"
#include "gp_surface.h"
#include "gp_d3d9_state.h"
#include "gp_enhance.h"
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <sys/file.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wc23-extensions"          /* #embed */
static const uint8_t manifest3[] = {
#embed "../third_party/PBRify/upscaler.mlpackage/Manifest.json"
}, layers3[] = {
#embed "../third_party/PBRify/upscaler.mlpackage/Data/com.apple.CoreML/model.mlmodel"
}, weights3[] = {
#embed "../third_party/PBRify/upscaler.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
}, manifest4[] = {
#embed "../third_party/PBRify/upscaler_v4.mlpackage/Manifest.json"
}, layers4[] = {
#embed "../third_party/PBRify/upscaler_v4.mlpackage/Data/com.apple.CoreML/model.mlmodel"
}, weights4[] = {
#embed "../third_party/PBRify/upscaler_v4.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
};
enum { GROUPS = 4, INNER = 128, EDGE = 16, FADE = 8, TILE = INNER + 2 * EDGE,       /* neighbors overlap by 2 * FADE and are blended there */
       LARGEST = 2048, SMALLEST = 16, LATER = 1 << 21 };                /* more pixels than this take too much memory while the game runs: only gp_upscale_all() */

/* ------------------------------------------------------------- the networks */
/* They run on the Neural Engine, which the game leaves idle; on the GPU it would take the time of the game's frames. Core ML prepares
   them for this Mac once and keeps the result in the caches folder. */
typedef struct {
    int version;                                           /* of PBRify; the files of the results end with 1 for version 3, and 2 for version 4 */
    const uint8_t *manifest, *layers, *weights;
    size_t manifest_size, layers_size, weights_size;
    MLComputeUnits units;
    bool (*go_on)(uint64_t hash);                          /* asked before each tile; NULL: always */
    pthread_mutex_t busy;                                  /* one tile at a time */
    bool tried;
    __unsafe_unretained MLModel *model;                    /* both are kept for good */
    __unsafe_unretained MLMultiArray *tile;                /* the input */
    float *y, *at, *out;
} network;
#define NETWORK(v, on, ask) { .version = v, .units = on, .go_on = ask, .busy = PTHREAD_MUTEX_INITIALIZER, .manifest = manifest##v, .layers = layers##v, .weights = weights##v, .manifest_size = sizeof manifest##v, .layers_size = sizeof layers##v, .weights_size = sizeof weights##v }
static bool may_go_on(uint64_t hash);
static network quick = NETWORK(3, MLComputeUnitsCPUAndNeuralEngine, NULL), detailed = NETWORK(4, MLComputeUnitsCPUAndNeuralEngine, may_go_on);
static bool make_network(network *net)
{
    if (net->tried) return net->model != nil;
    net->tried = true;
    MLModel *model = nil;
    MLMultiArray *tile = nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *ready = [NSURL fileURLWithPath:[gp_surface_folder(@"Upscaler") stringByAppendingPathComponent:
        [NSString stringWithFormat:@"v%d-%016llx.mlmodelc", net->version, gp_surface_hash(net->layers, net->layers_size, 0, 0) ^ gp_surface_hash(net->weights, net->weights_size, 0, 0)]]];
    MLModelConfiguration *c = [MLModelConfiguration new];
    c.computeUnits = net->units;
    NSError *e = nil;
    model = [fm fileExistsAtPath:ready.path] ? [MLModel modelWithContentsOfURL:ready configuration:c error:&e] : nil;
    if (!model) {
        NSURL *package = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mlpackage"]]];
        NSURL *data = [package URLByAppendingPathComponent:@"Data/com.apple.CoreML"];
        [fm createDirectoryAtURL:[data URLByAppendingPathComponent:@"weights"] withIntermediateDirectories:YES attributes:nil error:nil];
        const bool written = [[NSData dataWithBytesNoCopy:(void *)net->manifest length:net->manifest_size freeWhenDone:NO] writeToURL:[package URLByAppendingPathComponent:@"Manifest.json"] options:0 error:&e] &&
            [[NSData dataWithBytesNoCopy:(void *)net->layers length:net->layers_size freeWhenDone:NO] writeToURL:[data URLByAppendingPathComponent:@"model.mlmodel"] options:0 error:&e] &&
            [[NSData dataWithBytesNoCopy:(void *)net->weights length:net->weights_size freeWhenDone:NO] writeToURL:[data URLByAppendingPathComponent:@"weights/weight.bin"] options:0 error:&e];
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
                if ([old.pathExtension isEqualToString:@"mlmodelc"] && ![old.lastPathComponent hasPrefix:net->version == 3 ? @"v4-" : @"v3-"]) [fm removeItemAtURL:old error:nil];
            if ([fm moveItemAtURL:compiled toURL:ready error:&e]) model = [MLModel modelWithContentsOfURL:ready configuration:c error:&e];
        }
    }
    if (model) tile = [[MLMultiArray alloc] initWithShape:@[@1, @3, @(TILE), @(TILE)] dataType:MLMultiArrayDataTypeFloat16 error:&e];
    if (tile) { net->model = (__bridge MLModel *)CFBridgingRetain(model); net->tile = (__bridge MLMultiArray *)CFBridgingRetain(tile); }
    else gp_log("sharper textures: PBRify %d is not available: %s", net->version, e.localizedDescription.UTF8String);
    return net->model != nil;
}
/* the values of an output without the gaps between its rows */
static bool values_of(id<MLFeatureProvider> r, NSString *name, int channels, int size, float *to)
{
    MLMultiArray *a = [r featureValueForName:name].multiArrayValue;
    if (a.dataType != MLMultiArrayDataTypeFloat16 || a.count != channels * size * size) return false;
    [a getBytesWithHandler:^(const void *bytes, NSInteger n) {
        const NSInteger plane = a.strides[1].integerValue, row = a.strides[2].integerValue, step = a.strides[3].integerValue;
        for (int c = 0; c < channels; c++) for (int y = 0; y < size; y++) {
            const __fp16 *p = (const __fp16 *)bytes + c * plane + y * row;
            float *q = to + (c * size + y) * size;
            for (int x = 0; x < size; x++) q[x] = p[x * step];
        }
    }];
    return true;
}
/* one tile from net->tile to 2 * TILE rows of 2 * TILE colors in net->out. Version 4 gives them as they are. Version 3 ends with sixteen
   new pixels for each old one; a new pixel is the sum of one lookup in each group of its output, at places the network chose. */
static bool run_tile(network *net)
{
    enum { N = TILE * TILE };
    if (!net->out) {
        net->out = malloc(3 * 4 * N * sizeof *net->out);
        net->y = malloc(3 * GROUPS * N * sizeof *net->y);               /* the same size for both */
        if (net->version == 3) net->at = malloc(32 * GROUPS * N * sizeof *net->at);
    }
    float *y = net->y, *at = net->at, *out = net->out;
    if (!y || !out || (net->version == 3 && !at)) return false;
    NSError *e = nil;
    id<MLFeatureProvider> r = [net->model predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithDictionary:@{ @"x": net->tile } error:&e] error:&e];
    if (!r || !(net->version == 3 ? values_of(r, @"y", 3 * GROUPS, TILE, y) && values_of(r, @"at", 32 * GROUPS, TILE, at) : values_of(r, @"y", 3, 2 * TILE, y))) {
        gp_log("sharper textures: PBRify %d failed: %s", net->version, e.localizedDescription.UTF8String);
        return false;
    }
    if (net->version != 3) {
        for (int i = 0; i < 4 * N; i++) for (int c = 0; c < 3; c++) out[3 * i + c] = fminf(fmaxf(y[c * 4 * N + i], 0), 1);
        return true;
    }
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
/* b: the average of a (w x h values) around each place, by weights that fall off over s pixels. t: room for as many values */
static void soften(const float *a, float *b, float *t, uint32_t w, uint32_t h, float s)
{
    const int r = (int)ceilf(3 * s);
    float k[64], sum = 0;
    for (int i = -r; i <= r; i++) sum += k[i + r] = expf(-0.5f * (float)(i * i) / (s * s));
    memset(t, 0, (size_t)w * h * sizeof *t);
    memset(b, 0, (size_t)w * h * sizeof *b);
    for (uint32_t y = 0; y < h; y++) for (int i = -r; i <= r; i++) {
        const float *q = a + (size_t)((y + (uint32_t)(i + r) + h * (uint32_t)r - (uint32_t)r) % h) * w, f = k[i + r] / sum;
        float *o = t + (size_t)y * w;
        for (uint32_t x = 0; x < w; x++) o[x] += f * q[x];
    }
    for (uint32_t y = 0; y < h; y++) for (int i = -r; i <= r; i++) {
        const float *q = t + (size_t)y * w, f = k[i + r] / sum;
        float *o = b + (size_t)y * w;
        for (uint32_t x = 0, from = (uint32_t)((int)(w * (uint32_t)r) + i) % w; x < w; x++, from = from + 1 == w ? 0 : from + 1) o[x] += f * q[from];
    }
}
/* More contrast in the detail, of about one pixel, and of about six, which is still seen a few steps away. Strong edges, such as those of
   letters, get little of it, so that they do not glow. */
static bool add_contrast(float *px, uint32_t w, uint32_t h, float much)
{
    const size_t n = (size_t)w * h;
    float *l = malloc(4 * n * sizeof *l), *small = l + n, *large = l + 2 * n;
    if (!l) return false;
    for (size_t i = 0; i < n; i++) l[i] = 0.299f * px[4 * i] + 0.587f * px[4 * i + 1] + 0.114f * px[4 * i + 2];
    soften(l, small, l + 3 * n, w, h, 1.2f);
    soften(l, large, l + 3 * n, w, h, 6.0f);
    for (size_t i = 0; i < n; i++) {
        const float d = much * 0.6f * (l[i] - small[i]) + much * 0.3f * (l[i] - large[i]), add = d / (1 + fabsf(d) / 0.12f);
        for (int k = 0; k < 3; k++) px[4 * i + (size_t)k] += add;
    }
    free(l);
    return true;
}
/* RGBA8, 2w x 2h, opaque; the caller frees it. NULL: failed, or nobody wants it any more */
static uint8_t *redraw(network *net, const uint8_t *rgba, uint32_t w, uint32_t h, uint64_t hash, float contrast)
{
    enum { N = 2 * (INNER + 2 * FADE), SKIP = 2 * (EDGE - FADE), OUT = 2 * TILE };
    const size_t n = (size_t)w * h * 4;
    float *px = calloc(n * 4, sizeof *px), ramp[N];        /* red, green, blue, weight */
    uint8_t *result = malloc(n * 4);
    pthread_mutex_lock(&net->busy);
    bool ok = make_network(net) && px && result;
    pthread_mutex_unlock(&net->busy);
    for (int i = 0; i < N; i++) ramp[i] = fminf(1.0f, (fminf((float)i, (float)(N - 1 - i)) + 0.5f) / (4 * FADE));
    for (uint32_t ty = 0; ok && ty < h; ty += INNER) for (uint32_t tx = 0; ok && tx < w; tx += INNER) @autoreleasepool {
        if (net->go_on && !net->go_on(hash)) { ok = false; break; }
        pthread_mutex_lock(&net->busy);
        [net->tile getMutableBytesWithHandler:^(void *bytes, NSInteger size, NSArray<NSNumber *> *strides) {
            const NSInteger plane = strides[1].integerValue, row = strides[2].integerValue;
            for (uint32_t y = 0; y < TILE; y++) for (uint32_t x = 0; x < TILE; x++) {
                const uint8_t *p = rgba + 4 * ((size_t)((ty + y + h * EDGE - EDGE) % h) * w + (tx + x + w * EDGE - EDGE) % w);
                for (NSInteger k = 0; k < 3; k++) ((__fp16 *)bytes)[k * plane + (NSInteger)y * row + x] = p[k] / 255.0f;
            }
        }];
        ok = run_tile(net);
        for (uint32_t y = 0; ok && y < N; y++) for (uint32_t x = 0; x < N; x++) {
            float *q = px + 4 * ((size_t)((2 * ty + y + 2 * h * FADE - 2 * FADE) % (2 * h)) * 2 * w + (2 * tx + x + 2 * w * FADE - 2 * FADE) % (2 * w));
            const float f = ramp[x] * ramp[y];
            const float *o = net->out + 3 * ((y + SKIP) * OUT + x + SKIP);
            for (uint32_t k = 0; k < 3; k++) q[k] += f * o[k];
            q[3] += f;
        }
        pthread_mutex_unlock(&net->busy);
    }
    for (size_t i = 0; ok && i < n; i++) for (int k = 0; k < 3; k++) px[4 * i + (size_t)k] /= px[4 * i + 3];
    if (ok) ok = put_back_colors(px, rgba, w, h) && (contrast <= 0 || add_contrast(px, 2 * w, 2 * h, contrast));
    for (size_t i = 0; ok && i < n; i++) {
        for (int k = 0; k < 3; k++) { const float v = px[4 * i + (size_t)k] * 255.0f + 0.5f; result[4 * i + (size_t)k] = v > 0 ? v < 255 ? (uint8_t)v : 255 : 0; }       /* NaN: 0 */
        result[4 * i + 3] = 255;
    }
    free(px);
    if (!ok) { free(result); result = NULL; }
    return result;
}

/* Where the clothes of a person show skin, version 3 (soft: the same size as p) stays: skin by its color in the game's texture */
static bool keep_skin(uint8_t *p, const uint8_t *soft, const uint8_t *rgba, uint32_t w, uint32_t h)
{
    const size_t n = (size_t)w * h;
    float *skin = malloc(3 * n * sizeof *skin), *wide = skin + n;
    if (!skin) return false;
    for (size_t i = 0; i < n; i++) {
        const float r = rgba[4 * i], g = rgba[4 * i + 1] / fmaxf(r, 1), b = rgba[4 * i + 2] / fmaxf(r, 1);
        skin[i] = r > 76 && g > 0.52f && g < 0.87f && b > 0.38f && b < 0.88f && b < 1.12f * g;
    }
    soften(skin, wide, skin + 2 * n, w, h, 5.0f);
    for (uint32_t y = 0; y < 2 * h; y++) for (uint32_t x = 0; x < 2 * w; x++) {
        const float f = fminf(fmaxf(wide[(size_t)(y / 2) * w + x / 2] * 2.5f - 0.5f, 0), 1);
        const size_t i = 4 * ((size_t)y * 2 * w + x);
        for (size_t k = 0; f > 0 && k < 3; k++) p[i + k] = (uint8_t)((float)p[i + k] * (1 - f) + (float)soft[i + k] * f + 0.5f);
    }
    free(skin);
    return true;
}

/* ------------------------------------------------------------- files */
static CGColorSpaceRef colors(void)
{
    static CGColorSpaceRef c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    return c;
}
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
/* round: 1 for version 3, 2 for version 4, 3 for its second time. Files of earlier versions of the app are JPEG */
static NSString *folder(void)
{
    static NSString *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ f = gp_surface_folder(@"Sharper Textures"); });
    return f;
}
static NSURL *file_of(uint64_t hash, uint32_t w, uint32_t h, int round, NSString *type)
{
    return [NSURL fileURLWithPath:[folder() stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx-%ux%u-%d.%@", hash, w, h, round, type]]];
}
/* a file's picture: the third round's is four times the size of the game's texture, the others twice */
static uint8_t *made_before(uint64_t hash, uint32_t w, uint32_t h, int round)
{
    const uint32_t s = round == 3 ? 4 : 2;
    uint8_t *p = read_file(file_of(hash, w, h, round, @"heic"), s * w, s * h);
    return p ? p : read_file(file_of(hash, w, h, round, @"jpg"), s * w, s * h);
}
static bool there(uint64_t hash, uint32_t w, uint32_t h, int round, NSString *type) { return access(file_of(hash, w, h, round, type).fileSystemRepresentation, R_OK) == 0; }
/* The worse version goes once the better one is there; but the third round is made of the second, and gp_surface.m needs that too. HEIC
   takes about half the space of JPEG, and what it loses is far below what ASTC loses afterwards. */
static bool keep_file(uint64_t hash, uint32_t w, uint32_t h, int round, uint8_t *p)
{
    const uint32_t s = round == 3 ? 4 : 2;
    CGContextRef c = drawing(p, s * w, s * h);
    CGImageRef i = c ? CGBitmapContextCreateImage(c) : NULL;
    NSMutableData *d = [NSMutableData new];
    CGImageDestinationRef o = i ? CGImageDestinationCreateWithData((__bridge CFMutableDataRef)d, CFSTR("public.heic"), 1, NULL) : NULL;
    bool ok = false;
    if (o) {
        CGImageDestinationAddImage(o, i, (__bridge CFDictionaryRef)@{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.85 });
        ok = CGImageDestinationFinalize(o) && [d writeToURL:file_of(hash, w, h, round, @"heic") atomically:YES];
        CFRelease(o);
    }
    if (i) CGImageRelease(i);
    if (c) CGContextRelease(c);
    if (ok) {
        unlink(file_of(hash, w, h, round, @"jpg").fileSystemRepresentation);
        if (round == 2) for (NSString *type in @[@"heic", @"jpg"]) unlink(file_of(hash, w, h, 1, type).fileSystemRepresentation);
    }
    return ok;
}

/* ------------------------------------------------------------- the finished texture */
/* Each smaller level is the mean of four pixels, which takes most of the new detail away: from a few steps on, a wall would look as it did.
   So the smaller levels get some of its contrast back. Strong edges get little of it. The transparency stays. */
static void crisper(uint8_t *p, uint32_t w, uint32_t h, float much)
{
    if (w < 8 || h < 8) return;
    const size_t n = (size_t)w * h;
    float *l = malloc(3 * n * sizeof *l), *b = l + n;
    if (!l) return;
    for (size_t i = 0; i < n; i++) l[i] = 0.299f * p[4 * i] + 0.587f * p[4 * i + 1] + 0.114f * p[4 * i + 2];
    soften(l, b, l + 2 * n, w, h, 1.0f);
    for (size_t i = 0; i < n; i++) {
        const float d = much * (l[i] - b[i]), add = d / (1 + fabsf(d) / 20);
        for (size_t k = 0; k < 3; k++) { const float v = (float)p[4 * i + k] + add + 0.5f; p[4 * i + k] = v > 0 ? v < 255 ? (uint8_t)v : 255 : 0; }
    }
    free(l);
}
/* Walls, floors and objects are seen from some meters away, where only detail of several pixels is left. This makes it stand out: what
   differs from the surroundings of about two pixels, and of about eight, which are taken at half the size. Strong edges get little of it. */
static void bolder(uint8_t *p, uint32_t w, uint32_t h)
{
    if (w < 16 || h < 16) return;
    const size_t n = (size_t)w * h;
    const uint32_t hw = w / 2, hh = h / 2;
    const size_t half = (size_t)hw * hh;
    float *l = malloc((3 * n + 3 * half) * sizeof *l), *near = l + n, *small = l + 3 * n, *far = small + half;
    if (!l) return;
    for (size_t i = 0; i < n; i++) l[i] = 0.299f * p[4 * i] + 0.587f * p[4 * i + 1] + 0.114f * p[4 * i + 2];
    for (uint32_t y = 0; y < hh; y++) for (uint32_t x = 0; x < hw; x++) {
        const float *q = l + (size_t)2 * y * w + 2 * x;
        small[(size_t)y * hw + x] = 0.25f * (q[0] + q[1] + q[w] + q[w + 1]);
    }
    soften(l, near, l + 2 * n, w, h, 2.0f);
    soften(small, far, far + half, hw, hh, 4.0f);
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
        const uint32_t x0 = x / 2 % hw, y0 = y / 2 % hh, x1 = (x & 1 ? x0 + 1 : x0 + hw - 1) % hw, y1 = (y & 1 ? y0 + 1 : y0 + hh - 1) % hh;
        const float around = 0.5625f * far[(size_t)y0 * hw + x0] + 0.1875f * (far[(size_t)y0 * hw + x1] + far[(size_t)y1 * hw + x0]) + 0.0625f * far[(size_t)y1 * hw + x1];
        const size_t i = (size_t)y * w + x;
        /* cracks, stains and edges; what differs less than grain does stays as it is, or it would look like noise. Dark textures have less
           of everything: there the same difference counts for more */
        const float e = l[i] - near[i], f = l[i] - around, grain = 1.0f + around / 50;
        const float d = 0.8f * e * (e * e / (e * e + grain * grain)) + 0.6f * f * (f * f / (f * f + grain * grain)), add = d / (1 + fabsf(d) / 34);
        for (size_t k = 0; k < 3; k++) { const float v = (float)p[4 * i + k] + add + 0.5f; p[4 * i + k] = v > 0 ? v < 255 ? (uint8_t)v : 255 : 0; }
    }
    free(l);
}
static void put_alpha(uint8_t *p, uint32_t w, uint32_t h, const uint8_t *from)       /* from: the same size */
{
    for (size_t i = 0; i < (size_t)w * h; i++) p[4 * i + 3] = from[4 * i + 3];
}
/* p: s times (2 or 4) as wide and high as the game's texture; overwritten. The transparency of the first level is that of the game's
   between its pixels, and of the levels that the game has too its own. */
static id<MTLTexture> texture_from(uint8_t *p, uint32_t s, id<MTLTexture> game, const uint8_t *rgba, int kind)
{
    static const float back[2][4] = { { 0.55f, 0.3f, 0.3f, 0.3f }, { 0.8f, 0.5f, 0.4f, 0.3f } };
    const bool scene = kind != SURFACE_PERSON && kind != SURFACE_CLOTHED && kind != SURFACE_GUN && kind != SURFACE_ARMS;
    const uint32_t gw = (uint32_t)game.width, gh = (uint32_t)game.height, more = s == 4 ? 2 : 1;
    uint32_t w = s * gw, h = s * gh;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatASTC_4x4_LDR width:w height:h mipmapped:YES];
    d.storageMode = MTLStorageModeShared; d.usage = MTLTextureUsageShaderRead;
    d.mipmapLevelCount = MIN(d.mipmapLevelCount, game.mipmapLevelCount + more);
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    void *blocks = NULL;
    if (!t || posix_memalign(&blocks, 16, gp_astc_bytes(w, h))) return nil;
    if (scene) bolder(p, w, h);
    bool holes = false;
    for (size_t i = 0; !holes && i < (size_t)gw * gh; i++) holes = rgba[4 * i + 3] != 255;
    if (holes) for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
        const uint32_t px = 2 * x + 1 + 2 * s * gw - s, py = 2 * y + 1 + 2 * s * gh - s, x0 = px / (2 * s) % gw, y0 = py / (2 * s) % gh, x1 = (x0 + 1) % gw, y1 = (y0 + 1) % gh;
        const uint32_t fx = px % (2 * s), fy = py % (2 * s), all = 2 * s;
#define AT(x, y) rgba[4 * ((size_t)(y) * gw + (x)) + 3]
        p[4 * ((size_t)y * w + x) + 3] = (uint8_t)(((AT(x0, y0) * (all - fx) + AT(x1, y0) * fx) * (all - fy) + (AT(x0, y1) * (all - fx) + AT(x1, y1) * fx) * fy + all * all / 2) / (all * all));
#undef AT
    }
    for (uint32_t level = 0; ; level++) {
        if (holes && level >= more) {
            __attribute__((objc_precise_lifetime)) id<MTLBuffer> b = gp_surface_pixels(game, level - more);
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
        if (level < 4) crisper(p, w, h, back[scene][level]);
    }
}

/* ------------------------------------------------------------- what the renderer asks for */
/* The game loads the same picture into several textures as a level goes on: one sharper version for all of them, by the hash of its pixels. */
typedef struct { uint64_t hash; id<MTLTexture> tex, better; uint32_t users; bool resident; } picture;      /* better: waits for the renderer thread to take the place of tex */
typedef struct { uint32_t index, since; uint64_t hash; } answer;           /* hash 0: this texture stays as it is */
enum { PICTURES = 4096, ANSWERS = 16384 };
static picture *pictures;                                  /* all under the lock; users and resident: only the renderer thread */
static uint32_t npictures;
static answer *answers;
static uint32_t nanswers;
static size_t memory;
static atomic_uint kept;
static uint32_t waiting, made, refused, improving, improved;
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static atomic_bool news;
static dispatch_queue_t upscaler, improver, loader[4];    /* loader: what only has to be read, or a level would keep the game's textures for half a minute */
/* A texture that waits for a network. seen: the pixels of the screen that it covered lately */
@interface GPRedraw : NSObject { @public id<MTLTexture> t; id<MTLBuffer> pixels; uint32_t index, since, w, h; uint64_t hash; int kind, round; float seen; } @end      /* round: the number its file will have */
@implementation GPRedraw @end
static NSMutableArray<GPRedraw *> *first_round, *second_round;               /* under the lock */
/* under the lock: the one that improves most of the screen in a second; the oldest of several alike */
static GPRedraw *next_of(NSMutableArray<GPRedraw *> *round)
{
    GPRedraw *best = nil;
    float most = -1;
    for (GPRedraw *x in round) {
        const uint32_t k = x->round == 3 ? 2 : 1;
        const float tiles = (float)(((k * x->w + INNER - 1) / INNER) * ((k * x->h + INNER - 1) / INNER)), use = x->seen / tiles;
        if (use > most) { most = use; best = x; }
    }
    if (best) [round removeObjectIdenticalTo:best];
    return best;
}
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
        if (i < PICTURES) { pictures[i] = (picture){ hash, t, nil, 0, false }; memory += t.allocatedSize; if (i == npictures) npictures++; }
        else hash = 0;
    }
    if (nanswers < ANSWERS) answers[nanswers++] = (answer){ index, since, hash };
    const bool last = !--waiting;
    uint32_t held = 0;
    for (uint32_t i = 0; last && i < npictures; i++) held += pictures[i].tex != nil;
    const size_t bytes = memory;
    os_unfair_lock_unlock(&lock);
    atomic_store(&news, true);
    if (last) gp_log("sharper textures: %u made, %u from the cache; %u in memory (%zu of at most %zu MB), %u left as they are for lack of memory", made, atomic_load(&kept), held, bytes >> 20, allowed() >> 20, refused);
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
/* improver thread: the first round goes first; and a picture that has left the game meanwhile can wait until it is back */
static bool may_go_on(uint64_t hash)
{
    for (;;) {
        os_unfair_lock_lock(&lock);
        const bool wait = waiting != 0, wanted = place_of(hash) != PICTURES || wait;
        os_unfair_lock_unlock(&lock);
        if (!wanted || !wait) return wanted;
        usleep(50000);
    }
}
uint8_t *gp_upscale_finer(uint64_t hash, uint32_t w, uint32_t h) { return made_before(hash ? hash : 1, w, h, 2); }
static bool held(int kind) { return kind == SURFACE_GUN || kind == SURFACE_ARMS; }
static void improve(id<MTLTexture> t, uint32_t w, uint32_t h, uint64_t hash, int kind, float seen, int round);
/* the second or third round of a texture from its pixels; the caller frees it. The faint skin of clothes is made again if its file is gone */
static uint8_t *redraw_finer(network *first, network *net, const uint8_t *rgba, uint32_t w, uint32_t h, uint64_t hash, int kind, int round)
{
    uint8_t *q = NULL;
    if (round == 3) {
        uint8_t *half = made_before(hash, w, h, 2);
        q = half ? redraw(net, half, 2 * w, 2 * h, hash, 0.35f) : NULL;
        free(half);
    } else {
        uint8_t *soft = kind == SURFACE_CLOTHED ? made_before(hash, w, h, 1) : NULL;
        if (kind == SURFACE_CLOTHED && !soft) soft = redraw(first, rgba, w, h, hash, 0);
        if (kind != SURFACE_CLOTHED || soft) q = redraw(net, rgba, w, h, hash, 1);
        if (q && soft && !keep_skin(q, soft, rgba, w, h)) { free(q); q = NULL; }
        free(soft);
    }
    if (q) keep_file(hash, w, h, round, q);
    return q;
}
/* one of the second round, on the improver thread */
static void improve_next(void)
{
    for (;;) {                                             /* the first round goes first */
        os_unfair_lock_lock(&lock);
        const bool wait = waiting != 0;
        GPRedraw *x = wait ? nil : next_of(second_round);
        os_unfair_lock_unlock(&lock);
        if (wait) { usleep(50000); continue; }
        if (!x) return;
        const uint32_t w = x->w, h = x->h;
        const uint64_t hash = x->hash;
        /* read again: the pixels of all that wait would take much memory. The game may have changed them */
        __attribute__((objc_precise_lifetime)) id<MTLBuffer> pixels = may_go_on(hash) ? gp_surface_pixels(x->t, 0) : nil;
        const uint64_t now = pixels ? gp_surface_hash(pixels.contents, (size_t)w * h * 4, w, h) : 0;
        const bool same = pixels && (now ? now : 1) == hash;
        const uint32_t s = x->round == 3 ? 4 : 2;
        uint8_t *q = same ? made_before(hash, w, h, x->round) : NULL;       /* made since, if the picture left the game and came back */
        if (same && !q) q = redraw_finer(&quick, &detailed, pixels.contents, w, h, hash, x->kind, x->round);
        id<MTLTexture> n = q ? texture_from(q, s, x->t, pixels.contents, x->kind) : nil;
        free(q);
        os_unfair_lock_lock(&lock);
        const bool again = n && x->round == 2 && held(x->kind);
        const uint32_t i = place_of(hash), left = --improving, done = improved += n != nil;
        if (n && i != PICTURES) pictures[i].better = n;
        os_unfair_lock_unlock(&lock);
        atomic_store(&news, true);
        if (again) { gp_surface_finer(hash); improve(x->t, w, h, hash, x->kind, x->seen, 3); }
        if (n && (!left || done % 10 == 0)) gp_log("sharper textures: %u improved by PBRify 4, %u to go", done, left);
        return;
    }
}
static void improve(id<MTLTexture> t, uint32_t w, uint32_t h, uint64_t hash, int kind, float seen, int round)
{
    GPRedraw *x = [GPRedraw new];
    x->t = t; x->w = w; x->h = h; x->hash = hash; x->kind = kind; x->seen = seen; x->round = round;
    os_unfair_lock_lock(&lock);
    improving++;
    [second_round addObject:x];
    os_unfair_lock_unlock(&lock);
    dispatch_async(improver, ^{ @autoreleasepool { improve_next(); } });
}
/* one of the first round, on the upscaler thread */
static void redraw_next(void)
{
    os_unfair_lock_lock(&lock);
    GPRedraw *x = next_of(first_round);
    os_unfair_lock_unlock(&lock);
    if (!x || settled(x->t, x->index, x->since, x->hash)) return;
    __attribute__((objc_precise_lifetime)) id<MTLBuffer> pixels = x->pixels;
    const uint32_t w = x->w, h = x->h;
    uint8_t *q = redraw(&quick, pixels.contents, w, h, x->hash, 0);
    id<MTLTexture> n = nil;
    if (q) { keep_file(x->hash, w, h, 1, q); n = texture_from(q, 2, x->t, pixels.contents, x->kind); free(q); made++; }
    answer_with(x->index, x->since, n ? x->hash : 0, n);
    if (n && x->kind != SURFACE_PERSON) improve(x->t, w, h, x->hash, x->kind, x->seen, 2);
}
static void ask(id<MTLTexture> t, uint32_t index, uint32_t since)
{
    os_unfair_lock_lock(&lock);
    waiting++;
    os_unfair_lock_unlock(&lock);
    dispatch_async(loader[since % 4], ^{ @autoreleasepool {
        const uint32_t w = (uint32_t)t.width, h = (uint32_t)t.height;
        const int kind = gp_surface_colors(t);
        const bool drawn = held(kind) && w > 1024;             /* the player's own finer texture (port/blender) is sharp already */
        id<MTLBuffer> px = kind != SURFACE_OTHER && !drawn ? gp_surface_pixels(t, 0) : nil;
        if (!px) { answer_with(index, since, 0, nil); return; }
        const uint64_t x = gp_surface_hash(px.contents, (size_t)w * h * 4, w, h), hash = x ? x : 1;
        if (settled(t, index, since, hash)) return;
        const int most = kind == SURFACE_PERSON ? 1 : held(kind) ? 3 : 2;
        int round = most;
        uint8_t *p = NULL;
        while (round && !(p = made_before(hash, w, h, round))) round--;
        if (p) {
            kept++;
            id<MTLTexture> n = texture_from(p, round == 3 ? 4 : 2, t, px.contents, kind);
            free(p);
            answer_with(index, since, n ? hash : 0, n);
            if (n && round < most) improve(t, w, h, hash, kind, 0, round + 1);
            return;
        }
        if (w * h > LATER) { answer_with(index, since, 0, nil); return; }
        GPRedraw *r = [GPRedraw new];                        /* takes seconds: not in the way of what only has to be read */
        r->t = t; r->pixels = px; r->index = index; r->since = since; r->w = w; r->h = h; r->hash = hash; r->kind = kind;
        os_unfair_lock_lock(&lock);
        [first_round addObject:r];
        os_unfair_lock_unlock(&lock);
        dispatch_async(upscaler, ^{ @autoreleasepool { redraw_next(); } });
    } });
}

/* ------------------------------------------------------------- what fills the screen */
enum { COUNTS = 4096 };
static struct {
    id<MTLBuffer> pixels;                                  /* what the GPU counted, for each draw */
    uint32_t *texture, n;                                  /* the draw's texture (resource number) */
    bool now; uint32_t at;                                 /* this frame is counted; the frame that was, 0: none waits to be read */
    double next;
} count;
id<MTLBuffer> gp_upscale_counter(void) { return count.now ? count.pixels : nil; }
void gp_upscale_drawn(uint32_t index)
{
    gp_res *r = count.now ? gp_res_at(index) : NULL;
    const bool of_use = r && count.n < COUNTS && (r->fine == ASKED || r->fine >= PICTURE);
    [D.enc setVisibilityResultMode:of_use ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled offset:of_use ? 8 * count.n : 0];
    if (of_use) count.texture[count.n++] = index;
}
void gp_upscale_frame(void)
{
    const uint32_t frame = (uint32_t)D.frame_serial;
    if (count.now) { count.now = false; count.at = frame ? frame : 1; }
    if (count.at && frame - count.at > 8) {                  /* the GPU has finished it */
        const uint64_t *pixels = count.pixels.contents;
        os_unfair_lock_lock(&lock);
        float *of = calloc(npictures + 1, sizeof *of);
        for (GPRedraw *x in first_round) x->seen *= 0.9f;       /* what was seen before still counts, less and less */
        for (uint32_t i = 0; of && i < count.n; i++) {
            const gp_res *r = gp_res_at(count.texture[i]);
            if (r && r->fine >= PICTURE && r->fine - PICTURE < npictures) of[r->fine - PICTURE] += (float)pixels[i];
            else if (r && r->fine == ASKED) for (GPRedraw *x in first_round) if (x->index == count.texture[i]) { x->seen += 0.1f * (float)pixels[i]; break; }
        }
        for (GPRedraw *x in second_round) {
            const uint32_t i = place_of(x->hash);
            x->seen = 0.9f * x->seen + (of && i != PICTURES ? 0.1f * of[i] : 0);
        }
        os_unfair_lock_unlock(&lock);
        free(of);
        count.at = 0;
    }
    if (count.at || !upscaler || !gp_enh.textures || CACurrentMediaTime() < count.next) return;
    os_unfair_lock_lock(&lock);
    const bool of_use = first_round.count + second_round.count > 1;
    os_unfair_lock_unlock(&lock);
    if (!of_use) return;
    if (!count.pixels) {
        count.pixels = [gp_mtl newBufferWithLength:8 * COUNTS options:MTLResourceStorageModeShared];
        count.texture = calloc(COUNTS, sizeof *count.texture);
        if (!count.pixels || !count.texture) { count.next = INFINITY; return; }
        gp_residency_add(count.pixels);
    }
    memset(count.pixels.contents, 0, 8 * COUNTS);
    count.n = 0;
    count.now = true;
    count.next = CACurrentMediaTime() + 0.5;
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
    for (uint32_t i = 0; i < npictures; i++) if (pictures[i].better && pictures[i].resident) {
        picture *p = &pictures[i];
        memory += p->better.allocatedSize - p->tex.allocatedSize;
        gp_residency_add(p->better);
        gp_d3d9_release_texture_later(p->tex);
        p->tex = p->better;
        p->better = nil;
    }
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
static const char *playing_file(void) { return [folder() stringByAppendingPathComponent:@".playing"].fileSystemRepresentation; }
id<MTLTexture> gp_upscaled(gp_res *r, uint32_t index)
{
    if (atomic_exchange(&news, false)) take_answers();
    if (r->fine >= PICTURE) return pictures[r->fine - PICTURE].tex;
    if (r->fine == PLAIN || r->fine == ASKED) return r->tex;
    if (r->fine == FRESH) {
        const MTLPixelFormat f = r->tex.pixelFormat;
        const bool fits = r->kind == R_TEXTURE && r->width >= SMALLEST && r->height >= SMALLEST && r->width <= LARGEST && r->height <= LARGEST &&
            !(r->width & (r->width - 1)) && !(r->height & (r->height - 1)) &&
            (f == MTLPixelFormatBC1_RGBA || f == MTLPixelFormatBC2_RGBA || f == MTLPixelFormatBC3_RGBA || f == MTLPixelFormatBGRA8Unorm) && !(r->tex.usage & MTLTextureUsageRenderTarget);
        r->fine = fits ? SEEN : PLAIN;
        r->fine_since = (uint32_t)D.frame_serial;
    } else if ((uint32_t)D.frame_serial - r->fine_since > 8) {               /* its pixels have reached the GPU */
        static uint32_t number;
        if (!pictures) {
            pictures = (picture *)calloc(PICTURES, sizeof *pictures); answers = calloc(ANSWERS, sizeof *answers);
            first_round = [NSMutableArray new]; second_round = [NSMutableArray new];
            upscaler = dispatch_queue_create("upscaler", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
            for (int i = 0; i < 4; i++) loader[i] = dispatch_queue_create("textures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
            improver = dispatch_queue_create("improver", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        }
        if (!number) { const int fd = open(playing_file(), O_RDWR | O_CREAT | O_CLOEXEC, 0644); if (fd >= 0) flock(fd, LOCK_SH); }       /* held until the game ends */
        r->fine = ASKED;
        r->fine_since = ++number;
        ask(r->tex, index, number);
    }
    return r->tex;
}

/* ------------------------------------------------------------- all textures of the game at once */
/* This runs without the game, in a process of its own, for as long as it takes, and can be stopped at any time: what is finished is kept.
   The Neural Engine works all the time. The GPU, which is three times as fast for version 4, helps only while nobody uses the Mac: it
   would make everything else jerk. Both wait while the game is played, on battery, and when the Mac gets hot. */
enum { WAIT_NOT, WAIT_GAME, WAIT_POWER, WAIT_HEAT };
static os_unfair_lock asking = OS_UNFAIR_LOCK_INIT;
static double waited, reached;                             /* seconds spent waiting; the part of all work that is done, 0 to 1 */
static int must_wait(void)
{
    static double next, since;
    static int why, playing = -1;
    os_unfair_lock_lock(&asking);
    if (CACurrentMediaTime() >= next) {
        next = CACurrentMediaTime() + 1;
        if (playing < 0) playing = open(playing_file(), O_RDWR | O_CREAT | O_CLOEXEC, 0644);
        const bool game = playing >= 0 && flock(playing, LOCK_EX | LOCK_NB);
        if (!game && playing >= 0) flock(playing, LOCK_UN);
        CFTypeRef power = IOPSCopyPowerSourcesInfo();
        CFStringRef from = power ? IOPSGetProvidingPowerSourceType(power) : NULL;
        const bool battery = from && !CFEqual(from, CFSTR(kIOPMACPowerKey));
        if (power) CFRelease(power);
        const int before = why;
        why = game ? WAIT_GAME : battery ? WAIT_POWER : NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious ? WAIT_HEAT : WAIT_NOT;
        if (why && !before) since = CACurrentMediaTime();
        if (!why && before) waited += CACurrentMediaTime() - since;
        if (why && why != before) printf("PROGRESS %.4f %s\n", reached, why == WAIT_GAME ? "Waiting until you have played" : why == WAIT_POWER ? "Waiting for the power adapter" : "Waiting until your Mac has cooled down");
    }
    const int r = why;
    os_unfair_lock_unlock(&asking);
    return r;
}
static bool nobody_there(void)                             /* and nothing that keeps the screen on, such as a film or another game */
{
    static double next;                                    /* only the thread for the GPU */
    static bool away;
    if (CACurrentMediaTime() < next) return away;
    next = CACurrentMediaTime() + 1;
    CFDictionaryRef all = NULL;
    int awake = 0;
    if (IOPMCopyAssertionsStatus(&all) == kIOReturnSuccess && all) {
        for (NSString *k in @[(__bridge NSString *)kIOPMAssertionTypePreventUserIdleDisplaySleep, (__bridge NSString *)kIOPMAssertionTypeNoDisplaySleep]) awake += [((__bridge NSDictionary *)all)[k] intValue];
        CFRelease(all);
    }
    return away = !awake && CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGAnyInputEventType) > 120;
}
static bool engine_may(uint64_t hash) { (void)hash; while (must_wait()) sleep(1); return true; }
static bool gpu_may(uint64_t hash) { (void)hash; return !must_wait() && nobody_there(); }        /* false: the texture goes back into the queue */
static network engine3[3] = { NETWORK(3, MLComputeUnitsCPUAndNeuralEngine, engine_may), NETWORK(3, MLComputeUnitsCPUAndNeuralEngine, engine_may), NETWORK(3, MLComputeUnitsCPUAndNeuralEngine, engine_may) },
    engine4 = NETWORK(4, MLComputeUnitsCPUAndNeuralEngine, engine_may), gpu3 = NETWORK(3, MLComputeUnitsCPUAndGPU, gpu_may), gpu4 = NETWORK(4, MLComputeUnitsCPUAndGPU, gpu_may);

@interface GPWork : NSObject { @public GPTextureFile *file; uint32_t w, h; uint64_t hash; int kind; } @end
@implementation GPWork @end
static uint32_t tiles_of(const GPWork *x, int round) { const uint32_t k = round == 3 ? 2 : 1; return ((k * x->w + INNER - 1) / INNER) * ((k * x->h + INNER - 1) / INNER); }
static int most_of(int kind) { return kind == SURFACE_PERSON ? 1 : held(kind) ? 3 : 2; }
static uint32_t failed;
static bool do_work(GPWork *x, int round, network *first, network *second)
{
    __attribute__((objc_precise_lifetime)) id<MTLBuffer> px = gp_surface_pixels(gp_surface_load(x->file), 0);
    if (!px) return false;
    uint8_t *q = round == 1 ? redraw(first, px.contents, x->w, x->h, x->hash, 0) : redraw_finer(first, second, px.contents, x->w, x->h, x->hash, x->kind, round);
    if (q && round == 1) keep_file(x->hash, x->w, x->h, 1, q);
    free(q);
    return q && there(x->hash, x->w, x->h, round, @"heic");
}
/* the textures of one round; done and all: of the whole library, for the words */
static void do_round(NSMutableArray<GPWork *> *todo, int round, NSString *words, uint32_t done, uint32_t all, double from, double to)
{
    __block uint32_t busy = 0, finished = done;
    __block uint64_t tiles = 0, total = 0;
    os_unfair_lock_lock(&asking);
    const double begun = CACurrentMediaTime() - waited;
    os_unfair_lock_unlock(&asking);
    for (GPWork *x in todo) total += tiles_of(x, round);
    if (!total) return;
    const size_t engines = round == 1 ? 3 : 1;             /* three share the Neural Engine well, as the processor has work in between; version 4 has none */
    dispatch_apply(engines + 1, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t k) {
        const bool gpu = k == engines;
        for (;;) @autoreleasepool {
            const int wait = must_wait();
            if (wait || (gpu && !gpu_may(0))) {
                os_unfair_lock_lock(&lock);
                const bool over = !todo.count && !busy;
                os_unfair_lock_unlock(&lock);
                if (over) return;
                sleep(1);
                continue;
            }
            os_unfair_lock_lock(&lock);
            GPWork *x = todo.firstObject;
            if (x) { [todo removeObjectAtIndex:0]; busy++; }
            const bool over = !x && !busy;
            os_unfair_lock_unlock(&lock);
            if (over) return;
            if (!x) { usleep(200000); continue; }           /* the GPU may have to give one back */
            const bool ok = do_work(x, round, gpu ? &gpu3 : &engine3[k], gpu ? &gpu4 : &engine4), again = !ok && gpu && !gpu_may(0);
            os_unfair_lock_lock(&lock);
            busy--;
            if (again) [todo insertObject:x atIndex:0];
            else { tiles += tiles_of(x, round); if (ok) finished++; else failed++; }
            const double part = (double)tiles / (double)total;
            const uint32_t n = finished;
            os_unfair_lock_unlock(&lock);
            if (again) continue;
            if (!ok) gp_log("sharper textures: %s failed", x->file->name.UTF8String);
            os_unfair_lock_lock(&asking);
            const double left = (CACurrentMediaTime() - waited - begun) / part * (1 - part) / 60;
            reached = from + (to - from) * part;
            os_unfair_lock_unlock(&asking);
            char time[64] = "";
            if (part > 0.01 && left >= 1) { if (left < 90) snprintf(time, sizeof time, " · about %.0f minutes left", ceil(left)); else snprintf(time, sizeof time, " · about %.0f hours left", left / 60); }
            printf("PROGRESS %.4f %s: %u of %u%s\n", from + (to - from) * part, words.UTF8String, n, all, time);
        }
    });
}
int gp_upscale_all(bool only_count)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    const int fd = open([folder() stringByAppendingPathComponent:@".working"].fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
    if (fd < 0 || flock(fd, LOCK_EX | LOCK_NB)) { printf("The textures are being sharpened already.\n"); return 2; }
    gp_mtl = MTLCreateSystemDefaultDevice();
    printf("PROGRESS 0 Reading the game's textures\n");
    NSArray<GPTextureFile *> *files = gp_surface_library();
    if (!files.count) { printf("There are no textures in the game folder.\n"); return 1; }
    id<NSObject> awake = only_count ? nil : [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityIdleSystemSleepDisabled reason:@"Sharpening the game's textures"];
    /* the same picture under several names counts once. Files of earlier versions of the app get smaller on the way */
    NSMutableDictionary<NSNumber *, GPWork *> *pictures_of = [NSMutableDictionary new];
    uint32_t other = 0;
    for (GPTextureFile *f in files) @autoreleasepool {
        id<MTLTexture> t = gp_surface_load(f);
        const uint32_t w = (uint32_t)t.width, h = (uint32_t)t.height;
        const bool fits = t && w >= SMALLEST && h >= SMALLEST && w <= LARGEST && h <= LARGEST && !(w & (w - 1)) && !(h & (h - 1));
        __attribute__((objc_precise_lifetime)) id<MTLBuffer> px = fits ? gp_surface_pixels(t, 0) : nil;
        if (!px) { other++; printf("LEFT %s %ux%u\n", f->name.UTF8String, w, h); continue; }
        const uint64_t hash = gp_surface_hash(px.contents, (size_t)w * h * 4, w, h);
        GPWork *x = pictures_of[@(hash ? hash : 1)];
        if (x) { x->kind = MAX(x->kind, f->kind); continue; }
        x = [GPWork new];
        x->file = f; x->w = w; x->h = h; x->hash = hash ? hash : 1; x->kind = f->kind;
        pictures_of[@(x->hash)] = x;
    }
    /* small ones first: most textures in the least time */
    NSArray<GPWork *> *all = [pictures_of.allValues sortedArrayUsingComparator:^NSComparisonResult(GPWork *a, GPWork *b) {
        const uint32_t x = a->w * a->h, y = b->w * b->h;
        return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : [a->file->name compare:b->file->name];
    }];
    if (!only_count) dispatch_apply(all.count, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) { @autoreleasepool {
        GPWork *x = all[i];
        for (int r = 3; r; r--) if (there(x->hash, x->w, x->h, r, @"jpg") && !there(x->hash, x->w, x->h, r, @"heic") && (r > 1 || !there(x->hash, x->w, x->h, 2, @"heic"))) {
            uint8_t *p = made_before(x->hash, x->w, x->h, r);
            if (p) keep_file(x->hash, x->w, x->h, r, p);
            free(p);
        }
    } });
    NSMutableArray<GPWork *> *todo[4] = { nil, [NSMutableArray new], [NSMutableArray new], [NSMutableArray new] };
    uint32_t could[4] = {0};
    for (GPWork *x in all) {
        bool has[4];
        for (int r = 1; r < 4; r++) has[r] = there(x->hash, x->w, x->h, r, @"heic") || there(x->hash, x->w, x->h, r, @"jpg");
        if (only_count) printf("TEXTURE %016llx %ux%u kind %d best %d of %d %s\n", x->hash, x->w, x->h, x->kind, has[3] ? 3 : has[2] ? 2 : has[1], most_of(x->kind), x->file->name.UTF8String);
        could[1]++;
        if (!has[1] && !has[2]) [todo[1] addObject:x];
        for (int r = 2; r <= most_of(x->kind); r++) { could[r]++; if (!has[r]) [todo[r] addObject:x]; }
    }
    printf("TOTAL %u textures: %lu sharper; %u can get the finer detail: %lu have it; %u at four times the size: %lu are; %u left as they are\n", could[1], could[1] - todo[1].count, could[2], could[2] - todo[2].count, could[3], could[3] - todo[3].count, other);
    if (only_count) return 0;
    double cost[4] = {0}, sum = 0, at = 0;
    for (int r = 1; r < 4; r++) { for (GPWork *x in todo[r]) cost[r] += tiles_of(x, r) * (r == 1 ? 1 : 10); sum += cost[r]; }
    for (int r = 1; r < 4; r++) if (cost[r] > 0) {
        do_round(todo[r], r, r == 1 ? @"Sharpening textures" : r == 2 ? @"Adding fine detail" : @"Weapons and gloves", could[r] - (uint32_t)todo[r].count, could[r], at / sum, (at + cost[r]) / sum);
        at += cost[r];
    }
    printf("PROGRESS 1 %u textures are sharp\n", could[1] - failed);
    if (awake) [NSProcessInfo.processInfo endActivity:awake];
    return failed != 0;
}
