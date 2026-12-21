/* Mac graphics enhancements (gp_enhance.h).

   How they fit into a F.E.A.R. frame. The game draws, for each view: the opaque geometry with its ambient light and the
   depth buffer (technique "Ambient"); then for each light a stencil clear, the shadow volumes ("ShadowVolume",
   "DirectionalShadowVolume") and the lit geometry added on top; then fill lights and translucent geometry; then, without
   the depth test, the HUD.

   PCSS     The game's shadow volumes are the casters extruded away from the light in the vertex shader, so along every
            ray from the light the nearest surface of a volume is the caster itself. The volumes are therefore rendered,
            with their own vertex shaders, into a depth map around the light instead of into the stencil buffer. A compute
            pass turns the map into a soft screen-space mask, by which the pixel shaders of the light are multiplied.
   CORTAO   runs on the finished depth buffer and darkens the opaque scene before the first translucent draw.
   GT7, HDR the back buffer becomes a floating point texture, so that added lights exceed 1.0 instead of clipping; the
            scene is mapped to the display's range before the first HUD draw. */
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#include "gp_api.h"
#include "gp_enhance.h"
#include "gp_d3d9_state.h"
#include "gp_debug.h"
#include "gp_present.h"
#include "gp_sm.h"
#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern const char *gp_fx_last_technique;
bool gp_fx_applied_param(const char *name, uint32_t rows, uint32_t cols, float *out);

gp_enh_options gp_enh;

/* ================================================================ settings */
static const struct { const char *variable, *name; int max, initial; } option[4] = {
    { "MacToneMapping", "tonemap", 1, 1 }, { "MacHDR", "hdr", 1, 0 }, { "MacPCSS", "pcss", 3, 2 }, { "MacAmbientOcclusion", "ao", 3, 2 },
};
static _Atomic int wanted[4];
static int forced[4] = { -1, -1, -1, -1 };

/* The options are console variables of the engine: the game's menu sets them and the player's profile keeps them. Both
   calls are of the client interface (ILTClient): GetConsoleVariable(name) and GetConsoleVariableFloat(variable). */
static gaddr addr_client;                                 /* the game's pointer to that interface; from the converter (hooks.txt) */
void gp_enh_set_client(uint32_t address) { addr_client = address; }
static void read_variables(void)
{
    static gaddr names;
    gp_thread *t = gp_current();
    gaddr client = addr_client && gp_module_by_name("GameClient.dll") ? rd32(addr_client) : 0;
    if (!client || !t) return;
    if (!names) {
        names = gp_heap_alloc(4 * 32, true);
        for (uint32_t i = 0; i < 4; i++) snprintf((char *)G(names + 32 * i), 32, "%s", option[i].variable);
    }
    gaddr find = rd32(rd32(client) + 0x10c), value = rd32(rd32(client) + 0x114);
    for (uint32_t i = 0; i < 4; i++) {
        uint32_t name = names + 32 * i, var = gp_call_guest_this(t, find, client, 1, &name);
        if (!var) continue;
        gp_call_guest_this(t, value, client, 1, &var);
        double f = t->cpu._st[t->cpu._st_top & 7];         /* a float comes back on the x87 stack */
        t->cpu._st_top = (t->cpu._st_top + 1) & 7;
        int v = (int)lround(f);
        wanted[i] = v < 0 ? 0 : v > option[i].max ? option[i].max : v;
    }
}
static void take_options(void)
{
    int v[4];
    for (int i = 0; i < 4; i++) v[i] = forced[i] >= 0 ? forced[i] : wanted[i];
    gp_enh_options n = { v[0], v[1], v[2], v[3] };
    if (!memcmp(&n, &gp_enh, sizeof n)) return;
    gp_enh = n;
    static const char *const level[4] = { "off", "low", "medium", "high" };
    gp_log("graphics: tone mapping %s, HDR %s, PCSS shadows %s, CORTAO ambient occlusion %s", n.tonemap ? "GT7" : "original", n.hdr ? "on" : "off", level[n.pcss], level[n.ao]);
}
void gp_enh_setup(void)
{
    for (int i = 0; i < 4; i++) {
        wanted[i] = option[i].initial;
        char env[32];
        snprintf(env, sizeof env, "GP_ENH_%s", option[i].name);
        for (char *c = env; *c; c++) if (*c >= 'a' && *c <= 'z') *c = (char)(*c - 32);
        if (getenv(env)) forced[i] = atoi(getenv(env));
    }
    take_options();
}
void gp_enh_override(const char *name, int value)
{
    for (int i = 0; i < 4; i++) if (!strcmp(name, option[i].name)) { forced[i] = value; return; }
    gp_log("enh: no option \"%s\"", name);
}

/* ================================================================ Metal objects */
#pragma clang diagnostic ignored "-Wc23-extensions"          /* #embed */
static const char enhance_src[] = {
#embed "shaders/enhance.metal" suffix(, 0)
};
static const char cortao_src[] = {
#embed "../third_party/CORTAO/cortao.metal" suffix(, 0)
};
static id<MTLLibrary> lib_enhance, lib_cortao;
static id<MTLComputePipelineState> pso_point, pso_directional, pso_ao_pre, pso_ao_main[4], pso_ao_filter;
static id<MTL4ArgumentTable> ctable, vtable;

static id<MTLLibrary> library(const char *src, const char *what)
{
    NSError *e = nil;
    MTLCompileOptions *o = [MTLCompileOptions new];
    o.mathMode = MTLMathModeSafe;                          /* the shaders test for infinities and NaN */
    id<MTLLibrary> l = [gp_mtl newLibraryWithSource:@(src) options:o error:&e];
    if (!l) gp_fatal("Metal compile of %s failed: %s", what, e.localizedDescription.UTF8String);
    return l;
}
static id<MTLComputePipelineState> compute(id<MTLLibrary> lib, NSString *name, MTLFunctionConstantValues *cv)
{
    NSError *e = nil;
    id<MTLFunction> f = cv ? [lib newFunctionWithName:name constantValues:cv error:&e] : [lib newFunctionWithName:name];
    id<MTLComputePipelineState> p = f ? [gp_mtl newComputePipelineStateWithFunction:f error:&e] : nil;
    if (!p) gp_fatal("compute pipeline %s: %s", name.UTF8String, e.localizedDescription.UTF8String);
    return p;
}
static void need_base(void)
{
    if (lib_enhance) return;
    lib_enhance = library(enhance_src, "enhance.metal");
    MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new];
    d.maxBufferBindCount = 20; d.maxTextureBindCount = 10; d.supportAttributeStrides = YES; d.initializeBindings = YES;
    NSError *e = nil;
    ctable = [gp_mtl newArgumentTableWithDescriptor:d error:&e];
    vtable = [gp_mtl newArgumentTableWithDescriptor:d error:&e];
    if (!ctable || !vtable) gp_fatal("Metal argument table: %s", e.localizedDescription.UTF8String);
}
static id<MTLTexture> texture(MTLTextureType type, MTLPixelFormat f, NSUInteger w, NSUInteger h, NSUInteger mips, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type; d.pixelFormat = f; d.width = w; d.height = h; d.mipmapLevelCount = mips;
    d.usage = usage; d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    if (!t) gp_fatal("Metal: cannot create a %lux%lu texture for the graphics enhancements", (unsigned long)w, (unsigned long)h);
    gp_residency_add(t);
    return t;
}
static void drop(id<MTLTexture> __strong *t) { if (*t) gp_d3d9_release_texture_later(*t); *t = nil; }
static void between_dispatches(id<MTL4ComputeCommandEncoder> ce)
{
    [ce barrierAfterEncoderStages:MTLStageDispatch beforeEncoderStages:MTLStageDispatch visibilityOptions:MTL4VisibilityOptionDevice];
}

/* a full-screen triangle into `dst`; fragment texture 0 = src, buffer 0 = constants */
static void full_screen(NSString *fragment, id<MTLTexture> src, id<MTLTexture> dst, bool multiply, const void *constants, uint32_t bytes)
{
    typedef struct { char name[16]; MTLPixelFormat f; bool multiply; id<MTLRenderPipelineState> p; } entry;
    static entry cache[16];
    static int n;
    need_base();
    id<MTLRenderPipelineState> p = nil;
    for (int i = 0; i < n; i++) if (cache[i].f == dst.pixelFormat && cache[i].multiply == multiply && !strcmp(cache[i].name, fragment.UTF8String)) p = cache[i].p;
    if (!p) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib_enhance newFunctionWithName:@"full_vs"];
        d.fragmentFunction = [lib_enhance newFunctionWithName:fragment];
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
        c.pixelFormat = dst.pixelFormat;
        if (multiply) {
            c.blendingEnabled = YES;
            c.sourceRGBBlendFactor = MTLBlendFactorZero; c.destinationRGBBlendFactor = MTLBlendFactorSourceColor;
            c.sourceAlphaBlendFactor = MTLBlendFactorZero; c.destinationAlphaBlendFactor = MTLBlendFactorOne;
        }
        NSError *e = nil;
        p = [gp_mtl newRenderPipelineStateWithDescriptor:d error:&e];
        if (!p) gp_fatal("pipeline %s: %s", fragment.UTF8String, e.localizedDescription.UTF8String);
        if (n == 16) gp_fatal("too many full-screen pipelines");
        entry *x = &cache[n++];
        snprintf(x->name, sizeof x->name, "%s", fragment.UTF8String);
        x->f = dst.pixelFormat; x->multiply = multiply; x->p = p;
    }
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = multiply ? MTLLoadActionLoad : MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTL4RenderCommandEncoder> enc = [D.cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) gp_fatal("Metal: cannot open a full-screen pass");
    GP_SYNC_BARRIER(enc);
    [enc setRenderPipelineState:p];
    [ctable setTexture:src.gpuResourceID atIndex:0];
    if (bytes) [ctable setAddress:gp_transient(constants, bytes, 256, NULL) atIndex:0];
    [enc setArgumentTable:ctable atStages:MTLRenderStageFragment];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    D.pass_invalid = true;
}

/* for screenshots; GP_SHOT_SCALE=0.25 shows values up to 4.0 */
void gp_enh_copy(id<MTLTexture> from, id<MTLTexture> to)
{
    const char *e = getenv("GP_SHOT_SCALE");
    float scale = e ? (float)atof(e) : 1.0f;
    full_screen(@"copy_fs", from, to, false, &scale, sizeof scale);
}

/* ================================================================ views and matrices */
/* A view: what the game draws between two clears of the back buffer's depth. The sky, the world and the weapon in the
   player's hands are separate views. */
typedef struct { float m[16]; int votes; } vote;
static struct {
    int index;                        /* of the view in this frame */
    int ambient;                      /* opaque draws so far */
    int best, best_ambient;           /* the view with the most opaque draws in this frame */
    int main;                         /* ... in the last frame: the world */
    bool ao_done, scene, mapped;      /* scene: something was drawn in 3D; mapped: tone mapping is done */
    vote votes[24]; int nvotes;       /* object-to-clip matrices: the static world geometry shares one */
} view;

static double dot3(const float *a, const float *b) { return (double)a[0] * b[0] + (double)a[1] * b[1] + (double)a[2] * b[2]; }

/* perspective projection and camera of an object-to-clip matrix: clip = projection * view * object, with
   view (x right, y up, z away): x_clip = px x, y_clip = py y, z_clip = a z + b, w_clip = z */
typedef struct { double px, py, a, b; double r[3][3], t[3]; } camera;      /* view = r * object + t */
static bool camera_of(const float m[16], camera *c)
{
    double s = sqrt(dot3(m + 12, m + 12)), sx = sqrt(dot3(m, m)), sy = sqrt(dot3(m + 4, m + 4));
    if (!(s > 1e-6) || !(sx > 1e-6) || !(sy > 1e-6)) return false;          /* not a perspective projection */
    c->px = sx / s; c->py = sy / s;
    c->a = dot3(m + 8, m + 12) / (s * s);
    c->b = m[11] - c->a * m[15];
    const double k[3] = { c->px, c->py, 1.0 };
    const int row[3] = { 0, 4, 12 };
    for (int i = 0; i < 3; i++) { for (int j = 0; j < 3; j++) c->r[i][j] = m[row[i] + j] / k[i]; c->t[i] = m[row[i] + 3] / k[i]; }
    return fabs(c->b) > 1e-9 && isfinite(c->a) && isfinite(c->b);
}
static void vote_for(void)
{
    float m[16];
    if (!gp_fx_applied_param("mObjectToClip", 4, 4, m)) return;
    for (int i = 0; i < view.nvotes; i++) if (!memcmp(view.votes[i].m, m, sizeof m)) { view.votes[i].votes++; return; }
    if (view.nvotes < 24) { memcpy(view.votes[view.nvotes].m, m, sizeof m); view.votes[view.nvotes++].votes = 1; }
}
static bool world_camera(camera *c)
{
    int best = -1;
    for (int i = 0; i < view.nvotes; i++) if (best < 0 || view.votes[i].votes > view.votes[best].votes) best = i;
    return best >= 0 && camera_of(view.votes[best].m, c);
}

static bool full_viewport(const gp_res *rt)
{
    return D.viewport.x == 0 && D.viewport.y == 0 && D.viewport.w == rt->width && D.viewport.h == rt->height && D.viewport.minz == 0 && D.viewport.maxz == 1;
}
static bool on_backbuffer(void)
{
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.ds);
    return bb && D.rt[0] == D.backbuffer && !D.rt[1] && ds && ds->fmt->stencil && ds->width == bb->width && ds->height == bb->height && full_viewport(bb);
}

/* ================================================================ PCSS */
#define MAX_CASTERS 2048
static struct {
    gp_enh_draw *casters; int n;      /* of the current light */
    bool directional, ready, usable;  /* ready: the mask holds this light; usable: the light's position is known */
    double light[3], range;           /* point light in view space; radius of influence */
    camera cam;
} light;
static id<MTLTexture> mask, cube_map, flat_map;

/* the constants of the layered caster pass: gp_sm.c, struct sm_shadow */
typedef struct { float m[3][4]; float near, far; uint32_t directional, pad; } caster_constants;
typedef struct {
    float proj[4], m[3][4];
    float near, far, range, light;
    uint32_t origin[2], size[2];
    uint32_t blockers, taps; float texel, limit;
    float unit[4];
} mask_constants;

static void light_reset(void) { light.n = 0; light.ready = light.usable = false; }

static bool shadow_technique(void) { return strstr(gp_fx_last_technique, "ShadowVolume") != NULL; }
static bool light_technique(void)
{
    static const char *const names[] = { "Point", "SpotProjector", "CubeProjector", "Directional" };
    for (int i = 0; i < 4; i++) if (!strcmp(gp_fx_last_technique, names[i])) return true;
    return false;
}

/* the light of the first caster */
static void light_begin(void)
{
    float m[16], p[3], inv;
    light.directional = !strncmp(gp_fx_last_technique, "Directional", 11);
    light.usable = gp_fx_applied_param("mObjectToClip", 4, 4, m) && camera_of(m, &light.cam);
    if (!light.usable || light.directional) return;
    light.usable = gp_fx_applied_param("vObjectSpaceLightPos", 1, 3, p) && gp_fx_applied_param("fInvLightRadius", 1, 1, &inv) && inv > 0;
    if (!light.usable) return;
    for (int i = 0; i < 3; i++) light.light[i] = light.cam.r[i][0] * p[0] + light.cam.r[i][1] * p[1] + light.cam.r[i][2] * p[2] + light.cam.t[i];
    light.range = 1.0 / inv;
}

void gp_enh_caster(const gp_enh_draw *d)
{
    if (!light.casters) light.casters = calloc(MAX_CASTERS, sizeof *light.casters);
    if (light.n == MAX_CASTERS) { gp_log("PCSS: more than %d casters for one light", MAX_CASTERS); return; }
    light.casters[light.n++] = *d;
}

/* draws the casters around the light and makes the mask; false when the light cannot be handled */
static bool light_resolve(void)
{
    static const struct { uint32_t cube, flat, blockers, taps; } quality[4] = { { 0, 0, 0, 0 }, { 512, 1024, 12, 16 }, { 1024, 2048, 16, 32 }, { 1024, 2048, 24, 64 } };
    const uint32_t blockers = quality[gp_enh.pcss].blockers, taps = quality[gp_enh.pcss].taps;
    const uint32_t res = light.directional ? quality[gp_enh.pcss].flat : quality[gp_enh.pcss].cube;
    need_base();
    camera world;
    if (!world_camera(&world)) world = light.cam;

    double v2l[3][4];                                     /* view space -> light space */
    mask_constants k = {0};
    if (light.directional) {
        /* the drawn object's matrix into the light's texture space, taken through view space */
        float o2t[16], o2c[16];
        camera obj;
        if (!gp_fx_applied_param("mDirectional_ObjectToTex", 4, 4, o2t) || !gp_fx_applied_param("mObjectToClip", 4, 4, o2c) || !camera_of(o2c, &obj)) return false;
        double s2 = obj.r[2][0] * obj.r[2][0] + obj.r[2][1] * obj.r[2][1] + obj.r[2][2] * obj.r[2][2];
        for (int i = 0; i < 3; i++) {
            v2l[i][3] = o2t[4 * i + 3];
            for (int j = 0; j < 3; j++) {                  /* o2t * inverse(view): the view matrix is a rotation (and scale) */
                v2l[i][j] = (o2t[4 * i] * obj.r[j][0] + o2t[4 * i + 1] * obj.r[j][1] + o2t[4 * i + 2] * obj.r[j][2]) / s2;
                v2l[i][3] -= v2l[i][j] * obj.t[j];
            }
            double l = sqrt(v2l[i][0] * v2l[i][0] + v2l[i][1] * v2l[i][1] + v2l[i][2] * v2l[i][2]);
            if (!(l > 1e-9)) return false;
            k.unit[i] = (float)(1.0 / l);
        }
        k.near = 0; k.far = 1; k.light = 0.035f; k.limit = 24.0f;
    } else {
        for (int i = 0; i < 3; i++) {
            v2l[i][3] = 0;
            for (int j = 0; j < 3; j++) { v2l[i][j] = world.r[j][i]; v2l[i][3] -= world.r[j][i] * light.light[j]; }
        }
        k.near = 1.0f; k.far = (float)(light.range * 2.1);   /* the game extrudes to twice the light's radius */
        k.light = 7.0f; k.limit = 0.16f; k.range = (float)light.range;
    }
    for (int i = 0; i < 3; i++) for (int j = 0; j < 4; j++) k.m[i][j] = (float)v2l[i][j];

    /* 1. the shadow map */
    id<MTLTexture> __strong *map = light.directional ? &flat_map : &cube_map;
    if (*map && (*map).width != res) drop(map);
    if (!*map) *map = texture(light.directional ? MTLTextureType2D : MTLTextureTypeCube, GP_ENH_MAP_FORMAT, res, res, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.ds);
    if (mask && (mask.width != bb->width || mask.height != bb->height)) drop(&mask);
    if (!mask) mask = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, bb->width, bb->height, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.depthAttachment.texture = *map;
    rp.depthAttachment.loadAction = MTLLoadActionClear;
    rp.depthAttachment.clearDepth = 1.0;
    rp.depthAttachment.storeAction = MTLStoreActionStore;
    const uint32_t layers = light.directional ? 1 : 6;
    if (layers > 1) rp.renderTargetArrayLength = layers;
    rp.renderTargetWidth = rp.renderTargetHeight = res;
    id<MTL4RenderCommandEncoder> enc = [D.cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) gp_fatal("Metal: cannot open the shadow map pass");
    GP_SYNC_BARRIER(enc);
    static id<MTLDepthStencilState> nearest;
    if (!nearest) {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionLess; d.depthWriteEnabled = YES;
        nearest = [gp_mtl newDepthStencilStateWithDescriptor:d];
    }
    [enc setDepthStencilState:nearest];
    [enc setCullMode:MTLCullModeNone];
    [enc setDepthClipMode:MTLDepthClipModeClamp];         /* the extruded ends lie on or behind the far plane */
    [enc setViewport:(MTLViewport){ 0, 0, res, res, 0, 1 }];
    /* the vertex shaders give (px x, py y, z, w = view z) */
    caster_constants cc = { .near = k.near, .far = k.far, .directional = light.directional };
    for (int i = 0; i < 3; i++) {
        cc.m[i][0] = (float)(v2l[i][0] / light.cam.px); cc.m[i][1] = (float)(v2l[i][1] / light.cam.py);
        cc.m[i][2] = (float)v2l[i][2]; cc.m[i][3] = (float)v2l[i][3];
    }
    [vtable setAddress:gp_transient(&cc, sizeof cc, 256, NULL) atIndex:19];
    for (int i = 0; i < light.n; i++) {
        gp_enh_draw *c = &light.casters[i];
        [enc setRenderPipelineState:c->pso];
        for (int s = 0; s < 16; s++) if (c->streams & (1u << s)) [vtable setAddress:c->addr[s] attributeStride:c->stride[s] atIndex:(NSUInteger)s];
        [vtable setAddress:c->constants atIndex:16];
        [vtable setAddress:c->misc atIndex:17];
        [vtable setAddress:c->ints atIndex:18];
        [enc setArgumentTable:vtable atStages:MTLRenderStageVertex];
        if (c->indexed) [enc drawIndexedPrimitives:c->prim indexCount:c->count indexType:c->index_type indexBuffer:c->indices indexBufferLength:c->index_bytes instanceCount:layers baseVertex:c->base baseInstance:0];
        else [enc drawPrimitives:c->prim vertexStart:c->first vertexCount:c->count instanceCount:layers];
        c->pso = nil;
    }
    [enc endEncoding];

    /* 2. the mask, inside the light's scissor rectangle */
    int32_t l = 0, t = 0, r = (int32_t)bb->width, b = (int32_t)bb->height;
    if (D.rs[174]) {
        if (D.scissor.l > l) l = D.scissor.l;
        if (D.scissor.t > t) t = D.scissor.t;
        if (D.scissor.r < r) r = D.scissor.r;
        if (D.scissor.b < b) b = D.scissor.b;
    }
    if (r <= l || b <= t) return true;
    k.proj[0] = (float)light.cam.px; k.proj[1] = (float)light.cam.py; k.proj[2] = (float)light.cam.a; k.proj[3] = (float)light.cam.b;
    k.origin[0] = (uint32_t)l; k.origin[1] = (uint32_t)t; k.size[0] = bb->width; k.size[1] = bb->height;
    k.blockers = blockers; k.taps = taps; k.texel = 1.0f / (float)res;
    id<MTLComputePipelineState> __strong *pso = light.directional ? &pso_directional : &pso_point;
    if (!*pso) *pso = compute(lib_enhance, light.directional ? @"pcss_directional" : @"pcss_point", nil);
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    [ce setComputePipelineState:*pso];
    [ctable setTexture:ds->tex.gpuResourceID atIndex:0];
    [ctable setTexture:(*map).gpuResourceID atIndex:1];
    [ctable setTexture:mask.gpuResourceID atIndex:2];
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ce setArgumentTable:ctable];
    [ce dispatchThreads:MTLSizeMake((NSUInteger)(r - l), (NSUInteger)(b - t), 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [ce endEncoding];
    D.pass_invalid = true;
    if (gp_debug_tracing()) gp_log("T PCSS %s light: %d casters, %dx%d pixels", light.directional ? "directional" : "point", light.n, r - l, b - t);
    return true;
}
id<MTLTexture> gp_enh_mask(void) { return mask; }

/* ================================================================ CORTAO (third_party/CORTAO) */
#define CT_MIPS 8
typedef struct {
    float unproj[4], proj[4];
    float radius, nbias, maxc, mipb, islope, bft, bfb, dsens, nsens, cpow; uint32_t seed, mips;
    float da, db, px, py;
} cortao_constants;                                       /* struct CTC of cortao.metal */

static void ambient_occlusion(void)
{
    static id<MTLTexture> packed, level[CT_MIPS], normal, raw, visibility;
    static const uint32_t samples[4] = { 0, 8, 12, 16 };
    static const float contact[4] = { 0, 1.4f, 2.0f, 2.6f };
    camera c;
    if (!world_camera(&c)) return;
    need_base();
    if (!lib_cortao) {
        lib_cortao = library(cortao_src, "cortao.metal");
        pso_ao_pre = compute(lib_cortao, @"ct_pre", nil);
        pso_ao_filter = compute(lib_cortao, @"ct_filter", nil);
    }
    if (!pso_ao_main[gp_enh.ao]) {
        MTLFunctionConstantValues *cv = [MTLFunctionConstantValues new];
        [cv setConstantValue:&samples[gp_enh.ao] type:MTLDataTypeUInt atIndex:0];
        pso_ao_main[gp_enh.ao] = compute(lib_cortao, @"ct_main", cv);
        if (pso_ao_main[gp_enh.ao].maxTotalThreadsPerThreadgroup < 256) gp_fatal("CORTAO needs 256 threads in a thread group");
    }
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.ds);
    NSUInteger w = bb->width, h = bb->height;
    if (packed && (packed.width != w || packed.height != h)) {
        for (int i = 0; i < CT_MIPS; i++) drop(&level[i]);
        drop(&packed); drop(&normal); drop(&raw); drop(&visibility);
    }
    if (!packed) {
        MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        NSUInteger mips = 1;
        while (mips < CT_MIPS && (MAX(w, h) >> mips) >= 1) mips++;
        packed = texture(MTLTextureType2D, MTLPixelFormatR32Uint, w, h, mips, rw);
        normal = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, rw);
        raw = texture(MTLTextureType2D, MTLPixelFormatR16Float, w, h, 1, rw);
        visibility = texture(MTLTextureType2D, MTLPixelFormatR16Float, w, h, 1, rw);
        for (NSUInteger i = 0; i < CT_MIPS; i++) {
            level[i] = [packed newTextureViewWithPixelFormat:MTLPixelFormatR32Uint textureType:MTLTextureType2D levels:NSMakeRange(MIN(i, mips - 1), 1) slices:NSMakeRange(0, 1)];
            if (!level[i]) gp_fatal("CORTAO: cannot view a mip level");
            gp_residency_add(level[i]);
        }
    }
    /* the parameters of CORTAOParameters.h for this camera, as in CortaoMetal.m of the CORTAO package */
    float p0 = (float)c.px, p5 = (float)c.py;
    cortao_constants k = {
        .unproj = { 2.0f / p0, -2.0f / p5, -1.0f / p0, 1.0f / p5 }, .proj = { 0.5f * p0, -0.5f * p5, -0.5f, -0.5f },
        .radius = 110.0f, .nbias = (1.0f / p0) / (float)w * sqrtf(2.0f), .mipb = log2f(p5 * (float)h * 0.5f) - 4.0f,
        .islope = 0.25f, .bft = 0.5f, .bfb = 0.0f, .dsens = 512.0f, .nsens = 128.0f, .cpow = contact[gp_enh.ao],
        .mips = (uint32_t)packed.mipmapLevelCount, .da = (float)c.a, .db = (float)c.b, .px = 1.0f / (float)w, .py = 1.0f / (float)h };
    float mac = (1.0f / p5) * 0.2f * 2.0f;
    k.maxc = mac / sqrtf(mac * mac + 1.0f);
    uint32_t x = 0x2545F491u;                              /* the noise does not change: there is no temporal filter */
    x ^= x >> 16; x *= 0x7FEB352Du; x ^= x >> 15; x *= 0x846CA68Bu; x ^= x >> 16;
    k.seed = x;

    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:pso_ao_pre];
    [ctable setTexture:ds->tex.gpuResourceID atIndex:0];
    [ctable setTexture:normal.gpuResourceID atIndex:1];
    for (NSUInteger i = 0; i < CT_MIPS; i++) [ctable setTexture:level[i].gpuResourceID atIndex:2 + i];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    [ce setComputePipelineState:pso_ao_main[gp_enh.ao]];
    [ctable setTexture:packed.gpuResourceID atIndex:0];
    [ctable setTexture:normal.gpuResourceID atIndex:1];
    [ctable setTexture:raw.gpuResourceID atIndex:2];
    [ce dispatchThreadgroups:MTLSizeMake((w + 15) / 16, (h + 15) / 16, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    between_dispatches(ce);
    [ce setComputePipelineState:pso_ao_filter];
    [ctable setTexture:packed.gpuResourceID atIndex:0];
    [ctable setTexture:raw.gpuResourceID atIndex:1];
    [ctable setTexture:visibility.gpuResourceID atIndex:2];
    [ce dispatchThreads:MTLSizeMake((w + 1) / 2, (h + 1) / 2, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [ce endEncoding];
    static int show = -1;
    if (show < 0) show = getenv("GP_SHOW_AO") != NULL;     /* developer: the visibility instead of the scene */
    full_screen(show ? @"copy_fs" : @"ao_fs", visibility, bb->tex, !show, NULL, 0);
}

/* ================================================================ tone mapping */
static id<MTLTexture> other_backbuffer;                   /* the scene is mapped from one back buffer into the other */
static uint32_t last_copy;                                /* a copy of the unmapped scene that nothing was drawn after */

MTLPixelFormat gp_enh_backbuffer_format(void) { return gp_enh.tonemap || gp_enh.hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm; }

float gp_enh_headroom(void)
{
    static float fixed = -1;
    if (fixed < 0) fixed = getenv("GP_HEADROOM") ? (float)atof(getenv("GP_HEADROOM")) : 0;
    float h = fixed > 0 ? fixed : (float)NSScreen.mainScreen.maximumExtendedDynamicRangeColorComponentValue;
    return h > 1.0f ? fminf(h, 16.0f) : 1.0f;
}

static void map_scene(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    view.mapped = true;
    if (bb->tex.pixelFormat != MTLPixelFormatRGBA16Float) return;
    if (other_backbuffer && (other_backbuffer.width != bb->width || other_backbuffer.height != bb->height)) drop(&other_backbuffer);
    if (!other_backbuffer) other_backbuffer = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, bb->width, bb->height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    struct { uint32_t gt7, hdr; float headroom, exposure; } k = { (uint32_t)gp_enh.tonemap, (uint32_t)gp_enh.hdr, gp_enh_headroom(), 1.0f };
    full_screen(@"tonemap_fs", bb->tex, other_backbuffer, false, &k, sizeof k);
    id<MTLTexture> scene = bb->tex;
    bb->tex = other_backbuffer;
    other_backbuffer = scene;
    gp_res *copy = gp_res_at(last_copy);                  /* the game's copy of the finished scene, for its overlays */
    if (copy && copy->tex) full_screen(@"copy_fs", bb->tex, copy->tex, false, NULL, 0);
    last_copy = 0;
}

/* ================================================================ hooks */
static void opaque_done(void)
{
    if (view.ao_done || !gp_enh.ao || !view.ambient || view.index != view.main || !on_backbuffer()) return;
    view.ao_done = true;
    ambient_occlusion();
}

int gp_enh_draw_begin(void)
{
    if (D.rt[0] != D.backbuffer) return GP_ENH_PLAIN;
    if (!on_backbuffer()) {
        /* the HUD may be drawn without a depth buffer */
        if (!D.rs[7] && view.scene && !view.mapped && (D.rs[168] & 7) && full_viewport(gp_res_at(D.backbuffer))) map_scene();
        last_copy = 0;
        return GP_ENH_PLAIN;
    }
    const bool color = D.rs[168] & 7;
    if (!D.rs[7]) {                                        /* no depth test: the HUD, or the game's own shadow blur (alpha only) */
        if (color && view.scene && !view.mapped) { opaque_done(); map_scene(); }
        if (color) last_copy = 0;
        return GP_ENH_PLAIN;
    }
    last_copy = 0;
    if (!strcmp(gp_fx_last_technique, "Ambient") && D.rs[14]) {
        view.scene = true;
        view.ambient++;
        if (gp_enh.ao || gp_enh.pcss) vote_for();
        return GP_ENH_PLAIN;
    }
    if (gp_enh.pcss && D.rs[52] && !color && shadow_technique()) {
        if (light.ready) light_reset();
        if (!light.n) light_begin();
        return light.usable ? GP_ENH_CASTER : GP_ENH_PLAIN;
    }
    if (!strcmp(gp_fx_last_technique, "Translucent") && color) opaque_done();
    else if (light.n && gp_res_at(D.ps) && light_technique() && ((D.rs[52] && D.rs[56] == 3) || (D.rs[27] && D.rs[19] == 7))) {
        /* a light with shadows: the stencil test, or the blurred stencil in the destination alpha */
        if (!light.ready) light.ready = light_resolve();
        if (light.ready) return GP_ENH_MASKED;
    }
    return GP_ENH_PLAIN;
}

void gp_enh_clear(uint32_t flags)
{
    if (D.rt[0] != D.backbuffer) return;
    if (flags & 4) light_reset();
    if (!(flags & 2)) return;
    if (view.ambient > view.best_ambient) { view.best = view.index; view.best_ambient = view.ambient; }
    view.index++;
    view.ambient = view.nvotes = 0;
    view.ao_done = false;
}

void gp_enh_stretch(uint32_t src, uint32_t dst)
{
    if (src != D.backbuffer) return;
    opaque_done();                                         /* refracting surfaces take a copy of the scene before they draw */
    gp_res *s = gp_res_at(src), *d = gp_res_at(dst), *owner = gp_res_at(d->owner);
    if (s->tex.pixelFormat != MTLPixelFormatRGBA16Float) return;
    if (d->width == s->width && d->height == s->height) {
        /* the copy gets the range of the scene */
        if (d->tex.pixelFormat == MTLPixelFormatBGRA8Unorm && !d->sysmem && owner && owner->kind == R_TEXTURE && owner->levels == 1 && owner->tex == d->tex && !owner->sysmem) {
            id<MTLTexture> old = d->tex;
            d->tex = owner->tex = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, d->width, d->height, 1, old.usage);
            gp_d3d9_release_texture_later(old);
        }
        last_copy = view.mapped ? 0 : dst;
    }
}

void gp_enh_frame_done(void)
{
    if (view.scene && !view.mapped) map_scene();
}

void gp_enh_frame_start(void)
{
    if (view.ambient > view.best_ambient) { view.best = view.index; view.best_ambient = view.ambient; }
    int world = view.best;
    memset(&view, 0, sizeof view);
    view.main = world;
    light_reset();
    last_copy = 0;
    int hdr = gp_enh.hdr;
    read_variables();
    take_options();
    gp_res *bb = gp_res_at(D.backbuffer);
    if (bb && bb->tex.pixelFormat != gp_enh_backbuffer_format()) {
        id<MTLTexture> old = bb->tex;
        bb->tex = texture(MTLTextureType2D, gp_enh_backbuffer_format(), bb->width, bb->height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        gp_d3d9_release_texture_later(old);
        if (bb->tex.pixelFormat != MTLPixelFormatRGBA16Float) drop(&other_backbuffer);
        D.pass_invalid = true;
    }
    if (hdr != gp_enh.hdr && D.layer) gp_present_setup(D.layer, D.width, D.height);
}
