/* What the surfaces of the game are made of, for the physically based light (gp_enhance.m).
   Type: each of the game's material files has a number for what bullets hit, such as metal, wood or flesh, but the engine does not hand
   it to the renderer. So the material files are read here, from the player's game folder, and a texture is recognized by one of its
   small mip levels.
   Normal maps: hundreds of materials name the engine's blank normal map, and many others have only coarse relief. A small network,
   PBRify by Kim2091 (third_party/PBRify), makes relief from the material's color texture on the player's own Mac: once per texture, on
   a low-priority thread, a tile at a time so that the game keeps its frames. The relief of the game's own map stays on top of it. The
   network's results are kept in the caches folder, under a hash of the texture's pixels. The game's people keep their own relief, but
   the weapon and the arms before the camera get finer one as well, from their sharper color texture (gp_upscale.m) once it is there.
   The material files say nothing about the weapons: they are taken for metal, and gp_sm.c tells its bare parts by the maps. */
#import <Metal/Metal.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#include <os/lock.h>
#include "gp_surface.h"
#include "gp_upscale.h"
#include "gp_d3d9_state.h"
#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wc23-extensions"          /* #embed */
static const _Alignas(16) uint8_t weights[] = {
#embed "../third_party/PBRify/normal.bin"
};
enum { CH = 48, INNER = 128, EDGE = 24, TILE = INNER + 2 * EDGE,      /* EDGE: as far as a pixel of the result sees */
       LARGEST = 2048, SMALLEST = 32, VERSION = 1 };

/* ------------------------------------------------------------- the network (worker thread) */
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> reader;
static MPSGraph *graph;
static MPSGraphTensor *net_in, *net_out;
static id<MTLBuffer> tile_in;
static const uint8_t *next_weight;

static MPSGraphTensor *constant(NSArray<NSNumber *> *shape)
{
    NSUInteger n = 2;
    for (NSNumber *x in shape) n *= x.unsignedIntegerValue;
    NSData *d = [NSData dataWithBytesNoCopy:(void *)next_weight length:n freeWhenDone:NO];
    next_weight += n;
    return [graph constantWithData:d shape:shape dataType:MPSDataTypeFloat16];
}
static MPSGraphTensor *conv(MPSGraphTensor *x, int from, int to, int size)
{
    const NSUInteger pad = (NSUInteger)size / 2;
    MPSGraphConvolution2DOpDescriptor *d = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:1 strideInY:1 dilationRateInX:1 dilationRateInY:1 groups:1
        paddingLeft:pad paddingRight:pad paddingTop:pad paddingBottom:pad paddingStyle:MPSGraphPaddingStyleExplicit
        dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
    MPSGraphTensor *w = constant(@[@(to), @(from), @(size), @(size)]), *b = constant(@[@1, @(to), @1, @1]);
    return [graph additionWithPrimaryTensor:[graph convolution2DWithSourceTensor:x weightsTensor:w descriptor:d name:nil] secondaryTensor:b name:nil];
}
static MPSGraphTensor *silu(MPSGraphTensor *x)
{
    return [graph multiplicationWithPrimaryTensor:x secondaryTensor:[graph sigmoidWithTensor:x name:nil] name:nil];
}
static void make_reader_once(void)
{
    NSError *e = nil;
    id<MTLLibrary> lib = [gp_mtl newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void rd(texture2d<float> t [[texture(0)]], device uchar4 *o [[buffer(0)]], constant uint &l [[buffer(1)]], uint2 p [[thread_position_in_grid]])\n"
        "{ o[p.y * t.get_width(l) + p.x] = uchar4(saturate(t.read(p, l)) * 255.0f + 0.5f); }\n" options:nil error:&e];
    reader = lib ? [gp_mtl newComputePipelineStateWithFunction:[lib newFunctionWithName:@"rd"] error:&e] : nil;
    queue = [gp_mtl newCommandQueue];
    if (!reader || !queue) gp_log("surfaces: not available: %s", e.localizedDescription.UTF8String);
}
static bool make_reader(void)                              /* several threads load textures */
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ make_reader_once(); });
    return reader && queue;
}
static bool make_network(void)
{
    static bool tried;
    if (tried) return net_out != nil;
    tried = true;
    if (!make_reader()) return false;
    tile_in = [gp_mtl newBufferWithLength:TILE * TILE * 3 * 2 options:MTLResourceStorageModeShared];
    if (!tile_in) return false;
    graph = [MPSGraph new];
    next_weight = weights;
    net_in = [graph placeholderWithShape:@[@1, @3, @(TILE), @(TILE)] dataType:MPSDataTypeFloat16 name:nil];
    MPSGraphTensor *half = [graph constantWithScalar:0.5 dataType:MPSDataTypeFloat16];
    MPSGraphTensor *first = conv(net_in, 3, CH, 3), *x = first, *early = nil, *late = nil;
    for (int i = 0; i < 6; i++) {
        late = silu(conv(x, CH, CH, 3));
        MPSGraphTensor *y = conv(silu(conv(late, CH, CH, 3)), CH, CH, 3);
        MPSGraphTensor *attention = [graph subtractionWithPrimaryTensor:[graph sigmoidWithTensor:y name:nil] secondaryTensor:half name:nil];
        x = [graph multiplicationWithPrimaryTensor:[graph additionWithPrimaryTensor:y secondaryTensor:x name:nil] secondaryTensor:attention name:nil];
        if (!i) early = x;
    }
    x = conv(x, CH, CH, 3);
    x = conv([graph concatTensors:@[first, x, early, late] dimension:1 name:nil], 4 * CH, CH, 1);
    net_out = conv(x, CH, 3, 3);
    if (next_weight != weights + sizeof weights) gp_fatal("the normal map network does not match its weights");
    return true;
}

/* a texture's pixels, RGBA8 */
id<MTLBuffer> gp_surface_pixels(id<MTLTexture> t, uint32_t level)
{
    const NSUInteger w = MAX(t.width >> level, 1u), h = MAX(t.height >> level, 1u);
    id<MTLBuffer> b = [gp_mtl newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    if (!b || !e) return nil;
    [e setComputePipelineState:reader];
    [e setTexture:t atIndex:0];
    [e setBuffer:b offset:0 atIndex:0];
    [e setBytes:&level length:4 atIndex:1];
    [e dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    return c.status == MTLCommandBufferStatusCompleted ? b : nil;
}

/* xy of the normals of the network, two bytes per pixel */
static bool run_network(const uint8_t *rgba, uint32_t w, uint32_t h, uint8_t *xy)
{
    __fp16 *out = malloc(TILE * TILE * 3 * 2);
    bool ok = true;
    for (uint32_t ty = 0; ok && ty < h; ty += INNER) for (uint32_t tx = 0; ok && tx < w; tx += INNER) @autoreleasepool {
        __fp16 *in = tile_in.contents;
        for (uint32_t y = 0; y < TILE; y++) for (uint32_t x = 0; x < TILE; x++) {   /* the texture repeats beyond its edges */
            const uint8_t *p = rgba + 4 * (size_t)((ty + y + h * EDGE - EDGE) % h * w + (tx + x + w * EDGE - EDGE) % w);
            for (uint32_t k = 0; k < 3; k++) in[(k * TILE + y) * TILE + x] = p[k] / 255.0f;
        }
        MPSGraphTensorData *feed = [[MPSGraphTensorData alloc] initWithMTLBuffer:tile_in shape:net_in.shape dataType:MPSDataTypeFloat16];
        MPSGraphTensorData *r = [graph runWithMTLCommandQueue:queue feeds:@{ net_in: feed } targetTensors:@[net_out] targetOperations:nil][net_out];
        if (!r) { ok = false; break; }
        [r.mpsndarray readBytes:out strideBytes:NULL];
        for (uint32_t y = 0; y < INNER && ty + y < h; y++) for (uint32_t x = 0; x < INNER && tx + x < w; x++)
            for (uint32_t k = 0; k < 2; k++) {
                const float v = out[(k * TILE + y + EDGE) * TILE + x + EDGE] * 255.0f + 0.5f;
                xy[2 * ((size_t)(ty + y) * w + tx + x) + k] = v > 0 ? v < 255 ? (uint8_t)v : 255 : 0;       /* NaN: 0 */
            }
        usleep(4000);
    }
    free(out);
    return ok;
}

/* ------------------------------------------------------------- the game's material files (worker thread) */
static struct type_of { uint64_t hash; int type; } *types;     /* sorted by hash */
static size_t ntypes;
static struct color_of { uint64_t hash; int kind; bool bare; } *colors;   /* the color textures of all materials but those of effects; sorted, people first */
static size_t ncolors;
uint64_t gp_surface_hash(const void *data, size_t n, uint32_t w, uint32_t h)
{
    uint64_t x = 0xcbf29ce484222325ull ^ ((uint64_t)w << 32 | h);
    const uint8_t *p = data;
    uint64_t v;
    for (; n >= 8; p += 8, n -= 8) { memcpy(&v, p, 8); x = (x ^ v) * 0x100000001b3ull; x ^= x >> 32; }
    for (; n; p++, n--) x = (x ^ *p) * 0x100000001b3ull;
    return x ^ x >> 29;
}
static int by_hash(const void *a, const void *b)
{
    const uint64_t x = ((const struct type_of *)a)->hash, y = ((const struct type_of *)b)->hash;
    return x < y ? -1 : x > y;
}
static int by_value(const void *a, const void *b)
{
    const uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return x < y ? -1 : x > y;
}
static int by_color(const void *a, const void *b)
{
    const struct color_of *x = a, *y = b;
    return x->hash != y->hash ? by_value(&x->hash, &y->hash) : y->kind - x->kind;
}
/* bytes of a mip level in a format with blocks of `block` bytes for 4x4 pixels, or 4 bytes per pixel (block 0) */
static size_t level_bytes(uint32_t w, uint32_t h, uint32_t block) { return block ? (size_t)((w + 3) / 4) * ((h + 3) / 4) * block : (size_t)w * h * 4; }
/* the hash of the first level of at most 16 pixels in a .dds file, or of its last one if all are larger; 0: none */
static uint64_t dds_hash(int fd, uint64_t at, uint64_t size)
{
    uint32_t d[32];
    if (size < 128 || pread(fd, d, 128, (off_t)at) != 128 || memcmp(d, "DDS ", 4)) return 0;
    uint32_t h = d[3], w = d[4], levels = d[7] ? d[7] : 1;
    const uint32_t block = !(d[20] & 4) ? 0 : !memcmp(&d[21], "DXT1", 4) ? 8 : 16;
    if (!w || !h || w > 8192 || h > 8192 || ((d[20] & 4) ? memcmp(&d[21], "DXT", 3) != 0 : d[22] != 32)) return 0;
    uint64_t o = 128;
    for (; (w > 16 || h > 16) && --levels; w = w > 1 ? w / 2 : 1, h = h > 1 ? h / 2 : 1) o += level_bytes(w, h, block);
    const size_t n = level_bytes(w, h, block);
    uint8_t *px = o + n <= size ? malloc(n) : NULL;
    const uint64_t x = px && pread(fd, px, n, (off_t)(at + o)) == (ssize_t)n ? gp_surface_hash(px, n, w, h) : 0;
    free(px);
    return x;
}
/* the color texture and the type a material file names. glow: the texture of what shines by itself, such as signs and screens;
   solid: a surface, which takes light, and no smoke, fire or flash */
static NSString *read_material(const uint8_t *d, size_t n, int *type, NSString **glow, bool *solid)
{
    NSString *color = nil;
    size_t o = 8;
#define NEED(k) if (n - o < (size_t)(k)) return nil
    uint16_t len; uint32_t count, kind;
    NEED(2); memcpy(&len, d + o, 2); o += 2; NEED(len + 4u);
    *solid = memmem(d + o, len, "\\solid\\", 7) || memmem(d + o, len, "\\Solid\\", 7);
    o += len;
    memcpy(&count, d + o, 4); o += 4;
    for (uint32_t i = 0; i < count; i++) {
        NEED(6); memcpy(&kind, d + o, 4); memcpy(&len, d + o + 4, 2); o += 6; NEED(len);
        const uint8_t *name = d + o;
        const uint16_t nl = len;
        o += len;
        size_t value = kind == 1 ? 2 : kind == 2 ? 12 : kind == 3 ? 16 : 4;
        NEED(value);
        if (kind == 1) { memcpy(&len, d + o, 2); o += 2; value = len; NEED(value); }
        if (kind == 1 && nl == 11 && !memcmp(name, "tDiffuseMap", 11))
            color = [[[NSString alloc] initWithBytes:d + o length:value encoding:NSISOLatin1StringEncoding] lowercaseString];
        if (kind == 1 && nl == 12 && !memcmp(name, "tEmissiveMap", 12))
            *glow = [[[NSString alloc] initWithBytes:d + o length:value encoding:NSISOLatin1StringEncoding] lowercaseString];
        if (kind == 4 && nl == 12 && !memcmp(name, "SurfaceFlags", 12)) memcpy(type, d + o, 4);
        o += value;
    }
#undef NEED
    return color;
}
typedef struct { uint32_t name; uint32_t at[2], packed[2], size[2]; uint32_t compression; } arch_file;       /* of a .Arch00 archive */
typedef struct { uint32_t name, sub, next, files; } arch_dir;
_Static_assert(sizeof(arch_file) == 32 && sizeof(arch_dir) == 16, "differs from the archive's layout");
/* Which pictures are worth a sharper version. Of the effects: what lies on surfaces, such as bullet holes and blood, and cracked glass;
   smoke, fire and flashes are meant to be soft. Of the menus: the paintings, but not the one to set the brightness with. */
static bool effect_of_use(NSString *c, bool solid) { return solid || [c hasPrefix:@"fx\\blood\\"] || [c containsString:@"glass_shatter"]; }
static bool painting(NSString *n) { return [n hasPrefix:@"interface\\menu\\art\\"] && ![n hasSuffix:@"calibration.dds"]; }
static NSMutableSet<NSString *> *glows;                     /* textures of what shines */
static NSMutableDictionary<NSString *, GPTextureFile *> *places;       /* where each texture's file is; only for gp_surface_library() */
@implementation GPTextureFile @end
static void read_archive(NSString *path, NSMutableDictionary<NSString *, NSNumber *> *materials, NSMutableDictionary<NSString *, NSNumber *> *textures, NSMutableSet<NSString *> *named)
{
    const int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return;
    uint32_t h[12];
    if (pread(fd, h, 48, 0) == 48 && !memcmp(h, "LTAR", 4) && h[2] < 64u << 20 && h[3] < 1u << 20 && h[4] < 1u << 20) {
        const size_t files = 48 + (size_t)h[2], dirs = files + (size_t)h[4] * 32, end = dirs + (size_t)h[3] * 16;
        uint8_t *m = malloc(end + 1);
        if (m && pread(fd, m, end, 0) == (ssize_t)end) {
            const char *names = (const char *)m + 48;
            m[files - 1] = 0;
            uint32_t k = 0;
            for (uint32_t i = 0; i < h[3]; i++) {
                arch_dir d;
                memcpy(&d, m + dirs + 16 * (size_t)i, 16);
                for (uint32_t j = 0; j < d.files && k < h[4]; j++, k++) @autoreleasepool {
                    arch_file f;
                    memcpy(&f, m + files + 32 * (size_t)k, 32);
                    if (f.name >= h[2] || d.name >= h[2] || f.compression) continue;
                    const char *dot = strrchr(names + f.name, '.');
                    const bool mat = dot && !strcasecmp(dot, ".mat00");
                    if (!mat && !(dot && !strcasecmp(dot, ".dds"))) continue;
                    uint64_t at, size;
                    memcpy(&at, f.at, 8); memcpy(&size, f.size, 8);
                    if (!mat) {
                        NSString *n = [[NSString stringWithFormat:@"%s%s%s", names + d.name, names[d.name] ? "\\" : "", names + f.name] lowercaseString];
                        const uint64_t x = dds_hash(fd, at, size);
                        if (x) textures[n] = @(x);
                        if (x && painting(n)) [named addObject:n];
                        if (x && places) {
                            GPTextureFile *g = [GPTextureFile new];
                            g->name = n; g->archive = path; g->at = at; g->size = size;
                            places[n] = g;
                        }
                        continue;
                    }
                    if (size < 14 || size > 65536) continue;
                    uint8_t b[65536];
                    int type = 0;
                    bool solid = false;
                    NSString *glow = nil, *color = pread(fd, b, size, (off_t)at) == (ssize_t)size && !memcmp(b, "LTMI", 4) ? read_material(b, size, &type, &glow, &solid) : nil;
                    if (color && (![color hasPrefix:@"fx\\"] || effect_of_use(color, solid))) [named addObject:color];
                    if (glow && ![glow hasPrefix:@"fx\\"]) [glows addObject:glow];
                    if (!color || !type) continue;
                    NSNumber *before = materials[color];
                    materials[color] = before && before.intValue != type ? @(-1) : @(type);       /* -1: materials disagree */
                }
            }
        }
        free(m);
    }
    close(fd);
}
/* the color textures of people: faces and hands, or their clothes and gear */
static int kind_of(NSString *c)
{
    if ([c hasPrefix:@"guns\\skins_pv\\"]) return SURFACE_GUN;      /* soldiers hold the same ones: gp_enhance.m tells whose it is */
    if ([c isEqualToString:@"chars\\skins\\player_new_d.dds"]) return SURFACE_ARMS;
    if (![c hasPrefix:@"chars\\"]) return SURFACE_THING;
    NSString *name = c.lastPathComponent;
    for (NSString *part in [c componentsSeparatedByString:@"\\"]) name = part;
    for (NSString *helmet in @[@"heavyarmorhead", @"player_head"]) if ([name hasPrefix:helmet]) return SURFACE_THING;
    if ([name hasPrefix:@"deadhostage_"]) return SURFACE_CLOTHED;
    for (NSString *skin in @[@"head", @"face", @"hand", @"hair", @"alma", @"driver", @"jackowski", @"scientist_d", @"spectral"]) if ([name containsString:skin]) return SURFACE_PERSON;
    return SURFACE_CLOTHED;
}
/* and those of clothes that show some skin as well */
static bool bare(NSString *c)
{
    static NSString *const with[] = { @"alice_bod_", @"malebystander_", @"corpse_1_body_", @"deadhostage_d", @"deltaforce", @"harlan_d", @"ianhives_", @"krige_", @"moody_body_",
                                      @"nortonmapes_torso_", @"rowdy_field_", @"rowdy_office_" };
    if (kind_of(c) == SURFACE_CLOTHED) for (size_t i = 0; i < sizeof with / sizeof *with; i++) if ([c containsString:with[i]]) return true;
    return false;
}
static void read_types_once(void)
{
    NSMutableDictionary *materials = [NSMutableDictionary new], *textures = [NSMutableDictionary new];
    NSMutableSet<NSString *> *named = [NSMutableSet new];
    glows = [NSMutableSet new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [fm stringWithFileSystemRepresentation:gp_game_dir length:strlen(gp_game_dir)];
    /* An expansion lies in a folder of the game's and uses the game's archives as well. The game itself does not read those of the
       expansions, which have other textures under the same names. */
    const bool expansion = [root.lastPathComponent.uppercaseString hasPrefix:@"FEARXP"];
    for (NSString *dir in expansion ? @[root.stringByDeletingLastPathComponent, root] : @[root])
        for (NSString *f in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)])
            if ([f.pathExtension caseInsensitiveCompare:@"Arch00"] == NSOrderedSame) read_archive([dir stringByAppendingPathComponent:f], materials, textures, named);
    if (*gp_files_models_used()) read_archive(@(gp_files_models_used()), materials, textures, named);        /* last, as in the engine: it replaces the game's */
    [glows minusSet:named];
    colors = calloc(named.count + glows.count + 1, sizeof *colors);
    for (NSString *c in named) if (textures[c]) colors[ncolors++] = (struct color_of){ [textures[c] unsignedLongLongValue], kind_of(c), bare(c) };
    for (NSString *c in glows) if (textures[c]) colors[ncolors++] = (struct color_of){ [textures[c] unsignedLongLongValue], SURFACE_THING };
    if (places) {
        for (NSString *c in places) places[c]->kind = [named containsObject:c] ? kind_of(c) : [glows containsObject:c] ? SURFACE_THING : SURFACE_OTHER;
        for (NSMutableSet *all in @[named, glows]) for (NSString *c in all) if (!textures[c] && [c hasSuffix:@".dds"]) gp_log("textures: %s is not in the archives, or not of a known kind", c.UTF8String);
    }
    qsort(colors, ncolors, sizeof *colors, by_color);
    size_t kept = 0;                                       /* the same picture twice: once, of a person if one of them is */
    for (size_t i = 0; i < ncolors; i++) if (!kept || colors[kept - 1].hash != colors[i].hash) colors[kept++] = colors[i];
    ncolors = kept;
    types = calloc(materials.count + 1, sizeof *types);
    for (NSString *c in materials) if (textures[c]) types[ntypes++] = (struct type_of){ [textures[c] unsignedLongLongValue], [materials[c] intValue] };
    qsort(types, ntypes, sizeof *types, by_hash);
    size_t n = 0;                                          /* textures that look the same: the type they agree on */
    for (size_t i = 0; i < ntypes; i++)
        if (n && types[n - 1].hash == types[i].hash) { if (types[n - 1].type != types[i].type) types[n - 1].type = -1; }
        else types[n++] = types[i];
    ntypes = n;
    gp_log("surfaces: the types of %zu color textures are known", ntypes);
}
static void read_types(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ read_types_once(); });
}
/* what dds_hash() says about a texture of the game; 0: none */
static uint64_t small_hash(id<MTLTexture> t)
{
    const MTLPixelFormat f = t.pixelFormat;
    const uint32_t block = f == MTLPixelFormatBC1_RGBA ? 8 : f == MTLPixelFormatBC2_RGBA || f == MTLPixelFormatBC3_RGBA ? 16 : 0;
    if (!block && f != MTLPixelFormatBGRA8Unorm) return 0;
    uint32_t w = (uint32_t)t.width, h = (uint32_t)t.height, level = 0;
    for (; (w > 16 || h > 16) && level + 1 < t.mipmapLevelCount; level++) { w = w > 1 ? w / 2 : 1; h = h > 1 ? h / 2 : 1; }
    const size_t n = level_bytes(w, h, block);
    __attribute__((objc_precise_lifetime)) id<MTLBuffer> b = [gp_mtl newBufferWithLength:n options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    if (!b || !e) return 0;
    [e copyFromTexture:t sourceSlice:0 sourceLevel:level sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
              toBuffer:b destinationOffset:0 destinationBytesPerRow:level_bytes(w, 1, block) destinationBytesPerImage:n];
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    return gp_surface_hash(b.contents, n, w, h);
}
static int type_of(id<MTLTexture> t)
{
    const struct type_of key = { .hash = small_hash(t) }, *found = ntypes && key.hash ? bsearch(&key, types, ntypes, sizeof *types, by_hash) : NULL;
    return found && found->type > 0 ? found->type : 0;
}
int gp_surface_colors(id<MTLTexture> t)
{
    if (!make_reader()) return SURFACE_OTHER;
    read_types();
    const uint64_t x = small_hash(t);
    const struct color_of *found = x && ncolors ? bsearch(&x, colors, ncolors, sizeof *colors, by_value) : NULL;
    return found ? found->kind : SURFACE_OTHER;
}

static bool shows_skin(id<MTLTexture> t)                      /* after gp_surface_colors() */
{
    const uint64_t x = small_hash(t);
    const struct color_of *found = x && ncolors ? bsearch(&x, colors, ncolors, sizeof *colors, by_value) : NULL;
    return found && found->bare;
}

NSArray<GPTextureFile *> *gp_surface_library(void)
{
    if (!make_reader()) return nil;
    places = [NSMutableDictionary new];
    read_types();
    NSMutableArray<GPTextureFile *> *all = [NSMutableArray new];
    for (NSString *c in [places.allKeys sortedArrayUsingSelector:@selector(compare:)]) if (places[c]->kind != SURFACE_OTHER) [all addObject:places[c]];
    places = nil;
    return all;
}
/* The engine leaves out the largest level of the textures of what shines, even at its best setting (TextureGroupOffsetE). It goes by the
   last letter in the name that stands alone behind an underscore, as in light_e.dds or tower_e2.dds */
static bool shines(NSString *name)
{
    const char *n = name.UTF8String;
    char last = 0;
    for (; *n; n++) if (*n == '_' && strchr("dnse", n[1]) && n[1] && !isalpha((unsigned char)n[2])) last = n[1];
    return last == 'e';
}
/* the first level of a texture that the renderer gets, as it makes it (gp_d3d9_res.m) */
id<MTLTexture> gp_surface_load(GPTextureFile *f)
{
    NSFileHandle *in = [NSFileHandle fileHandleForReadingAtPath:f->archive];
    if (![in seekToOffset:f->at error:nil]) return nil;
    NSData *data = [in readDataUpToLength:f->size error:nil];
    const uint8_t *b = data.bytes;
    uint32_t d[32];
    if (data.length < 128 || memcmp(b, "DDS ", 4)) return nil;
    memcpy(d, b, 128);
    uint32_t h = d[3], w = d[4];
    const uint32_t dxt = d[20] & 4 ? d[21] >> 24 : 0, block = !dxt ? 0 : dxt == '1' ? 8 : 16;
    if (!w || !h || w > 8192 || h > 8192 || (d[28] & 0x200) || ((d[20] & 4) ? memcmp(&d[21], "DXT", 3) != 0 : d[22] != 32 || d[23] != 0xff0000)) return nil;
    b += 128;
    size_t left = data.length - 128;
    if (shines(f->name) && d[7] > 1 && level_bytes(w, h, block) < left) { const size_t n = level_bytes(w, h, block); b += n; left -= n; w = w > 1 ? w / 2 : 1; h = h > 1 ? h / 2 : 1; }
    if (level_bytes(w, h, block) > left) return nil;
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:!block ? MTLPixelFormatBGRA8Unorm : dxt == '1' ? MTLPixelFormatBC1_RGBA : dxt <= '3' ? MTLPixelFormatBC2_RGBA : MTLPixelFormatBC3_RGBA
        width:w height:h mipmapped:NO];
    t.storageMode = MTLStorageModeShared; t.usage = MTLTextureUsageShaderRead;
    if (!block && !(d[20] & 1)) t.swizzle = MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleOne);
    id<MTLTexture> r = [gp_mtl newTextureWithDescriptor:t];
    [r replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:b bytesPerRow:level_bytes(w, 1, block)];
    return r;
}

/* ------------------------------------------------------------- the finished normal map (worker thread) */
/* how steep the surface is at a place of a normal map: a sample between pixels of a map that repeats */
typedef struct { const uint8_t *p; uint32_t w, h, bytes; } relief;
static void slope(const relief *r, float u, float v, float out[2])
{
    const float x = u * (float)r->w - 0.5f, y = v * (float)r->h - 0.5f, fx = x - floorf(x), fy = y - floorf(y);
    const uint32_t x0 = (uint32_t)((int)floorf(x) + (int)r->w) % r->w, y0 = (uint32_t)((int)floorf(y) + (int)r->h) % r->h, x1 = (x0 + 1) % r->w, y1 = (y0 + 1) % r->h;
    const uint8_t *a = r->p + (size_t)r->bytes * (y0 * r->w + x0), *b = r->p + (size_t)r->bytes * (y0 * r->w + x1),
                  *c = r->p + (size_t)r->bytes * (y1 * r->w + x0), *d = r->p + (size_t)r->bytes * (y1 * r->w + x1);
    float n[3];
    for (uint32_t k = 0; k < (r->bytes == 4 ? 3 : 2); k++)
        n[k] = ((a[k] * (1 - fx) + b[k] * fx) * (1 - fy) + (c[k] * (1 - fx) + d[k] * fx) * fy) / 127.5f - 1.0f;
    const float z = r->bytes == 4 ? fmaxf(n[2], 0.2f) : sqrtf(fmaxf(1.0f - n[0] * n[0] - n[1] * n[1], 0.04f));
    out[0] = n[0] / z; out[1] = n[1] / z;
}
/* the texture's levels from the pixels of the first one, which are overwritten */
static void fill(id<MTLTexture> t, uint8_t *p)
{
    uint32_t w = (uint32_t)t.width, h = (uint32_t)t.height;
    for (NSUInteger level = 0; ; level++) {
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level withBytes:p bytesPerRow:4 * w];
        if (level + 1 == t.mipmapLevelCount) break;
        const uint32_t nw = w > 1 ? w / 2 : 1, nh = h > 1 ? h / 2 : 1;
        for (uint32_t y = 0; y < nh; y++) for (uint32_t x = 0; x < nw; x++) for (uint32_t k = 0; k < 4; k++) {   /* in place: never ahead of what is read */
            const size_t x0 = w > 1 ? 2 * x : 0, x1 = w > 1 ? x0 + 1 : 0, y0 = h > 1 ? 2 * y : 0, y1 = h > 1 ? y0 + 1 : 0;
            const uint32_t sum = p[4 * (y0 * w + x0) + k] + p[4 * (y0 * w + x1) + k] + p[4 * (y1 * w + x0) + k] + p[4 * (y1 * w + x1) + k];
            p[4 * ((size_t)y * nw + x) + k] = (uint8_t)((sum + 2) / 4);
        }
        w = nw; h = nh;
    }
}
/* `made`: of the network; `own`: the game's normal map, p NULL: the blank one. The smaller mip levels are plain averages, whose
   shortened normals tell the shaders how rough the surface is from afar. */
/* The cloth of the sleeves: a plain weave, one thread over the next, in the slopes at pixel x, y. cloth: the blue and gray parts of the
   color texture; plates and leather are warmer. */
static void weave(const uint8_t *color, uint32_t x, uint32_t y, float s[2])
{
    enum { THREAD = 4 };
    const float top = fmaxf(fmaxf(color[0], color[1]), fmaxf(color[2], 12)), cloth = fminf(fmaxf(((float)color[2] - (float)color[0]) / top * 8.0f + 0.6f, 0), 1);
    const float u = ((float)(x % THREAD) + 0.5f) / THREAD * 2 - 1, v = ((float)(y % THREAD) + 0.5f) / THREAD * 2 - 1;
    const bool over = (x / THREAD + y / THREAD) & 1;
    s[0] += cloth * (over ? 0.24f : 0.08f) * u; s[1] += cloth * (over ? 0.08f : 0.24f) * v;
}
/* whose: SURFACE_GUN and SURFACE_ARMS, seen from close by, get more of the network's relief; color: as large as `made` */
static id<MTLTexture> texture_from(relief made, relief own, int whose, const uint8_t *color)
{
    uint32_t w = own.p && own.w > made.w ? own.w : made.w, h = own.p && own.h > made.h ? own.h : made.h;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:YES];
    d.storageMode = MTLStorageModeShared; d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    uint8_t *p = malloc((size_t)w * h * 4);
    if (!t || !p) { free(p); return nil; }
    double mean[2] = {0};                                  /* the network may see the whole surface as slightly tilted */
    for (size_t i = 0; i < (size_t)made.w * made.h; i++) for (int k = 0; k < 2; k++) mean[k] += made.p[2 * i + (size_t)k];
    for (int k = 0; k < 2; k++) mean[k] = mean[k] / ((double)made.w * made.h) / 127.5 - 1.0;
    const float strength = !own.p ? 1.0f : whose == SURFACE_GUN || whose == SURFACE_ARMS ? 0.7f : whose == SURFACE_PERSON ? 0.3f : 0.4f;
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
        float a[2], b[2] = {0};
        slope(&made, ((float)x + 0.5f) / (float)w, ((float)y + 0.5f) / (float)h, a);
        if (own.p) slope(&own, ((float)x + 0.5f) / (float)w, ((float)y + 0.5f) / (float)h, b);
        for (int k = 0; k < 2; k++) b[k] += strength * (a[k] - (float)mean[k]);
        if (whose == SURFACE_ARMS && w == made.w && h == made.h) weave(color + 4 * ((size_t)y * w + x), x, y, b);
        const float z = 1.0f / sqrtf(1.0f + b[0] * b[0] + b[1] * b[1]);
        uint8_t *q = p + 4 * ((size_t)y * w + x);
        q[0] = (uint8_t)((b[0] * z + 1.0f) * 127.5f + 0.5f); q[1] = (uint8_t)((b[1] * z + 1.0f) * 127.5f + 0.5f); q[2] = (uint8_t)((z + 1.0f) * 127.5f + 0.5f); q[3] = 255;
    }
    fill(t, p);
    free(p);
    return t;
}

NSString *gp_surface_folder(NSString *name)
{
    NSString *f = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"FEAR Native"] stringByAppendingPathComponent:name];
    [NSFileManager.defaultManager createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    return f;
}
static NSString *folder(void)
{
    static NSString *f;
    return f ? f : (f = gp_surface_folder(@"Normal Maps"));
}

static uint32_t made, kept;
static id<MTLTexture> make(const uint8_t *px, uint32_t w, uint32_t h, uint64_t hash, id<MTLBuffer> own, uint32_t own_w, uint32_t own_h, int whose)
{
    const size_t bytes = (size_t)w * h * 2;
    NSString *file = [folder() stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx-%ux%u-%d.xy", hash, w, h, VERSION]];
    NSData *d = [NSData dataWithContentsOfFile:file];
    if (d.length != bytes) {
        NSMutableData *n = [NSMutableData dataWithLength:bytes];
        if (!run_network(px, w, h, n.mutableBytes)) return nil;
        [n writeToFile:file atomically:YES];
        d = n; made++;
    } else kept++;
    return texture_from((relief){ d.bytes, w, h, 2 }, (relief){ own.contents, own_w, own_h, 4 }, whose, px);
}

/* ------------------------------------------------------------- what the renderer asks for */
typedef struct {
    __weak id<MTLTexture> color;                           /* nil once the game has released it */
    const void *key, *bumps;
    id<MTLTexture> normal;
    id<MTLTexture> old;                                    /* the coarser map that .normal takes the place of */
    uint64_t first, hash;                                  /* frame it was first asked for; of the pixels of a held one */
    int type, detail;
    enum { SEEN, WAITING, DONE, SHOWN } state;
} entry;
#define ENTRIES 4096
static entry *entries;                                     /* renderer thread; .normal, .type and .state also the worker, under the lock */
static uint32_t nentries;
static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static dispatch_queue_t worker;
static dispatch_queue_t make_worker(void)                  /* serial, low priority; from the renderer thread */
{
    if (!worker) worker = dispatch_queue_create("surfaces", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    return worker;
}
static uint32_t waiting;
/* The game loads the same picture into several textures as a level goes on: one normal map for all of them. By the hashes of both
   pictures; under the lock. A map leaves together with the last entry that uses it. */
static NSMutableDictionary<NSString *, id<MTLTexture>> *maps;
static uint16_t slots[2 * ENTRIES];                        /* entry + 1 by hash of the two textures; renderer thread */
static uint32_t slot_of(const void *color, const void *bumps, int detail)
{
    const uint64_t x = ((uintptr_t)color >> 4) * 0x9e3779b97f4a7c15ull ^ ((uintptr_t)bumps >> 4) * 0xc2b2ae3d27d4eb4full ^ (uint64_t)detail;
    uint32_t s = (uint32_t)(x >> 40) % (2 * ENTRIES);
    for (; slots[s]; s = (s + 1) % (2 * ENTRIES)) {
        const entry *e = &entries[slots[s] - 1];
        if (e->key == color && e->bumps == bumps && e->detail == detail) break;
    }
    return s;
}
static void sweep(void)
{
    uint32_t n = 0;
    NSMutableSet<id<MTLTexture>> *unused = nil;
    for (uint32_t i = 0; i < nentries; i++) {
        entry *e = &entries[i];
        if (e->color || e->state == WAITING) { if (n != i) entries[n] = *e; n++; }
        else if (e->normal) { if (!unused) unused = [NSMutableSet set]; [unused addObject:e->normal]; }
    }
    for (uint32_t i = n; i < nentries; i++) { entries[i].color = nil; entries[i].normal = entries[i].old = nil; }
    nentries = n;
    for (uint32_t i = 0; unused.count && i < n; i++) if (entries[i].normal) [unused removeObject:entries[i].normal];
    for (id<MTLTexture> t in unused) { [maps removeObjectsForKeys:[maps allKeysForObject:t]]; gp_d3d9_release_texture_later(t); }
    memset(slots, 0, sizeof slots);
    for (uint32_t i = 0; i < n; i++) slots[slot_of(entries[i].key, entries[i].bumps, entries[i].detail)] = (uint16_t)(i + 1);
}
static bool usable(id<MTLTexture> t)
{
    const NSUInteger w = t.width, h = t.height;
    return t.textureType == MTLTextureType2D && w >= SMALLEST && h >= SMALLEST && w <= LARGEST && h <= LARGEST;
}

void gp_surface_finer(uint64_t hash)
{
    os_unfair_lock_lock(&lock);
    for (uint32_t i = 0; i < nentries; i++) if (entries[i].hash == hash && entries[i].state >= DONE) entries[i].state = SEEN;
    os_unfair_lock_unlock(&lock);
}
void gp_surface_of(id<MTLTexture> color, id<MTLTexture> bumps, int detail, int *type, id<MTLTexture> *normal)
{
    static uint64_t swept;
    *type = 0; *normal = nil;
    if (!entries) {
        entries = (entry *)calloc(ENTRIES, sizeof *entries);
        maps = [NSMutableDictionary new];
        make_worker();
    }
    const void *key = (__bridge const void *)color, *bk = (__bridge const void *)bumps;
    os_unfair_lock_lock(&lock);
    if (D.frame_serial - swept > 300) { swept = D.frame_serial; sweep(); }
    uint32_t s = slot_of(key, bk, detail);
    if (slots[s] && entries[slots[s] - 1].color != color) { sweep(); s = slot_of(key, bk, detail); }   /* a new texture at an old address */
    if (!slots[s]) {
        if (nentries < ENTRIES) {
            entry *e = &entries[nentries++];
            e->color = color; e->key = key; e->bumps = bk; e->normal = e->old = nil; e->first = D.frame_serial; e->hash = 0; e->type = 0; e->detail = detail; e->state = SEEN;
            slots[s] = (uint16_t)nentries;
        }
        os_unfair_lock_unlock(&lock);
        return;
    }
    entry *e = &entries[slots[s] - 1];
    if (e->state == SEEN && D.frame_serial - e->first > 8) {               /* its pixels have reached the GPU */
        e->state = WAITING; waiting++;
        dispatch_async(worker, ^{ @autoreleasepool {
            const bool ready = make_network();
            read_types();
            const int whose = ready ? gp_surface_colors(color) : SURFACE_OTHER, kind = whose == SURFACE_GUN ? 20 : ready ? type_of(color) : 0;
            const bool skin = whose == SURFACE_CLOTHED && shows_skin(color);
            const bool held = whose == SURFACE_GUN || whose == SURFACE_ARMS, relief = detail == RELIEF_HELD ? held : detail == RELIEF_SKIN ? whose == SURFACE_PERSON && bumps : detail == RELIEF;
            /* pictures, screens and glass stay flat */
            const bool flat = (kind >= 40 && kind <= 43) || kind == 62 || kind == 70 || kind == 72;
            __attribute__((objc_precise_lifetime)) id<MTLBuffer> px = nil, own = nil;         /* their contents are used to the end */
            NSString *name = nil;
            uint64_t hash = 0;
            uint8_t *fine = NULL;                          /* the sharper texture, twice as large */
            const uint32_t w = (uint32_t)color.width, h = (uint32_t)color.height, own_w = (uint32_t)bumps.width, own_h = (uint32_t)bumps.height;
            /* a weapon's texture of this size is the player's own finer one (port/blender), and so is its normal map, relief and all */
            const bool drawn = whose == SURFACE_GUN && w > LARGEST / 2;
            if (relief && !drawn && ready && !flat && usable(color) && (!bumps || usable(bumps)) && (px = gp_surface_pixels(color, 0)) && (!bumps || (own = gp_surface_pixels(bumps, 0)))) {
                hash = gp_surface_hash(px.contents, (size_t)w * h * 4, w, h);
                fine = held && w <= LARGEST / 2 && h <= LARGEST / 2 ? gp_upscale_finer(hash, w, h) : NULL;
                name = [NSString stringWithFormat:@"%llx %d %llx", hash, fine != NULL, own ? gp_surface_hash(own.contents, (size_t)own_w * own_h * 4, own_w, own_h) : 0ull];
            }
            os_unfair_lock_lock(&lock);
            id<MTLTexture> n = name ? maps[name] : nil;
            if (name && !n) {
                os_unfair_lock_unlock(&lock);
                n = fine ? make(fine, 2 * w, 2 * h, gp_surface_hash(fine, (size_t)w * h * 16, 2 * w, 2 * h), own, own_w, own_h, whose) : make(px.contents, w, h, hash, own, own_w, own_h, whose);
                os_unfair_lock_lock(&lock);
                if (n) maps[name] = n;
            }
            for (uint32_t i = 0; i < nentries; i++) {
                entry *x = &entries[i];
                if (x->key == key && x->bumps == bk && x->detail == detail && x->state == WAITING) {
                    if (n && n != x->normal) { x->old = x->normal; x->normal = n; }
                    x->type = kind | (held ? SURFACE_HELD : 0) | (whose == SURFACE_PERSON ? SURFACE_SKIN : 0) | (skin ? SURFACE_BARE : 0); x->hash = held ? hash : 0; x->state = DONE;
                }
            }
            const bool last = !--waiting;
            const uint32_t count_held = nentries;
            size_t bytes = 0;
            if (last) for (NSString *k in maps) bytes += maps[k].allocatedSize;
            const NSUInteger count = maps.count;
            os_unfair_lock_unlock(&lock);
            free(fine);
            if (last) gp_log("surfaces: %u normal maps made, %u from the cache; %lu in memory (%zu MB) for %u textures", made, kept, (unsigned long)count, bytes >> 20, count_held);
        } });
    } else if (e->state == DONE) {
        if (e->normal) gp_residency_add(e->normal);
        id<MTLTexture> old = e->old;
        e->old = nil;
        e->state = SHOWN;
        bool used = !old;
        for (uint32_t i = 0; !used && i < nentries; i++) used = entries[i].normal == old || entries[i].old == old;
        if (!used) { [maps removeObjectsForKeys:[maps allKeysForObject:old]]; gp_d3d9_release_texture_later(old); }
    }
    if (e->state == SHOWN || e->type || (e->normal && !e->old && e->state != DONE)) { *type = e->type; *normal = e->normal; }
    os_unfair_lock_unlock(&lock);
}
