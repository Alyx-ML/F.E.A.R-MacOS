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
   SSR      while the opaque geometry of the world is drawn, a second target takes the specular map and gloss of its
            materials. After the ambient occlusion, rays through the depth buffer mirror the scene on those surfaces.
   Indirect light: between the two, the lit scene itself sends light to the surfaces around it. The color of the surfaces
            comes from their diffuse maps, a third target of the same draws.
   Volumetric light: while the shadow map of a light exists, a compute pass adds up the light that the dust along each view ray
            sends to the eye. It goes onto the scene together with the effects above.
   Soft smoke: the game's sprites fade out in front of the surface behind them, in their own pixel shaders (gp_sm.c, soft).
   Lit smoke: a coarse grid of cells in front of the camera adds up the light of all lamps that reach each cell, and the smoke
            sprites are brighter or darker by the cell that they are in (gp_sm.c, lit).
   Flashlight: the game gives it no shadows. The surfaces that the camera sees are its casters: they are drawn a second time,
            into a shadow map around it.
   Gunfire: the light of a shot or an explosion reaches a few meters in the game. Those lights are told from lamps by their flicker,
            and reach further here: their part beyond the game's radius is added to the opaque scene, with the shadows of all surfaces
            that the camera sees.
   The weapon and the arms before the camera are part of the world's view. What they would mirror is mostly out of sight, so they get
            the light and the reflection of the room from the image of the scene, blurred as by a rough mirror; and ambient
            occlusion of small distances, for the gaps between hand, weapon and sleeve.
   Motion blur: the models and the rigid objects that moved since the last frame are drawn once more, with the vertex shader constants
            of both frames, into the motion that SMAA 2x also uses. After SMAA, each pixel is smeared along it.
   GT7, HDR the back buffer becomes a floating point texture, so that added lights exceed 1.0 instead of clipping; the
            scene is mapped to the display's range before the first HUD draw.
   Bloom    is added just before that, so that the HUD does not glow.
   SMAA     smooths the edges after the tone mapping, still without the HUD. For SMAA 2x (T2x) the scene is drawn a quarter of
            a pixel aside, the other way in every second frame, and mixed with the last frame along the motion of the camera.
   MetalFX  the scene is drawn into smaller textures that stand in for the back buffer (D.scale_x, D.scale_y) and scaled up
            after the tone mapping; the HUD is drawn at the game's resolution. The temporal scaler combines the last frames, each
            drawn a different part of a pixel aside, along the motion of camera and objects, and takes the place of SMAA. Where
            translucent things change, a mask tells it to trust the new frame more. */
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#include "gp_api.h"
#include "gp_enhance.h"
#include "gp_acoustics.h"
#include "gp_d3d9_state.h"
#include "gp_debug.h"
#include "gp_present.h"
#include "gp_sm.h"
#include "gp_smaa.h"
#include "gp_contact.h"
#include "gp_gputime.h"
#include "gp_surface.h"
#include "gp_upscale.h"
#include "gp_walls.h"
#include "gp_slowmo.h"
#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern const char *gp_fx_last_technique;
bool gp_fx_applied_param(const char *name, uint32_t rows, uint32_t cols, float *out);
gaddr gp_fx_applied_texture(const char *name);
uint32_t gp_fx_applied_array(const char *name, uint32_t cols, uint32_t most, float *out);
int gp_fx_applied_register(const char *name);
int gp_fx_applied_vertex_register(const char *name);

gp_enh_options gp_enh;

/* What was really drawn, for the log: a setting that is on may still find nothing to work with. */
enum { RAN_AO, RAN_SHADOWS, RAN_GI, RAN_SSR, RAN_BLOOM, RAN_TONEMAP, RAN_SMAA, RAN_METALFX, RAN_VOLUME, RAN_TORCH, RAN_SMOKE, RAN_BLUR, RAN_PBR, RAN_METAL, RAN_FLASH, RAN_TEMPORAL, RAN_HANDS, RAN_FILLS, RAN_COUNT };
static uint32_t ran[RAN_COUNT], ran_frames;
static CFTimeInterval ran_since;
static void ran_report(bool scene, bool changed)
{
    if (changed) { memset(ran, 0, sizeof ran); ran_frames = 0; return; }
    if (!scene || ran_frames > 120) return;                                /* once after each change */
    if (++ran_frames == 20) ran_since = CACurrentMediaTime();               /* the first frames make textures and pipelines */
    if (ran_frames != 120) return;
    gp_log("graphics: drawn in 120 frames of the level: ambient occlusion %u, soft shadows of %u lights, indirect light %u, reflections %u, bloom %u, "
           "tone mapping %u, SMAA %u, MetalFX %u, light in the air of %u lights, flashlight shadows %u, lit smoke %u, motion blur %u, physically based light on %u surfaces and %u of metal, light of gunfire %u, temporal MetalFX %u, shadows on the weapon %u, shadows of %u fill lamps; %.1f ms per frame", ran[RAN_AO], ran[RAN_SHADOWS], ran[RAN_GI], ran[RAN_SSR], ran[RAN_BLOOM], ran[RAN_TONEMAP], ran[RAN_SMAA], ran[RAN_METALFX], ran[RAN_VOLUME], ran[RAN_TORCH], ran[RAN_SMOKE], ran[RAN_BLUR], ran[RAN_PBR], ran[RAN_METAL], ran[RAN_FLASH], ran[RAN_TEMPORAL], ran[RAN_HANDS], ran[RAN_FILLS], (CACurrentMediaTime() - ran_since) * 10.0);
}

/* ================================================================ settings */
#define OPTIONS 13
/* late: added after the first version. A profile saved before has no value for it, and the game then sets it to 0; so its Off is
   -1 in the menu (tools/options.py) and 0 means that the player never chose. HDR was off at first: hdr_off_value() in
   api_kernel32_io.c gives its Off the -1. */
static const struct { const char *variable, *name; int max, initial; int *value; bool late; } option[OPTIONS] = {
    { "MacToneMapping", "tonemap", 1, 1, &gp_enh.tonemap }, { "MacHDR", "hdr", 1, 1, &gp_enh.hdr, true },
    { "MacPCSS", "pcss", 3, 2, &gp_enh.pcss }, { "MacAmbientOcclusion", "ao", 3, 2, &gp_enh.ao },
    { "MacReflections", "ssr", 3, 2, &gp_enh.ssr, true }, { "MacBloom", "bloom", 3, 1, &gp_enh.bloom, true },
    { "MacLessBanding", "banding", 1, 1, &gp_enh.banding, true }, { "MacMetalFX", "metalfx", 100, -1, &gp_enh.metalfx, true },
    { "MacAntiAliasing", "smaa", 3, 2, &gp_enh.smaa, true }, { "MacIndirectLight", "gi", 3, 2, &gp_enh.gi, true },
    { "MacHDRPeak", "peak", 10000, 0, &gp_enh.peak }, { "MacHDRPaperWhite", "paper", 1000, 0, &gp_enh.paper },
    { "MacHDRCalibration", "calibration", 1, 0, &gp_enh.calibration },
};
static _Atomic int wanted[OPTIONS];
static int contact = 1, volumetric = 1;                    /* not in the game's menu: the launcher has them */
static int soft = 1, smoke = 1;                            /* always on; lit smoke goes with volumetric light */
static int blur = 1, calm = 1;                             /* always on: motion blur of what moves by itself, never of the camera; calm highlights */
static int pbr;                                            /* the launcher has it; off, as in the original */
static int textures = 1;                                   /* always */
static int hands = 1;                                      /* 1: the weapon has effects of its own; always on, developers can switch it off */
static float fill_dark = 0.2f;                           /* what a shadow leaves of a fill lamp */
/* bounce: the level's lamps make its shadows and its mood. Much more than this lights the shadows as if nothing stood in front of a lamp:
   at 17 they were five times as bright as in the original, and what a lamp shines on no brighter */
static float bounce_most = 4.5f, probes_most = 0.4f, fill_left = 1.0f, flat_left = 1.0f;       /* at the highest setting; developers can change them */
static int film_on = 3;                                    /* 1: grading, darker corners, grain; 2: depth of field; developers can switch them off */
static int swap_on = 1;                                    /* the game's flat light takes the shape of the indirect light; developers can switch it off */
static int walls_on = 1;                                   /* the light probes know the walls of the level; developers can switch it off */
static int stays = 1;                                      /* bounce light that stays: goes with indirect light; developers can switch it off */
static int torch_shadows = 1;                              /* always on, whatever the menu says; developers can switch it off */
static int gunfire;                                        /* the launcher has it; off, as in the original */
static int temporal_when = -1;                             /* developers: 0 or 1 whatever the menu says */
static int forced[OPTIONS] = { [0 ... OPTIONS - 1] = -1 };

const char *gp_enh_default(int index, int *value)
{
    if (index >= OPTIONS) return NULL;
    *value = option[index].initial;
    /* earlier versions had a MetalFX switch in the launcher that scaled the finished image to the window */
    if (option[index].value == &gp_enh.metalfx && [NSUserDefaults.standardUserDefaults boolForKey:@"MetalFX"]) *value = 100;
    return option[index].variable;
}

/* The options are console variables of the engine: the game's menu sets them and the player's profile keeps them. The
   calls are of the client interface (ILTClient): GetConsoleVariable(name), GetConsoleVariableFloat(variable) and
   SetConsoleVariableFloat(name, value). */
static gaddr addr_client;                                 /* the game's pointer to that interface; from the converter (hooks.txt) */
static uint32_t find_offset;                              /* differs between versions of the game (tools/hooks.py) */
void gp_enh_set_client(uint32_t address, uint32_t find) { addr_client = address; find_offset = find; }
bool gp_ds_surround(void);                                /* gp_dsound.m */
static void read_variables(void)
{
    static gaddr names;
    gp_thread *t = gp_current();
    gaddr client = addr_client && gp_module_by_name("GameClient.dll") ? rd32(addr_client) : 0;
    if (!client || !t) return;
    if (!names) {
        names = gp_heap_alloc(OPTIONS * 32, true);
        for (uint32_t i = 0; i < OPTIONS; i++) snprintf((char *)G(names + 32 * i), 32, "%s", option[i].variable);
    }
    gaddr table = rd32(client) + find_offset, find = rd32(table), value = rd32(table + 8), set = rd32(table + 12);
    for (uint32_t i = 0; i < OPTIONS; i++) {
        uint32_t name = names + 32 * i, var = gp_call_guest_this(t, find, client, 1, &name);
        if (!var) continue;
        gp_call_guest_this(t, value, client, 1, &var);
        double f = t->cpu._st[t->cpu._st_top & 7];         /* a float comes back on the x87 stack */
        t->cpu._st_top = (t->cpu._st_top + 1) & 7;
        int v = (int)lround(f);
        if (!v && option[i].late) {
            gp_enh_default((int)i, &v);
            float x = (float)v;
            uint32_t args[2] = { name };
            memcpy(&args[1], &x, 4);
            gp_call_guest_this(t, set, client, 2, args);
        }
        wanted[i] = v < 0 ? 0 : v > option[i].max ? option[i].max : v;
    }
    /* Sound in three dimensions: only with its "hardware" voices the game says where a sound is, and what the room is like. The menu's own
       switch for them is off in a new profile, and writes past the console; so this is said again now and then. */
    static const char *const sound[2] = { "SoundUseHWChannels", "SoundEnableEAXReverb" };
    static gaddr sound_names;
    static uint32_t said;
    if (!gp_ds_surround() || said++ % 64) return;
    if (!sound_names) {
        sound_names = gp_heap_alloc(2 * 32, true);
        for (uint32_t i = 0; i < 2; i++) snprintf((char *)G(sound_names + 32 * i), 32, "%s", sound[i]);
    }
    for (uint32_t i = 0; i < 2; i++) {
        const float one = 1;
        uint32_t args[2] = { sound_names + 32 * i };
        memcpy(&args[1], &one, 4);
        gp_call_guest_this(t, set, client, 2, args);
    }
}
static void take_options(void)
{
    const gp_enh_options old = gp_enh;
    for (int i = 0; i < OPTIONS; i++) *option[i].value = forced[i] >= 0 ? forced[i] : wanted[i];
    if (gp_enh.metalfx && gp_enh.metalfx < 34) gp_enh.metalfx = 34;       /* a third is the least that the scalers take */
    gp_enh.contact = contact; gp_enh.soft = soft;
    gp_enh.volumetric = volumetric && gp_enh.pcss;         /* its shadows are those of PCSS */
    gp_enh.smoke = smoke && gp_enh.volumetric;
    gp_enh.torch = torch_shadows;
    gp_enh.flash = gunfire && gp_enh.pcss;
    /* the third kind of anti-aliasing in the menu; where the Mac cannot do it, SMAA 2x stands in */
    gp_enh.temporal = gp_present_can_combine() && (temporal_when >= 0 ? temporal_when == 1 : gp_enh.smaa == 3);
    if (gp_enh.smaa == 3) gp_enh.smaa = 2;
    gp_enh.blur = blur < 0 || blur > 2 ? 0 : blur; gp_enh.calm = calm; gp_enh.pbr = pbr; gp_enh.textures = textures;
    if (!memcmp(&old, &gp_enh, sizeof old)) return;
    static const char *const level[4] = { "off", "low", "medium", "high" };
    gp_log("graphics: tone mapping %s, HDR %s (peak %d, paper white %d cd/m2; 0 = automatic), PCSS shadows %s, CORTAO ambient occlusion %s",
           gp_enh.tonemap ? "GT7" : "original", gp_enh.hdr ? "on" : "off", gp_enh.peak, gp_enh.paper, level[gp_enh.pcss], level[gp_enh.ao]);
    gp_log("graphics: reflections %s, bloom %s, less color banding %s, MetalFX %d%%", level[gp_enh.ssr], level[gp_enh.bloom], gp_enh.banding ? "on" : "off", gp_enh.metalfx);
    gp_log("graphics: indirect light %s, SMAA %s, contact shadows %s, volumetric light %s, flashlight shadows %s, motion blur %s, physically based light %s, sharper textures %s", level[gp_enh.gi], gp_enh.temporal ? "off (temporal MetalFX)" : gp_enh.smaa == 2 ? "2x" : gp_enh.smaa ? "1x" : "off",
           !gp_enh.contact ? "off" : gp_enh.pcss ? "on" : "off (they need PCSS)",
           !volumetric ? "off" : gp_enh.pcss ? "on" : "off (it needs PCSS)",
           gp_enh.torch ? "on" : "off", gp_enh.blur == 2 ? "of objects and camera" : gp_enh.blur ? "of objects" : "off", gp_enh.pbr ? "on" : "off", gp_enh.textures ? "on" : "off");
    gp_log("graphics: light of gunfire %s, temporal MetalFX %s", !gunfire ? "off" : gp_enh.pcss ? "on" : "off (it needs PCSS)", gp_enh.temporal ? "on" : "off");
}
void gp_enh_setup(void)
{
    contact = ![NSUserDefaults.standardUserDefaults boolForKey:@GP_CONTACT_KEY];
    if (getenv("GP_ENH_CONTACT")) contact = atoi(getenv("GP_ENH_CONTACT"));
    volumetric = ![NSUserDefaults.standardUserDefaults boolForKey:@GP_VOLUMETRIC_KEY];
    if (getenv("GP_ENH_VOLUMETRIC")) volumetric = atoi(getenv("GP_ENH_VOLUMETRIC"));
    if (getenv("GP_ENH_TORCH")) torch_shadows = atoi(getenv("GP_ENH_TORCH"));
    gunfire = [NSUserDefaults.standardUserDefaults boolForKey:@GP_FLASH_KEY];
    if (getenv("GP_ENH_FLASH")) gunfire = atoi(getenv("GP_ENH_FLASH"));
    if (getenv("GP_ENH_TEMPORAL")) temporal_when = atoi(getenv("GP_ENH_TEMPORAL"));
    pbr = [NSUserDefaults.standardUserDefaults boolForKey:@GP_PBR_KEY];
    if (getenv("GP_ENH_PBR")) pbr = atoi(getenv("GP_ENH_PBR"));
    if (getenv("GP_ENH_TEXTURES")) textures = atoi(getenv("GP_ENH_TEXTURES"));
    if (getenv("GP_ENH_BLUR")) blur = atoi(getenv("GP_ENH_BLUR"));
    if (getenv("GP_ENH_CALM")) calm = atoi(getenv("GP_ENH_CALM"));
    if (getenv("GP_ENH_SMOKE")) smoke = atoi(getenv("GP_ENH_SMOKE"));
    if (getenv("GP_ENH_SOFT")) soft = atoi(getenv("GP_ENH_SOFT"));
    for (int i = 0; i < OPTIONS; i++) {
        int initial;
        gp_enh_default(i, &initial);
        wanted[i] = initial < 0 ? 0 : initial;
        char env[32];
        snprintf(env, sizeof env, "GP_ENH_%s", option[i].name);
        for (char *c = env; *c; c++) if (*c >= 'a' && *c <= 'z') *c = (char)(*c - 32);
        if (getenv(env)) forced[i] = atoi(getenv(env));
    }
    take_options();
}
void gp_enh_override(const char *name, int value)
{
    if (!strcmp(name, "contact")) { contact = value; return; }
    if (!strcmp(name, "volumetric")) { volumetric = value; return; }
    if (!strcmp(name, "torch")) { torch_shadows = value; return; }
    if (!strcmp(name, "hands")) { hands = value; return; }
    if (!strcmp(name, "flash")) { gunfire = value; return; }
    if (!strcmp(name, "temporal")) { temporal_when = value; return; }
    if (!strcmp(name, "bounce")) { bounce_most = (float)value; return; }
    if (!strcmp(name, "probes")) { probes_most = 0.01f * (float)value; return; }
    if (!strcmp(name, "film")) { film_on = value; return; }
    if (!strcmp(name, "swap")) { swap_on = value != 0; return; }
    if (!strcmp(name, "walls")) { walls_on = value != 0; return; }
    if (!strcmp(name, "fill")) { fill_left = 0.01f * (float)value; return; }
    if (!strcmp(name, "filldark")) { fill_dark = 0.01f * (float)value; return; }
    if (!strcmp(name, "flat")) { flat_left = 0.01f * (float)value; return; }
    if (!strcmp(name, "stays")) { stays = value; return; }
    if (!strcmp(name, "pbr")) { pbr = value; return; }
    if (!strcmp(name, "textures")) { textures = value; return; }
    if (!strcmp(name, "blur")) { blur = value; return; }
    if (!strcmp(name, "calm")) { calm = value; return; }
    if (!strcmp(name, "smoke")) { smoke = value; return; }
    if (!strcmp(name, "soft")) { soft = value; return; }
    for (int i = 0; i < OPTIONS; i++) if (!strcmp(name, option[i].name)) { forced[i] = value; return; }
    gp_log("enh: no option \"%s\"", name);
}

/* ================================================================ Metal objects */
#pragma clang diagnostic ignored "-Wc23-extensions"          /* #embed */
static const char enhance_src[] = {
#embed "shaders/enhance.metal" suffix(,)
#embed "shaders/contact.metal" suffix(,)
#embed "shaders/probes.metal" suffix(,)
#embed "shaders/indirect.metal" suffix(,)
#embed "shaders/volumetric.metal" suffix(,)
#embed "shaders/lamps.metal" suffix(,)
#embed "shaders/smaa.metal" suffix(,)
#embed "shaders/blur.metal" suffix(,)
#embed "shaders/film.metal" suffix(, 0)
};
static const char cortao_src[] = {
#embed "../third_party/CORTAO/cortao.metal" suffix(, 0)
};
static id<MTLLibrary> lib_enhance, lib_cortao;
static id<MTL4ArgumentTable> ctable, vtable;

static id<MTLLibrary> library(const char *src, const char *what)
{
    NSError *e = nil;
    MTLCompileOptions *o = [MTLCompileOptions new];
    /* the shaders test for infinities and NaN, which the fast mode does not know. The safe mode costs twice the time. */
    o.mathMode = MTLMathModeRelaxed;
    id<MTLLibrary> l = [gp_mtl newLibraryWithSource:@(src) options:o error:&e];
    if (!l && lib_enhance) gp_log("reload of %s: %s", what, e.localizedDescription.UTF8String);
    else if (!l) gp_fatal("Metal compile of %s failed: %s", what, e.localizedDescription.UTF8String);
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
/* a kernel of either library by name; constant: function constant 0, negative: none */
static struct { const char *name; int constant; id<MTLComputePipelineState> p; } kernels[64];
static int nkernels;
static id<MTLComputePipelineState> kernel(const char *name, int constant)
{
    for (int i = 0; i < nkernels; i++) if (kernels[i].constant == constant && !strcmp(kernels[i].name, name)) return kernels[i].p;
    MTLFunctionConstantValues *cv = nil;
    if (constant >= 0) { const uint32_t v = (uint32_t)constant; cv = [MTLFunctionConstantValues new]; [cv setConstantValue:&v type:MTLDataTypeUInt atIndex:0]; }
    if (!strncmp(name, "ct_", 3) && !lib_cortao) lib_cortao = library(cortao_src, "cortao.metal");
    if (nkernels == 64) gp_fatal("too many compute pipelines");
    kernels[nkernels].name = name; kernels[nkernels].constant = constant;
    kernels[nkernels].p = compute(!strncmp(name, "ct_", 3) ? lib_cortao : lib_enhance, @(name), cv);
    return kernels[nkernels++].p;
}
static struct { char name[16]; MTLPixelFormat f; int mode; id<MTLRenderPipelineState> p; } fullscreen[64];
static int nfullscreen;
void gp_enh_reload(void)
{
    const char *dir = getenv("GP_SHADERS");
    if (!dir) return;
    NSMutableString *src = [NSMutableString new];
    for (NSString *f in @[ @"enhance", @"contact", @"probes", @"indirect", @"volumetric", @"lamps", @"smaa", @"blur" ]) {
        NSString *s = [NSString stringWithContentsOfFile:[NSString stringWithFormat:@"%s/%@.metal", dir, f] encoding:NSUTF8StringEncoding error:nil];
        if (!s) { gp_log("reload: no %s.metal", f.UTF8String); return; }
        [src appendString:s];
    }
    NSString *ct = [NSString stringWithContentsOfFile:[NSString stringWithFormat:@"%s/cortao.metal", dir] encoding:NSUTF8StringEncoding error:nil];
    id<MTLLibrary> l1 = library(src.UTF8String, "enhance.metal"), l2 = ct ? library(ct.UTF8String, "cortao.metal") : nil;
    if (!l1 || !l2) return;
    lib_enhance = l1; lib_cortao = l2;
    for (int i = 0; i < nkernels; i++) kernels[i].p = nil;
    for (int i = 0; i < nfullscreen; i++) fullscreen[i].p = nil;
    nkernels = nfullscreen = 0;
    gp_log("reload: done");
}
static void need_base(void)
{
    if (!lib_enhance) lib_enhance = library(enhance_src, "enhance.metal");
    if (ctable) return;
    MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new];
    d.maxBufferBindCount = 20; d.maxTextureBindCount = 12; d.supportAttributeStrides = YES; d.initializeBindings = YES;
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
static id<MTLTexture> layered(MTLPixelFormat f, NSUInteger w, NSUInteger h, NSUInteger layers, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = MTLTextureType2DArray; d.pixelFormat = f; d.width = w; d.height = h; d.arrayLength = layers;
    d.usage = usage; d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    if (!t) gp_fatal("Metal: cannot create a %lux%lu texture for the graphics enhancements", (unsigned long)w, (unsigned long)h);
    gp_residency_add(t);
    return t;
}
static id<MTLTexture> level_view(id<MTLTexture> t, NSUInteger level)
{
    id<MTLTexture> v = [t newTextureViewWithPixelFormat:t.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(level, 1) slices:NSMakeRange(0, 1)];
    if (!v) gp_fatal("Metal: cannot view a mip level");
    gp_residency_add(v);
    return v;
}
static void drop(id<MTLTexture> __strong *t) { if (*t) gp_d3d9_release_texture_later(*t); *t = nil; }
static void between_dispatches(id<MTL4ComputeCommandEncoder> ce)
{
    [ce barrierAfterEncoderStages:MTLStageDispatch beforeEncoderStages:MTLStageDispatch visibilityOptions:MTL4VisibilityOptionDevice];
}

/* a full-screen triangle into `dst`; fragment texture 0 = src, more textures by bind_extra(), buffer 0 = constants.
   OVER: the shader reads the pixel it replaces ([[color(0)]]). */
enum { REPLACE, MULTIPLY, ADD, OVER };
static void bind_extra(NSUInteger index, id<MTLTexture> t) { need_base(); [ctable setTexture:t.gpuResourceID atIndex:index]; }
static void full_screen(NSString *fragment, id<MTLTexture> src, id<MTLTexture> dst, int mode, const void *constants, uint32_t bytes)
{
    need_base();
    id<MTLRenderPipelineState> p = nil;
    for (int i = 0; i < nfullscreen; i++) if (fullscreen[i].f == dst.pixelFormat && fullscreen[i].mode == mode && !strcmp(fullscreen[i].name, fragment.UTF8String)) p = fullscreen[i].p;
    if (!p) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib_enhance newFunctionWithName:@"full_vs"];
        d.fragmentFunction = [lib_enhance newFunctionWithName:fragment];
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
        c.pixelFormat = dst.pixelFormat;
        if (mode == MULTIPLY || mode == ADD) {
            c.blendingEnabled = YES;
            c.sourceRGBBlendFactor = mode == ADD ? MTLBlendFactorOne : MTLBlendFactorZero;
            c.destinationRGBBlendFactor = mode == ADD ? MTLBlendFactorOne : MTLBlendFactorSourceColor;
            c.sourceAlphaBlendFactor = MTLBlendFactorZero; c.destinationAlphaBlendFactor = MTLBlendFactorOne;
        }
        NSError *e = nil;
        p = [gp_mtl newRenderPipelineStateWithDescriptor:d error:&e];
        if (!p) gp_fatal("pipeline %s: %s", fragment.UTF8String, e.localizedDescription.UTF8String);
        if (nfullscreen == 64) gp_fatal("too many full-screen pipelines");
        const int x = nfullscreen++;
        snprintf(fullscreen[x].name, sizeof fullscreen[x].name, "%s", fragment.UTF8String);
        fullscreen[x].f = dst.pixelFormat; fullscreen[x].mode = mode; fullscreen[x].p = p;
    }
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = mode == REPLACE ? MTLLoadActionDontCare : MTLLoadActionLoad;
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
    gp_gputime_mark(sel_registerName(fragment.UTF8String) ? sel_getName(sel_registerName(fragment.UTF8String)) : "");
    D.pass_invalid = true;
}

/* for screenshots; GP_SHOT_SCALE=0.25 shows values up to 4.0 */
void gp_enh_copy(id<MTLTexture> from, id<MTLTexture> to)
{
    const char *e = getenv("GP_SHOT_SCALE");
    float scale = e ? (float)atof(e) : 1.0f;
    full_screen(@"copy_fs", from, to, REPLACE, &scale, sizeof scale);
}

/* ================================================================ views and matrices */
/* A view: what the game draws between two clears of the back buffer's depth. The sky, the world and the weapon in the
   player's hands are separate views. */
typedef struct { float m[16]; int votes; } vote;
static struct {
    int index;                        /* of the view in this frame */
    bool material;                    /* the material targets hold this view */
    bool motion;                      /* the motion of the world is known */
    bool geometry;                    /* the geometry texture holds this view */
    bool opaque_kept;                 /* opaque_scene is of this frame */
    bool held;                        /* the weapon or the arms are in the material targets */
    bool glow_clear;                  /* glow_sum is of this frame */
    bool glow;                        /* there is light in the air that is not on the scene yet */
    int ambient;                      /* opaque draws so far */
    bool based;                       /* scene_base is of this image */
    bool filled;                      /* scene_unfilled is of this image: the fill lamps are being drawn, after all others */
    bool soft;                        /* scene_soft is of this image */
    bool ambient_done;                /* all of them are there: the lamps come next */
    int vote;                         /* of the last opaque draw, or -1 */
    int best, best_ambient;           /* the view with the most opaque draws in this frame */
    int main;                         /* ... in the last frame: the world */
    bool opaque_done, scene, mapped;  /* scene: something was drawn in 3D; mapped: tone mapping is done */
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
    view.vote = -1;
    if (!gp_fx_applied_param("mObjectToClip", 4, 4, m)) return;
    for (int i = 0; i < view.nvotes; i++) if (!memcmp(view.votes[i].m, m, sizeof m)) { view.votes[i].votes++; view.vote = i; return; }
    if (view.nvotes < 24) { view.vote = view.nvotes; memcpy(view.votes[view.nvotes].m, m, sizeof m); view.votes[view.nvotes++].votes = 1; }
}
static int world_vote(void)
{
    int best = -1;
    for (int i = 0; i < view.nvotes; i++) if (best < 0 || view.votes[i].votes > view.votes[best].votes) best = i;
    return best;
}
static const float *world_matrix(void) { const int best = world_vote(); return best >= 0 ? view.votes[best].m : NULL; }
static bool world_camera(camera *c)
{
    const float *m = world_matrix();
    return m && camera_of(m, c);
}

/* The world's camera in this frame, and where it was in the last one. Asked for while the world is the current view. */
static uint32_t frame_number;
static struct { uint32_t frame; bool ok, valid; camera c; float prev[4][4]; } world;    /* prev: view space -> clip space of the last frame */
static bool world_update(void)
{
    static float last[16];
    static uint32_t last_frame;
    if (world.frame == frame_number + 1) return world.ok;
    world.frame = frame_number + 1;
    world.ok = world_camera(&world.c);
    if (!world.ok) return false;
    const camera *c = &world.c;
    world.valid = last_frame && last_frame == frame_number;
    if (!world.valid) memcpy(last, world_matrix(), sizeof last);
    const double s2 = c->r[2][0] * c->r[2][0] + c->r[2][1] * c->r[2][1] + c->r[2][2] * c->r[2][2];
    for (int i = 0; i < 4; i++) {                         /* last * inverse(view) */
        double t = last[4 * i + 3];
        for (int j = 0; j < 3; j++) {
            double x = (last[4 * i] * c->r[j][0] + last[4 * i + 1] * c->r[j][1] + last[4 * i + 2] * c->r[j][2]) / s2;
            world.prev[i][j] = (float)x; t -= x * c->t[j];
        }
        world.prev[i][3] = (float)t;
    }
    memcpy(last, world_matrix(), sizeof last);
    last_frame = frame_number + 1;
    return true;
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

/* ================================================================ geometry: normal and depth, read by the passes below */
static id<MTLTexture> geometry, geometry_level[4], geometry_was, geometry_was_level[4];      /* was: of the last frame */
static uint32_t geometry_frame, geometry_was_frame;        /* frame_number + 1 when they were made */
static void need_geometry(const camera *c)
{
    if (view.geometry) return;
    view.geometry = true;
    need_base();
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.ds);
    const NSUInteger w = bb->tex.width, h = bb->tex.height, tw = (w + 7) & ~7ul, th = (h + 7) & ~7ul;      /* whole pixels in every level */
    if (geometry_frame != frame_number + 1) {
        id<MTLTexture> t = geometry; geometry = geometry_was; geometry_was = t;
        for (int i = 0; i < 4; i++) { t = geometry_level[i]; geometry_level[i] = geometry_was_level[i]; geometry_was_level[i] = t; }
        geometry_was_frame = geometry_frame; geometry_frame = frame_number + 1;
        if (geometry_was && (geometry_was.width != tw || geometry_was.height != th)) { for (int i = 0; i < 4; i++) drop(&geometry_was_level[i]); drop(&geometry_was); }
    }
    if (geometry && (geometry.width != tw || geometry.height != th)) { for (int i = 0; i < 4; i++) drop(&geometry_level[i]); drop(&geometry); }
    if (!geometry) {
        geometry = texture(MTLTextureType2D, MTLPixelFormatRG32Uint, tw, th, 4, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        for (NSUInteger i = 0; i < 4; i++) geometry_level[i] = level_view(geometry, i);
    }
    struct { float proj[4]; uint32_t size[2], pad[2]; } k = { { (float)c->px, (float)c->py, (float)c->a, (float)c->b }, { (uint32_t)w, (uint32_t)h }, { 0 } };
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ctable setTexture:ds->tex.gpuResourceID atIndex:0];
    for (NSUInteger i = 0; i < 4; i++) [ctable setTexture:geometry_level[i].gpuResourceID atIndex:1 + i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("geo_prep", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [ce endEncoding];
    gp_gputime_mark("geo_prep");
    D.pass_invalid = true;
}

/* ================================================================ PCSS */
#define MAX_CASTERS 2048
static struct {
    gp_enh_draw *casters; int n;      /* of the current light */
    bool directional, ready, usable;  /* ready: the mask holds this light; usable: the light's position is known */
    double light[3], range;           /* point light in view space; radius of influence */
    bool torch, flash;                /* the flashlight; gunfire, whose shadows come from the same surfaces */
    camera cam;
    bool open, volumes, blurless;     /* open: since the stencil was cleared no light was drawn; volumes: some went into the stencil;
                                         blurless: the game's blur of the stencil was left out */
} light;
static id<MTLTexture> mask, found, tiles, contact_mask, cube_map, flat_map, torch_map;
/* the shadows of the flashlight (torch_light) */
static struct {
    gp_enh_draw *casters; int n;      /* the opaque surfaces of the world in this frame */
    bool casts;                       /* the surface about to be drawn is one */
    bool ready;                       /* the mask holds the flashlight */
    int reg;                          /* of the draw about to come, when it is the flashlight's: the constant with the light's place, */
    float place[4];                   /* and where the hand is, in object space */
    double ahead[3], half, hand[3];   /* the axis of the beam in view space, the tangent of half its angle, and the way from the game's light to the hand */
    id<MTLTexture> beam; uint32_t beam_of;
    uint32_t seen;                    /* the last frame in which it was on */
} torch = { .reg = -1 };
static double dot3d(const double a[3], const double b[3]) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }

/* the constants of the layered caster pass: gp_sm.c, struct sm_shadow */
typedef struct { float m[3][4]; float near, far; uint32_t directional, faces; } caster_constants;
typedef struct {
    float proj[4], m[3][4];
    float near, far, range, light;
    uint32_t origin[2], size[2];
    uint32_t blockers, taps; float texel, limit;
    float unit[4];
    uint32_t last[2]; float shift[2];
    uint32_t contact, frame; float slack, focus;
} mask_constants;

static void light_reset(void) { light.n = 0; light.ready = light.usable = light.open = light.volumes = light.blurless = false; }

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

/* The cube faces that the visible part of the light's sphere lies in: only there the mask reads the map. rect: pixels; returns
   their number, faces: 3 bits for each. */
static uint32_t visible_faces(const int32_t rect[4], uint32_t w, uint32_t h, double v2l[3][4], double wide, uint32_t *faces)
{
    static const int8_t axis[6][3][3] = {                  /* major axis, and the two beside it */
        { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } }, { { -1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } }, { { 0, 1, 0 }, { 1, 0, 0 }, { 0, 0, 1 } },
        { { 0, -1, 0 }, { 1, 0, 0 }, { 0, 0, 1 } }, { { 0, 0, 1 }, { 1, 0, 0 }, { 0, 1, 0 } }, { { 0, 0, -1 }, { 1, 0, 0 }, { 0, 1, 0 } } };
    const double slope = (1.0 + wide) / fmax(1.0 - wide, 0.05);                 /* the filter reaches over the edge of a face */
    double p[8][3];
    for (int i = 0; i < 8; i++) {                         /* the part of the view between the light's nearest and farthest depth */
        const double x = (i & 1 ? rect[2] + 2 : rect[0] - 2) * 2.0 / w - 1.0, y = 1.0 - (i & 2 ? rect[3] + 2 : rect[1] - 2) * 2.0 / h;
        const double z = i & 4 ? fmax(light.light[2] + light.range, 1.0) : fmax(light.light[2] - light.range, 0.0);
        const double v[3] = { x * z / light.cam.px, y * z / light.cam.py, z };
        for (int j = 0; j < 3; j++) p[i][j] = v2l[j][0] * v[0] + v2l[j][1] * v[1] + v2l[j][2] * v[2] + v2l[j][3];
    }
    uint32_t n = 0;
    *faces = 0;
    for (uint32_t f = 0; f < 6; f++) {
        bool outside = false;
        for (int plane = 0; plane < 4 && !outside; plane++) {
            const int8_t *side = axis[f][1 + plane / 2];
            const double sign = plane & 1 ? -1.0 : 1.0;
            outside = true;
            for (int i = 0; i < 8 && outside; i++) {
                const double major = axis[f][0][0] * p[i][0] + axis[f][0][1] * p[i][1] + axis[f][0][2] * p[i][2];
                outside = sign * (side[0] * p[i][0] + side[1] * p[i][1] + side[2] * p[i][2]) > slope * major;
            }
        }
        if (!outside) *faces |= f << (3 * n++);
    }
    return n;
}

/* Bend Studio's contact shadows of the current light, inside the rectangle, into contact_mask */
static void contact_shadows(id<MTL4ComputeCommandEncoder> ce, const int32_t rect[4], uint32_t w, uint32_t h, double v2l[3][4])
{
    struct { float light[4]; int32_t offset[2]; float thickness, bilinear, contrast, fade_start, fade_end, tiled; float proj[4]; int32_t rect[4]; } k = {
        .thickness = 0.005f, .bilinear = 0.02f, .contrast = 4.0f, .fade_start = 1500.0f, .fade_end = 3000.0f,
        .tiled = !light.directional, .rect = { rect[0], rect[1], rect[2], rect[3] },
        .proj = { (float)light.cam.px, (float)light.cam.py, (float)light.cam.a, (float)light.cam.b } };
    _Static_assert(sizeof k == 80, "differs from struct SS of contact.metal");
    /* the light's place, or the direction to it: its depth axis points away from the light */
    const double *l = light.directional ? (const double[3]){ -v2l[2][0], -v2l[2][1], -v2l[2][2] } : light.light;
    const float clip[4] = { (float)(light.cam.px * l[0]), (float)(light.cam.py * l[1]), (float)(light.cam.a * l[2] + (light.directional ? 0 : light.cam.b)), (float)l[2] };
    gp_contact_dispatch list[GP_CONTACT_MOST];
    const int n = gp_contact_dispatches(clip, (int)w, (int)h, rect, k.light, list);
    [ctable setTexture:gp_res_at(D.ds)->tex.gpuResourceID atIndex:0];
    [ctable setTexture:contact_mask.gpuResourceID atIndex:1];
    [ctable setTexture:tiles.gpuResourceID atIndex:2];
    [ce setComputePipelineState:kernel("sss_main", -1)];
    [ce setThreadgroupMemoryLength:64 atIndex:1];
    [ce setThreadgroupMemoryLength:GP_CONTACT_WAVE * 2 * sizeof(float) atIndex:0];
    for (int i = 0; i < n; i++) {
        memcpy(k.offset, list[i].offset, sizeof k.offset);
        [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
        [ce setArgumentTable:ctable];
        [ce dispatchThreadgroups:MTLSizeMake((NSUInteger)list[i].groups[0], (NSUInteger)list[i].groups[1], (NSUInteger)list[i].groups[2])
           threadsPerThreadgroup:MTLSizeMake(GP_CONTACT_WAVE, 1, 1)];
    }
}

/* ---------------------------------------------------------------- volumetric light (shaders/volumetric.metal) */
enum { V_POINT, V_SPOT, V_CUBE, V_BOX };
typedef struct {
    float proj[4], map[3][4], tex[4][4], light[4], color[4];
    uint32_t size[2], origin[2];
    float near, far, texel; uint32_t kind;
    uint32_t shadow, steps; float hands, stride;
} volume_constants;                                       /* struct VL of volumetric.metal */
_Static_assert(sizeof(volume_constants) == 208, "volume_constants differs from the shader's struct");
static id<MTLTexture> glow_sum, glow_map;                 /* the light in the air, a quarter of the screen each way */
static struct { float at[4]; int kind; } glowing[64];     /* the lights of this frame that are in it */
static int nglowing;
#define IN_HANDS 60.0f                                    /* a light so close to the camera is the player's */

/* object-to-X matrix (rows) of the drawn object, taken through its camera: view space -> X */
static void from_view(const float *o2x, int rows, int cols, const camera *c, float out[][4])
{
    const double s2 = c->r[2][0] * c->r[2][0] + c->r[2][1] * c->r[2][1] + c->r[2][2] * c->r[2][2];
    for (int i = 0; i < rows; i++) {
        double t = cols > 3 ? o2x[cols * i + 3] : 0;
        for (int j = 0; j < 3; j++) {
            const double x = (o2x[cols * i] * c->r[j][0] + o2x[cols * i + 1] * c->r[j][1] + o2x[cols * i + 2] * c->r[j][2]) / s2;
            out[i][j] = (float)x; t -= x * c->t[j];
        }
        out[i][3] = (float)t;
    }
}
static id<MTLTexture> light_image(const char *name, MTLTextureType type)
{
    const gaddr a = gp_fx_applied_texture(name);
    gp_res *r = a ? gp_res_at(rd32(a + 8)) : NULL;
    return r && r->tex && r->tex.textureType == type ? r->tex : nil;
}
/* the textures of the frame's light in the air; a barrier has to follow */
static void clear_glow(id<MTL4ComputeCommandEncoder> ce)
{
    if (view.glow_clear) return;
    view.glow_clear = true;
    gp_res *bb = gp_res_at(D.backbuffer);
    const NSUInteger w = (bb->tex.width + 3) / 4, h = (bb->tex.height + 3) / 4;
    if (glow_sum && (glow_sum.width != w || glow_sum.height != h)) { drop(&glow_sum); drop(&glow_map); }
    if (!glow_sum) {
        glow_sum = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        glow_map = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    }
    [ce setArgumentTable:ctable];
    [ctable setTexture:glow_sum.gpuResourceID atIndex:0];
    [ce setComputePipelineState:kernel("vol_clear", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}
/* the pixels that the light may reach: its scissor rectangle; false: none */
static bool light_rect(int32_t rect[4])
{
    gp_res *bb = gp_res_at(D.backbuffer);
    rect[0] = rect[1] = 0; rect[2] = (int32_t)bb->tex.width; rect[3] = (int32_t)bb->tex.height;
    if (D.rs[174]) {
        const d3d_rect s = gp_d3d9_target_rect(D.scissor);
        rect[0] = MAX(rect[0], s.l); rect[1] = MAX(rect[1], s.t); rect[2] = MIN(rect[2], s.r); rect[3] = MIN(rect[3], s.b);
    }
    return rect[2] > rect[0] && rect[3] > rect[1];
}
typedef struct { volume_constants k; id<MTLTexture> image, around, fall, map; int32_t rect[4]; float extent; } volume;
static const char *const volume_names[4] = { "Point", "SpotProjector", "CubeProjector", "Directional" };
/* The light whose surface is about to be drawn. map: its shadow map, nil: it has none; rect: the pixels that it may reach. */
static bool light_volume(volume *v, const int32_t rect[4], id<MTLTexture> map, const mask_constants *m)
{
    *v = (volume){0};
    volume_constants k = {0};
    float o2c[16], o2x[16], p[3], inv, color[3];
    camera c;
    while (k.kind < 4 && strcmp(gp_fx_last_technique, volume_names[k.kind])) k.kind++;
    if (k.kind == 4 || !gp_fx_applied_param("mObjectToClip", 4, 4, o2c) || !camera_of(o2c, &c) || !gp_fx_applied_param("vObjectLightColor", 1, 3, color)) return false;
    if (k.kind == V_BOX) {
        if (!(v->image = light_image("tDirectional_Projection", MTLTextureType2D)) || !(v->fall = light_image("tDirectional_Attenuation", MTLTextureType2D)) ||
            !gp_fx_applied_param("mDirectional_ObjectToTex", 4, 4, o2x)) return false;
        from_view(o2x, 3, 4, &c, k.map);
        for (int i = 0; i < 3; i++) v->extent = fmaxf(v->extent, 1.0f / sqrtf(k.map[i][0] * k.map[i][0] + k.map[i][1] * k.map[i][1] + k.map[i][2] * k.map[i][2]));
        for (int i = 0; i < 3; i++) k.light[i] = k.map[i][3] * v->extent;      /* only to tell it from other lights */
        k.light[3] = v->extent;
    } else {
        if (!gp_fx_applied_param("vObjectSpaceLightPos", 1, 3, p) || !gp_fx_applied_param("fInvLightRadius", 1, 1, &inv) || !(inv > 0)) return false;
        for (int i = 0; i < 3; i++) k.light[i] = (float)(c.r[i][0] * p[0] + c.r[i][1] * p[1] + c.r[i][2] * p[2] + c.t[i]);
        k.light[3] = v->extent = 1.0f / inv;
        k.hands = k.light[0] * k.light[0] + k.light[1] * k.light[1] + k.light[2] * k.light[2] < IN_HANDS * IN_HANDS;
    }
    if (k.kind == V_SPOT) {
        if (!(v->image = light_image("tSpotProjector_LightMap", MTLTextureType2D)) || !gp_fx_applied_param("mSpotProjector_LightTransform", 4, 4, o2x)) return false;
        if (k.hands > 0 && torch.beam) v->image = torch.beam;
        from_view(o2x, 4, 4, &c, k.tex);
    } else if (k.kind == V_CUBE) {
        if (!(v->around = light_image("tCubeProjector_LightMap", MTLTextureTypeCube)) || !gp_fx_applied_param("mCubeProjector_LightTransform", 3, 4, o2x)) return false;
        from_view(o2x, 3, 4, &c, k.tex);
    }
    if (m) {
        memcpy(k.map, m->m, sizeof k.map); k.near = m->near; k.far = m->far; k.texel = m->texel;
        if (k.hands > 0 && m->focus > 1) { k.hands = 1 / m->focus; for (int i = 0; i < 2; i++) for (int j = 0; j < 4; j++) k.map[i][j] *= m->focus; }
    }
    else if (k.kind != V_BOX) for (int i = 0; i < 3; i++) { k.map[i][i] = 1; k.map[i][3] = -k.light[i]; }
    k.shadow = map != nil;
    for (int i = 0; i < 3; i++) k.color[i] = color[i];
    k.proj[0] = (float)c.px; k.proj[1] = (float)c.py; k.proj[2] = (float)c.a; k.proj[3] = (float)c.b;
    gp_res *bb = gp_res_at(D.backbuffer);
    k.size[0] = (uint32_t)bb->tex.width; k.size[1] = (uint32_t)bb->tex.height;
    v->k = k; v->map = map;
    memcpy(v->rect, rect, sizeof v->rect);
    if (gp_debug_tracing()) gp_log("T light %s%s at %.0f %.0f %.0f radius %.0f color %.2f %.2f %.2f rect %d,%d %d,%d", volume_names[k.kind], map ? " with shadows" : "", k.light[0], k.light[1], k.light[2], k.light[3],
                                   color[0], color[1], color[2], rect[0], rect[1], rect[2], rect[3]);
    return true;
}
/* the constants and textures 0 to 6 of vol_march and smoke_light */
static void bind_volume(const volume *v, id<MTLTexture> into)
{
    static id<MTLTexture> none_2d, none_cube, no_map, no_cube_map;        /* every slot holds a texture of its type */
    if (!none_2d) {
        none_2d = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, 1, 1, 1, MTLTextureUsageShaderRead);
        none_cube = texture(MTLTextureTypeCube, MTLPixelFormatR8Unorm, 1, 1, 1, MTLTextureUsageShaderRead);
        no_map = texture(MTLTextureType2D, GP_ENH_MAP_FORMAT, 1, 1, 1, MTLTextureUsageShaderRead);
        no_cube_map = texture(MTLTextureTypeCube, GP_ENH_MAP_FORMAT, 1, 1, 1, MTLTextureUsageShaderRead);
    }
    const bool box = v->k.kind == V_BOX;
    [ctable setAddress:gp_transient(&v->k, sizeof v->k, 256, NULL) atIndex:0];
    id<MTLTexture> const t[7] = { geometry, into, v->map && !box ? v->map : no_cube_map, v->map && box ? v->map : no_map,
                                  v->image ? v->image : none_2d, v->around ? v->around : none_cube, v->fall ? v->fall : none_2d };
    for (NSUInteger i = 0; i < 7; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
}
/* the light in the air, after clear_glow() and a barrier, with the scene's depth in `geometry` */
static void volumetric_light(id<MTL4ComputeCommandEncoder> ce, const volume *light_)
{
    static const float strength[4] = { 0.000044f, 0.000066f, 0.000044f, 0.00009f }, in_hands = 0.00005f;
    volume v = *light_;
    /* The sun and the fill lights of a landscape are no beams: over such distances the glow would cover the sky. */
    if (v.extent > 6000) return;
    if (nglowing < 64) { memcpy(glowing[nglowing].at, v.k.light, sizeof v.k.light); glowing[nglowing++].kind = (int)v.k.kind; }
    v.k.steps = 20; v.k.stride = 40.0f;
    v.k.color[3] = v.k.hands > 0 ? in_hands : strength[v.k.kind] * fminf(1, 1500 / v.extent) * fminf(1, (6000 - v.extent) / 3000);
    const NSUInteger w = glow_sum.width, h = glow_sum.height;
    view.glow = true;
    [ce setArgumentTable:ctable];
    const uint32_t x0 = (uint32_t)v.rect[0] / 4, y0 = (uint32_t)v.rect[1] / 4;
    v.k.origin[0] = x0; v.k.origin[1] = y0;
    bind_volume(&v, glow_sum);
    [ce setComputePipelineState:kernel("vol_march", -1)];
    [ce dispatchThreads:MTLSizeMake(MIN(((uint32_t)v.rect[2] + 3) / 4, w) - x0, MIN(((uint32_t)v.rect[3] + 3) / 4, h) - y0, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    ran[RAN_VOLUME]++;
}

/* ---------------------------------------------------------------- lit smoke */
#define SMOKE_W 96
#define SMOKE_H 54
#define SMOKE_D 48
static struct {
    id<MTLTexture> grid;
    uint32_t seen;                    /* the last frame with smoke in it */
    bool clear, filled;               /* the grid is of this frame; ... and has all of its lights */
    volume plain[64]; int n;          /* the lights without shadows of this frame */
    float at[128][4]; int nat;        /* all lights so far, as a light comes with each surface */
} smoke_state;
/* only while there is smoke: from the second frame of the first puff on */
static bool smoke_wanted(void) { return gp_enh.smoke && smoke_state.seen && frame_number - smoke_state.seen < 60 && view.index == view.main; }
static bool smoke_new_light(const float at[4])
{
    for (int i = 0; i < smoke_state.nat; i++) {
        const float *o = smoke_state.at[i];
        if (fabsf(o[0] - at[0]) + fabsf(o[1] - at[1]) + fabsf(o[2] - at[2]) < 2 && fabsf(o[3] / at[3] - 1) < 0.02f) return false;
    }
    if (smoke_state.nat == 128) return false;
    memcpy(smoke_state.at[smoke_state.nat++], at, 4 * sizeof(float));
    return true;
}
/* a barrier has to follow */
static void clear_smoke(id<MTL4ComputeCommandEncoder> ce)
{
    if (smoke_state.clear) return;
    smoke_state.clear = true;
    if (!smoke_state.grid) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = MTLTextureType3D; d.pixelFormat = MTLPixelFormatRGBA16Float; d.width = SMOKE_W; d.height = SMOKE_H; d.depth = SMOKE_D;
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; d.storageMode = MTLStorageModePrivate;
        smoke_state.grid = [gp_mtl newTextureWithDescriptor:d];
        if (!smoke_state.grid) gp_fatal("Metal: cannot create the light grid of the smoke");
        gp_residency_add(smoke_state.grid);
    }
    [ctable setTexture:smoke_state.grid.gpuResourceID atIndex:0];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("smoke_clear", -1)];
    [ce dispatchThreads:MTLSizeMake(SMOKE_W, SMOKE_H, SMOKE_D) threadsPerThreadgroup:MTLSizeMake(4, 4, 4)];
}
static uint32_t smoke_slice(float z) { const float s = log2f(fmaxf(z, 16) / 16) / 8 * SMOKE_D; return s > SMOKE_D ? SMOKE_D : (uint32_t)s; }
/* one light into the grid, after clear_smoke() and a barrier */
static void light_smoke(id<MTL4ComputeCommandEncoder> ce, const volume *light_)
{
    volume v = *light_;
    const uint32_t *size = v.k.size;
    const uint32_t x0 = (uint32_t)v.rect[0] * SMOKE_W / size[0], x1 = MIN(((uint32_t)v.rect[2] * SMOKE_W + size[0] - 1) / size[0], SMOKE_W);
    const uint32_t y0 = (uint32_t)v.rect[1] * SMOKE_H / size[1], y1 = MIN(((uint32_t)v.rect[3] * SMOKE_H + size[1] - 1) / size[1], SMOKE_H);
    uint32_t z0 = 0, z1 = SMOKE_D;
    if (v.k.kind != V_BOX) { z0 = smoke_slice(v.k.light[2] - v.k.light[3]); z1 = MIN(smoke_slice(v.k.light[2] + v.k.light[3]) + 1, SMOKE_D); }
    if (x1 <= x0 || y1 <= y0 || z1 <= z0) return;
    v.k.origin[0] = x0; v.k.origin[1] = y0; v.k.steps = z0;
    bind_volume(&v, smoke_state.grid);
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("smoke_light", -1)];
    [ce dispatchThreads:MTLSizeMake(x1 - x0, y1 - y0, z1 - z0) threadsPerThreadgroup:MTLSizeMake(4, 4, 4)];
}
/* a light without shadows whose surface is about to be drawn */
static void smoke_plain_light(void)
{
    if (!smoke_wanted() || smoke_state.n == 64 || !on_backbuffer()) return;
    int32_t rect[4];
    if (!light_rect(rect)) return;
    volume *v = &smoke_state.plain[smoke_state.n];
    if (light_volume(v, rect, nil, NULL) && smoke_new_light(v->k.light)) smoke_state.n++;
}
/* before the first translucent surface: the lights without shadows */
static void finish_smoke(void)
{
    if (!smoke_wanted() || smoke_state.filled) return;
    smoke_state.filled = true;
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    clear_smoke(ce);
    for (int i = 0; i < smoke_state.n; i++) { between_dispatches(ce); light_smoke(ce, &smoke_state.plain[i]); }
    [ce endEncoding];
    gp_gputime_mark("smoke_light");
    D.pass_invalid = true;
    ran[RAN_SMOKE]++;
}
static void smoke_frame_start(void)
{
    for (int i = 0; i < smoke_state.n; i++) smoke_state.plain[i] = (volume){0};
    smoke_state.n = smoke_state.nat = 0;
    smoke_state.clear = smoke_state.filled = false;
}
id<MTLTexture> gp_enh_smoke_light(void)
{
    if (!gp_enh.smoke || D.rs[19] != 5 || D.rs[20] != 6) return nil;       /* what adds to the scene is fire, sparks and glows */
    smoke_state.seen = frame_number;
    return smoke_state.filled ? smoke_state.grid : nil;
}
/* a light without shadows; most of them are lamps of other rooms whose light the walls do not stop, so only beams count */
static void plain_light(void)
{
    float m[16], p[3], inv;
    camera c;
    if (view.index != view.main || strcmp(gp_fx_last_technique, "SpotProjector") || !on_backbuffer() || !gp_fx_applied_param("mObjectToClip", 4, 4, m) || !camera_of(m, &c) ||
        !gp_fx_applied_param("vObjectSpaceLightPos", 1, 3, p) || !gp_fx_applied_param("fInvLightRadius", 1, 1, &inv) || !(inv > 0)) return;
    float at[3];
    for (int i = 0; i < 3; i++) at[i] = (float)(c.r[i][0] * p[0] + c.r[i][1] * p[1] + c.r[i][2] * p[2] + c.t[i]);
    for (int i = 0; i < nglowing; i++)
        if (glowing[i].kind != V_BOX && fabsf(glowing[i].at[0] - at[0]) + fabsf(glowing[i].at[1] - at[1]) + fabsf(glowing[i].at[2] - at[2]) < 2 && fabsf(glowing[i].at[3] * inv - 1) < 0.02f) return;
    if (nglowing == 64) return;
    int32_t rect[4];
    volume v;
    if (!light_rect(rect) || !light_volume(&v, rect, nil, NULL)) return;
    need_geometry(&c);
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    clear_glow(ce);
    between_dispatches(ce);
    volumetric_light(ce, &v);
    [ce endEncoding];
    gp_gputime_mark("vol_march");
    D.pass_invalid = true;
}
static void blur_glow(id<MTL4ComputeCommandEncoder> ce)
{
    id<MTLTexture> const t[3] = { geometry, glow_sum, glow_map };
    for (NSUInteger i = 0; i < 3; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("vol_blur", -1)];
    [ce dispatchThreads:MTLSizeMake(glow_sum.width, glow_sum.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}
/* before the first translucent surface: the light in the air onto the scene, if surface_effects() has not done it */
static void apply_volumetric(void)
{
    if (!view.glow) return;
    view.glow = false;
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    blur_glow(ce);
    [ce endEncoding];
    gp_gputime_mark("vol_blur");
    bind_extra(1, geometry);
    full_screen(@"vol_apply_fs", glow_map, gp_res_at(D.backbuffer)->tex, OVER, NULL, 0);
}

#define TORCH_NEAR 40.0f
/* The game holds the flashlight almost at the eye, which sees no shadows from there. They fall as from a hand below and beside it:
   view space, still inside the space that the player takes up. */
/* ================================================================ between the ambient light and the lamps (shaders/lamps.metal) */
typedef struct {
    float proj[4], prev[4][4];
    uint32_t size[2], half_size[2];
    int32_t rect[4], rect_was[4];
    uint32_t valid, count; float pad; uint32_t on;
    float dark[8];
} between_constants;                                      /* struct LM of lamps.metal */
_Static_assert(sizeof(between_constants) == 176, "between_constants differs from the shader's struct");
static between_constants between(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    const uint32_t w = (uint32_t)bb->tex.width, h = (uint32_t)bb->tex.height;
    between_constants k = { .proj = { (float)world.c.px, (float)world.c.py, (float)world.c.a, (float)world.c.b }, .size = { w, h }, .half_size = { (w + 1) / 2, (h + 1) / 2 } };
    memcpy(k.prev, world.prev, sizeof k.prev);
    return k;
}
/* the geometry of the last frame has the same size and belongs to `world.prev` */
static bool world_frame_ok(void) { return world.ok && world.frame == frame_number + 1; }
static bool geometry_before(void) { return world.valid && geometry_was && geometry_was_frame == frame_number; }

/* A lamp's shadow mask is the mean of the last frames, each with other samples. A lamp is known by its place in the world. */
enum { LAMP_STANDS, LAMP_FAR, LAMP_IN_HAND, MASKS = 10 };
typedef struct { int kind; double at[3]; uint32_t frame; int32_t rect[4]; id<MTLTexture> t[2]; int cur; } kept_mask;
static kept_mask kept_masks[MASKS];
static id<MTLTexture> shown_mask;                         /* what gp_enh_mask() returns */
static kept_mask *mask_of(int kind, const double at[3])
{
    kept_mask *oldest = NULL;
    for (int i = 0; i < MASKS; i++) {
        kept_mask *m = &kept_masks[i];
        const double d = fmax(fabs(m->at[0] - at[0]), fmax(fabs(m->at[1] - at[1]), fabs(m->at[2] - at[2])));
        if (m->frame && m->kind == kind && m->frame + 2 >= frame_number + 1 && (kind == LAMP_IN_HAND || d < (kind == LAMP_FAR ? 1e-3 : 4))) return m->frame == frame_number + 1 ? NULL : m;
        if (m->frame != frame_number + 1 && (!oldest || m->frame < oldest->frame)) oldest = m;
    }
    if (!oldest || oldest->frame == frame_number) return NULL;            /* more lamps than places: this one is drawn as before */
    oldest->kind = kind; oldest->frame = 0;
    return oldest;
}
static void smooth_mask(id<MTL4ComputeCommandEncoder> ce, kept_mask *m, const double at[3], const int32_t rect[4])
{
    between_constants k = between();
    k.valid = m->frame == frame_number && geometry_before();
    memcpy(k.rect, rect, sizeof k.rect); memcpy(k.rect_was, m->rect, sizeof k.rect_was);
    for (int i = 0; i < 2; i++) {
        if (m->t[i] && (m->t[i].width != mask.width || m->t[i].height != mask.height)) { drop(&m->t[i]); k.valid = 0; }
        if (!m->t[i]) m->t[i] = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, mask.width, mask.height, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    }
    between_dispatches(ce);
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    id<MTLTexture> const t[5] = { mask, m->t[m->cur], m->t[m->cur ^ 1], geometry, k.valid ? geometry_was : geometry };
    for (NSUInteger i = 0; i < 5; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("mask_accum", -1)];
    [ce dispatchThreads:MTLSizeMake((NSUInteger)(rect[2] - rect[0]), (NSUInteger)(rect[3] - rect[1]), 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    m->cur ^= 1; m->frame = frame_number + 1;
    memcpy(m->at, at, sizeof m->at); memcpy(m->rect, rect, sizeof m->rect);
    shown_mask = m->t[m->cur];
}

/* Where the flashlight is, from the eye: held out to the left, a little above the eyes. From right beside the eye, its shadows would hide
   behind what casts them. From lower down, those of tables and chairs would go up the walls and leave the floor. Beside a wall it is
   nearer (torch_reach), and TORCH_NEAR lets the light through what is still too close to it. */
static const double torch_offset[3] = { -50, 0, 4 }, torch_up = 10;         /* up in the world, wherever the eye looks */
static float torch_reach = 1;                              /* how much of that way is free, 0 to 1 */
/* How far a line gets from `from` before it meets a triangle of the level (Moeller and Trumbore): 0 to 1 of `way` */
static float free_way(const float from[3], const float way[3], const void *v, uint32_t stride, uint32_t nv, const uint16_t *index, uint32_t count, int32_t base)
{
    float low[3], high[3], most = 1;
    for (int k = 0; k < 3; k++) { low[k] = fminf(from[k], from[k] + way[k]); high[k] = fmaxf(from[k], from[k] + way[k]); }
    for (uint32_t i = 0; i + 2 < count; i += 3) {
        float p[3][3];
        for (int j = 0; j < 3; j++) {
            const int64_t at = base + (int64_t)index[i + (uint32_t)j];
            if (at < 0 || at >= nv) return most;
            memcpy(p[j], (const uint8_t *)v + (size_t)at * stride, 12);
        }
        bool away = false;
        for (int k = 0; k < 3 && !away; k++) away = (p[0][k] < low[k] && p[1][k] < low[k] && p[2][k] < low[k]) || (p[0][k] > high[k] && p[1][k] > high[k] && p[2][k] > high[k]);
        if (away) continue;
        float a[3], b[3], c[3], n[3], m[3];
        for (int k = 0; k < 3; k++) { a[k] = p[1][k] - p[0][k]; b[k] = p[2][k] - p[0][k]; c[k] = from[k] - p[0][k]; }
        for (int k = 0; k < 3; k++) { const int x = (k + 1) % 3, y = (k + 2) % 3; n[k] = way[x] * b[y] - way[y] * b[x]; m[k] = c[x] * a[y] - c[y] * a[x]; }
        const float det = a[0] * n[0] + a[1] * n[1] + a[2] * n[2];
        if (fabsf(det) < 1e-6f) continue;
        const float u = (c[0] * n[0] + c[1] * n[1] + c[2] * n[2]) / det, w = (way[0] * m[0] + way[1] * m[1] + way[2] * m[2]) / det, t = (b[0] * m[0] + b[1] * m[1] + b[2] * m[2]) / det;
        if (u >= 0 && w >= 0 && u + w <= 1 && t >= 0 && t < most) most = t;
    }
    return most;
}
static id<MTL4ArgumentTable> ttable;                       /* surfaces with holes in the light of the flashlight */
static void begin_casters(id<MTL4RenderCommandEncoder> enc, uint32_t res, bool clip)
{
    static id<MTLDepthStencilState> nearest;
    if (!nearest) {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionLess; d.depthWriteEnabled = YES;
        nearest = [gp_mtl newDepthStencilStateWithDescriptor:d];
    }
    [enc setDepthStencilState:nearest];
    [enc setCullMode:MTLCullModeNone];
    /* the extruded ends of a shadow volume lie on or behind the far plane; what is right at the flashlight is the player */
    [enc setDepthClipMode:clip ? MTLDepthClipModeClip : MTLDepthClipModeClamp];
    if (clip && !ttable) {
        MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new];
        d.maxBufferBindCount = 3; d.maxTextureBindCount = 16; d.maxSamplerStateBindCount = 16; d.initializeBindings = YES;
        NSError *e = nil;
        ttable = [gp_mtl newArgumentTableWithDescriptor:d error:&e];
        if (!ttable) gp_fatal("Metal argument table: %s", e.localizedDescription.UTF8String);
    }
    [enc setViewport:(MTLViewport){ 0, 0, res, res, 0, 1 }];
}
/* with the light at index 19 of vtable */
static void draw_caster(id<MTL4RenderCommandEncoder> enc, const gp_enh_draw *c, uint32_t layers)
{
    [enc setRenderPipelineState:c->pso];
    for (int s = 0; s < 16; s++) if (c->streams & (1u << s)) [vtable setAddress:c->addr[s] attributeStride:c->stride[s] atIndex:(NSUInteger)s];
    [vtable setAddress:c->constants atIndex:16];
    [vtable setAddress:c->misc atIndex:17];
    [vtable setAddress:c->ints atIndex:18];
    [enc setArgumentTable:vtable atStages:MTLRenderStageVertex];
    if (c->ps_constants) {
        [ttable setAddress:c->ps_constants atIndex:0]; [ttable setAddress:c->ps_misc atIndex:1]; [ttable setAddress:c->ps_ints atIndex:2];
        for (NSUInteger s = 0; s < 16; s++) if (c->samplers & (1u << s)) { [ttable setTexture:c->texture[s] atIndex:s]; [ttable setSamplerState:c->sampler[s] atIndex:s]; }
        [enc setArgumentTable:ttable atStages:MTLRenderStageFragment];
    }
    if (c->indexed) [enc drawIndexedPrimitives:c->prim indexCount:c->count indexType:c->index_type indexBuffer:c->indices indexBufferLength:c->index_bytes instanceCount:layers baseVertex:c->base baseInstance:0];
    else [enc drawPrimitives:c->prim vertexStart:c->first vertexCount:c->count instanceCount:layers];
}
/* How large a lamp of the level is, from what the level says about it: how far it reaches, and what it throws. A narrow beam comes from a
   small reflector, a picture on all sides from a large fixture. */
static float lamp_size(double range)
{
    float size = fminf(fmaxf((float)range * 0.011f, 2.5f), 14.0f), m[16];
    if (!strcmp(gp_fx_last_technique, "CubeProjector")) return size * 1.3f;
    if (strcmp(gp_fx_last_technique, "SpotProjector") || !gp_fx_applied_param("mSpotProjector_LightTransform", 4, 4, m)) return size;
    const double q = sqrt(dot3(m + 12, m + 12)), u = sqrt(dot3(m, m));        /* the width of the picture at distance 1 */
    if (q > 1e-9 && u > 1e-9) size *= fminf(fmaxf((float)(q / u) * 0.8f, 0.35f), 1.2f);
    return size;
}
/* The beam lights only a part of the world, and the six sides of the map would be mostly empty. So one side looks along the beam, and what
   the beam reaches is drawn larger there: by the factor that is returned, across the beam. The hand is beside the eye that the beam goes
   out from: seen from it, near things are further to the side than far ones. The side aims at the middle of them. */
static double torch_map_axes(double v2l[3][4])
{
    const double at = 200;
    double z[3], x[3], y[3], l = 0;
    for (int i = 0; i < 3; i++) { z[i] = torch.ahead[i] * at - torch.hand[i]; l += z[i] * z[i]; }
    l = sqrt(l);
    for (int i = 0; i < 3; i++) z[i] /= l;
    l = sqrt(z[0] * z[0] + z[2] * z[2]);
    x[0] = z[2] / l; x[1] = 0; x[2] = -z[0] / l;
    y[0] = z[1] * x[2] - z[2] * x[1]; y[1] = z[2] * x[0] - z[0] * x[2]; y[2] = z[0] * x[1] - z[1] * x[0];
    const double *const axis[3] = { x, y, z };
    for (int i = 0; i < 3; i++) {
        v2l[i][3] = 0;
        for (int j = 0; j < 3; j++) { v2l[i][j] = axis[i][j]; v2l[i][3] -= axis[i][j] * light.light[j]; }
    }
    const double aside = atan(sqrt(dot3d(torch.hand, torch.hand)) / at), half = atan(torch.half) + 0.9 * aside;
    return fmin(fmax(half < 1.4 ? 1 / tan(half) : 1, 1), 3);
}
/* draws the casters around the light and makes the mask; false when the light cannot be handled */
static bool light_resolve(void)
{
    static const struct { uint32_t cube, flat, blockers, taps, kept; } quality[4] = { { 0, 0, 0, 0, 0 }, { 512, 1024, 12, 16, 12 }, { 768, 2048, 16, 32, 16 }, { 1024, 2048, 24, 64, 16 } };
    static const float softness[4] = { 0, 1.0f, 1.1f, 1.2f };                  /* the size of the lights: with larger ones little is left of a shadow */
    const int level = gp_enh.pcss ? gp_enh.pcss : 2;       /* the flashlight has shadows without PCSS too */
    const uint32_t blockers = quality[level].blockers, taps = quality[level].taps;
    const uint32_t res = light.torch ? 1536 : light.directional ? quality[level].flat : quality[level].cube;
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
        k.near = 0; k.far = 1; k.light = 0.035f * softness[level]; k.limit = 24.0f * softness[level];
    } else {
        for (int i = 0; i < 3; i++) {
            v2l[i][3] = 0;
            for (int j = 0; j < 3; j++) { v2l[i][j] = world.r[j][i]; v2l[i][3] -= world.r[j][i] * light.light[j]; }
        }
        k.near = 1.0f; k.far = (float)(light.range * 2.1);   /* the game extrudes to twice the light's radius */
        k.light = lamp_size(light.range) * softness[level]; k.limit = 0.16f * softness[level]; k.range = (float)light.range;
        if (light.flash) { k.near = 12.0f; k.far = (float)(light.range * 1.05); k.light = 3.0f * softness[level]; }
        else if (light.torch) { k.near = TORCH_NEAR; k.far = (float)(light.range * 1.05); k.light = 1.6f * softness[level]; }
    }
    k.focus = 1;
    if (light.torch && !light.flash) k.focus = (float)torch_map_axes(v2l);
    for (int i = 0; i < 3; i++) for (int j = 0; j < 4; j++) k.m[i][j] = (float)v2l[i][j];
    double v2m[3][4];                                     /* view space -> the shadow map */
    for (int i = 0; i < 3; i++) for (int j = 0; j < 4; j++) v2m[i][j] = v2l[i][j] * (i < 2 ? k.focus : 1);

    /* 1. the shadow map */
    id<MTLTexture> __strong *map = light.torch ? &torch_map : light.directional ? &flat_map : &cube_map;
    if (*map && (*map).width != res) drop(map);
    if (!*map) *map = texture(light.directional ? MTLTextureType2D : MTLTextureTypeCube, GP_ENH_MAP_FORMAT, res, res, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    gp_res *bb = gp_res_at(D.backbuffer);
    const uint32_t sw = (uint32_t)bb->tex.width, sh = (uint32_t)bb->tex.height;
    if (mask && (mask.width != sw || mask.height != sh)) { drop(&mask); drop(&found); drop(&tiles); drop(&contact_mask); }
    if (!mask) mask = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, sw, sh, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    if (!tiles) tiles = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, (sw + 7) / 8, (sh + 7) / 8, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    if (!contact_mask) contact_mask = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, sw, sh, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    if (!found) found = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, (sw + 3) / 4, (sh + 3) / 4, 1, MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead);
    /* the pixels that the light may reach: its scissor rectangle */
    int32_t rect[4] = { 0, 0, (int32_t)sw, (int32_t)sh };
    if (!light.flash && !light_rect(rect)) return true;
    const int32_t l = rect[0], t = rect[1], r = rect[2], b = rect[3];
    uint32_t faces = 0;
    const uint32_t layers = light.directional ? 1 : visible_faces(rect, sw, sh, v2m, fmin(k.limit * k.focus, 0.5), &faces);
    need_geometry(&light.cam);
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.depthAttachment.texture = *map;
    rp.depthAttachment.loadAction = MTLLoadActionClear;
    rp.depthAttachment.clearDepth = 1.0;
    rp.depthAttachment.storeAction = MTLStoreActionStore;
    if (!light.directional) rp.renderTargetArrayLength = 6;
    rp.renderTargetWidth = rp.renderTargetHeight = res;
    id<MTL4RenderCommandEncoder> enc = [D.cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) gp_fatal("Metal: cannot open the shadow map pass");
    GP_SYNC_BARRIER(enc);
    begin_casters(enc, res, light.torch);
    /* the vertex shaders give (px x, py y, z, w = view z) */
    caster_constants cc = { .near = k.near, .far = k.far, .directional = light.directional, .faces = faces };
    for (int i = 0; i < 3; i++) {
        cc.m[i][0] = (float)(v2m[i][0] / light.cam.px); cc.m[i][1] = (float)(v2m[i][1] / light.cam.py);
        cc.m[i][2] = (float)v2m[i][2]; cc.m[i][3] = (float)v2m[i][3];
    }
    [vtable setAddress:gp_transient(&cc, sizeof cc, 256, NULL) atIndex:19];
    /* the weapon and the arms are right at the flashlight, and at the flash of a shot: their shadow would cover half of the room */
    for (int i = 0; i < light.n && layers; i++) if (!light.torch || !light.casters[i].held) draw_caster(enc, &light.casters[i], layers);
    [enc endEncoding];
    gp_gputime_mark("shadow map");

    /* 2. the mask */
    k.proj[0] = (float)light.cam.px; k.proj[1] = (float)light.cam.py; k.proj[2] = (float)light.cam.a; k.proj[3] = (float)light.cam.b;
    k.origin[0] = (uint32_t)l; k.origin[1] = (uint32_t)t; k.size[0] = sw; k.size[1] = sh;
    k.shift[0] = D.jitter[0]; k.shift[1] = D.jitter[1]; k.blockers = blockers; k.taps = taps; k.texel = 1.0f / (float)res;
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    k.last[0] = (uint32_t)(r - 1) / 4; k.last[1] = (uint32_t)(b - 1) / 4;
    k.contact = gp_enh.contact && !light.torch;            /* seen from so near the eye, they would come and go along the walls */
    /* the lamp's place in the world, or the direction of its light */
    double place[3];
    if (light.directional) for (int i = 0; i < 3; i++) { place[i] = 0; for (int j = 0; j < 3; j++) place[i] += v2l[2][j] * world.r[j][i] * k.unit[2]; }
    else for (int i = 0; i < 3; i++) { place[i] = 0; for (int j = 0; j < 3; j++) place[i] += world.r[j][i] * (light.light[j] - world.t[j]); }
    const int kind = light.directional ? LAMP_FAR : light.torch ? LAMP_IN_HAND : LAMP_STANDS;
    kept_mask *keep = !light.flash && view.index == view.main && world_frame_ok() ? mask_of(kind, place) : NULL;
    k.frame = keep ? 1 + frame_number % 1024 : 0;
    if (keep) { k.taps = quality[level].kept; if (k.blockers > 16) k.blockers = 16; }      /* the mean of many frames needs fewer in each */
    shown_mask = mask;
    /* What does not need each other runs side by side: the search and the clearing; contact shadows and the light in the air. */
    volume v = {0};
    const bool known = gp_enh.volumetric && !light.flash && view.index == view.main && light_volume(&v, rect, *map, &k);
    const bool air = known && v.extent <= 6000, puffs = known && smoke_wanted() && smoke_new_light(v.k.light);
    if (air) clear_glow(ce);
    if (puffs) clear_smoke(ce);
    [ctable setTexture:geometry.gpuResourceID atIndex:0];
    [ctable setTexture:(*map).gpuResourceID atIndex:1];
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ce setArgumentTable:ctable];
    if (!light.directional) {
        const MTLSize group = MTLSizeMake(8, 8, 1);
        [ctable setTexture:found.gpuResourceID atIndex:2];
        [ce setComputePipelineState:kernel("pcss_search", -1)];
        [ce dispatchThreads:MTLSizeMake(k.last[0] - k.origin[0] / 4 + 1, k.last[1] - k.origin[1] / 4 + 1, 1) threadsPerThreadgroup:group];
        between_dispatches(ce);
        gp_gputime_mark_in(ce, "pcss_search");
        [ctable setTexture:found.gpuResourceID atIndex:0];
        [ctable setTexture:tiles.gpuResourceID atIndex:1];
        [ctable setTexture:geometry.gpuResourceID atIndex:2];
        [ce setComputePipelineState:kernel("pcss_tiles", -1)];
        [ce dispatchThreads:MTLSizeMake((uint32_t)(r - 1) / 8 - k.origin[0] / 8 + 1, (uint32_t)(b - 1) / 8 - k.origin[1] / 8 + 1, 1) threadsPerThreadgroup:group];
        between_dispatches(ce);
        gp_gputime_mark_in(ce, "pcss_tiles");
    } else if (air || puffs) between_dispatches(ce);
    const uint64_t constants = gp_transient(&k, sizeof k, 256, NULL);
    if (k.contact) contact_shadows(ce, rect, sw, sh, v2l);
    if (air) volumetric_light(ce, &v);
    if (puffs) light_smoke(ce, &v);
    if (k.contact || air || puffs) { between_dispatches(ce); gp_gputime_mark_in(ce, "contact shadows, vol_march"); }
    [ctable setAddress:constants atIndex:0];
    [ctable setTexture:geometry.gpuResourceID atIndex:0];
    [ctable setTexture:(*map).gpuResourceID atIndex:1];
    [ctable setTexture:found.gpuResourceID atIndex:3];
    [ctable setTexture:tiles.gpuResourceID atIndex:4];
    [ctable setTexture:contact_mask.gpuResourceID atIndex:5];
    [ce setArgumentTable:ctable];
    [ctable setTexture:mask.gpuResourceID atIndex:2];
    [ce setComputePipelineState:kernel(light.directional ? "pcss_directional" : "pcss_point", -1)];
    [ce dispatchThreads:MTLSizeMake((NSUInteger)(r - l), (NSUInteger)(b - t), 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    if (keep) { gp_gputime_mark_in(ce, "pcss_point"); smooth_mask(ce, keep, place, rect); }
    [ce endEncoding];
    gp_gputime_mark(keep ? "mask_accum" : "pcss_point");
    D.pass_invalid = true;
    if (gp_debug_tracing()) gp_log("T PCSS %s light: %d casters, %dx%d pixels", light.directional ? "directional" : "point", light.n, r - l, b - t);
    return true;
}
id<MTLTexture> gp_enh_mask(void) { return shown_mask; }

/* ---------------------------------------------------------------- the shadows of the flashlight */
bool gp_enh_torch_casts(void) { return torch.casts; }
void gp_enh_torch_caster(const gp_enh_draw *d)
{
    if (!torch.casters) torch.casters = calloc(MAX_CASTERS, sizeof *torch.casters);
    if (torch.n == MAX_CASTERS) return;
    float bias;
    memcpy(&bias, &D.rs[195], 4);
    torch.casters[torch.n] = *d;
    torch.casters[torch.n].vote = view.vote; torch.casters[torch.n++].held = bias < -0.1f;
}
int gp_enh_torch_place(float place[4])
{
    if (torch.reg >= 0) memcpy(place, torch.place, sizeof torch.place);
    return torch.reg;
}
id<MTLTexture> gp_enh_torch_beam(uint32_t *index) { *index = torch.beam_of; return torch.beam; }

/* ---- the beam: a bright middle that goes over into an even ring, and fades out at its edge ---- */
/* the light at a distance from the middle, 1 at the edge of the picture: that of the middle, and that of the ring. shine: for the
   highlights, which reach further out in the game's picture too. */
static void beam_parts(float r, bool shine, float *middle, float *ring)
{
    const float t = fminf(fmaxf(shine ? (r - 0.64f) / 0.35f : (r - 0.55f) / 0.43f, 0), 1);
    *middle = expf(-powf(r / 0.33f, 3));
    *ring = 1 - t * t * (3 - 2 * t);
}
/* The mean light of the game's picture, and that of its alpha, which its highlights take. False: it is of another kind. */
static bool picture_light(const gp_res *r, float mean[2])
{
    if (!r->sysmem || (r->tex.pixelFormat != MTLPixelFormatBC2_RGBA && r->tex.pixelFormat != MTLPixelFormatBC3_RGBA) || r->width % 4 || r->height % 4) return false;
    const uint8_t *b = G(r->sysmem);
    const uint32_t n = r->width / 4 * (r->height / 4);
    static const float part[4] = { 0, 1, 1 / 3.0f, 2 / 3.0f };
    double color = 0, alpha = 0;
    for (uint32_t i = 0; i < n; i++, b += 16) {
        uint16_t c[2]; uint32_t which; uint64_t a = 0;
        memcpy(c, b + 8, 4); memcpy(&which, b + 12, 4); memcpy(&a, b, 8);
        float light_of[4], alpha_of[8];
        for (int k = 0; k < 4; k++) {
            const float w = part[k], red = (float)(c[0] >> 11) * (1 - w) + (float)(c[1] >> 11) * w, green = (float)(c[0] >> 5 & 63) * (1 - w) + (float)(c[1] >> 5 & 63) * w,
                        blue = (float)(c[0] & 31) * (1 - w) + (float)(c[1] & 31) * w;
            light_of[k] = 0.2126f * powf(red / 31, 2.2f) + 0.7152f * powf(green / 63, 2.2f) + 0.0722f * powf(blue / 31, 2.2f);
        }
        const bool plain = r->tex.pixelFormat == MTLPixelFormatBC2_RGBA;
        const float a0 = b[0], a1 = b[1];
        for (int k = 0; k < 8 && !plain; k++) alpha_of[k] = k < 2 ? (k ? a1 : a0) : a0 > a1 ? ((float)(8 - k) * a0 + (float)(k - 1) * a1) / 7 : k == 6 ? 0 : k == 7 ? 255 : ((float)(6 - k) * a0 + (float)(k - 1) * a1) / 5;
        for (int k = 0; k < 16; k++) {
            color += light_of[which >> (2 * k) & 3];
            alpha += powf(plain ? (float)(a >> (4 * k) & 15) / 15 : alpha_of[a >> (16 + 3 * k) & 7] / 255, 2.2f);
        }
    }
    mean[0] = (float)(color / (16.0 * n)); mean[1] = (float)(alpha / (16.0 * n));
    return true;
}
/* A smooth picture with as much light in all as the game's, whose middle is never brighter than white. */
static id<MTLTexture> make_beam(const float mean[2])
{
    enum { SIZE = 256, LEVELS = 5 };
    float middle, ring, all[2][2] = { { 0, 0 }, { 0, 0 } }, much[2], whole[2];
    for (int y = 0; y < SIZE; y++) for (int x = 0; x < SIZE; x++) {
        for (int i = 0; i < 2; i++) {
            beam_parts(hypotf((float)(2 * x + 1) / SIZE - 1, (float)(2 * y + 1) / SIZE - 1), i, &middle, &ring);
            all[i][0] += middle / (SIZE * SIZE); all[i][1] += ring / (SIZE * SIZE);
        }
    }
    for (int i = 0; i < 2; i++) {
        much[i] = fminf(fmaxf((mean[i] - all[i][0]) / (all[i][1] - all[i][0]), 0.03f), i ? 1.0f : 0.8f);
        whole[i] = fminf(mean[i] / (much[i] * all[i][1] + (1 - much[i]) * all[i][0]), 1);
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:SIZE height:SIZE mipmapped:YES];
    d.mipmapLevelCount = LEVELS; d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    __fp16 *p = malloc(SIZE * SIZE * 8);
    if (!t || !p) gp_fatal("no memory for the beam of the flashlight");
    gp_residency_add(t);
    for (int level = 0; level < LEVELS; level++) {
        const int n = SIZE >> level;
        for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) {
            float v[2];
            for (int i = 0; i < 2; i++) {
                beam_parts(hypotf((float)(2 * x + 1) / (float)n - 1, (float)(2 * y + 1) / (float)n - 1), i, &middle, &ring);
                v[i] = powf(whole[i] * (much[i] * ring + (1 - much[i]) * middle), 1 / 2.2f);
            }
            for (int i = 0; i < 4; i++) p[4 * (y * n + x) + i] = (__fp16)v[i == 3];
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)n, (NSUInteger)n) mipmapLevel:(NSUInteger)level withBytes:p bytesPerRow:(NSUInteger)n * 8];
    }
    free(p);
    gp_log("graphics: beam of the flashlight: light %.3f, ring %.2f, highlights %.3f", mean[0], much[0] * whole[0], mean[1]);
    return t;
}
/* the beam for the picture that the game's light throws */
static id<MTLTexture> beam_for(const gp_res *r)
{
    static struct { id<MTLTexture> of, beam; } kept[4];
    static int next;
    for (int i = 0; i < 4; i++) if (kept[i].of == r->tex) return kept[i].beam;
    float mean[2];
    kept[next].of = r->tex;
    kept[next].beam = picture_light(r, mean) ? make_beam(mean) : nil;
    const id<MTLTexture> b = kept[next].beam;
    next = (next + 1) % 4;
    return b;
}
static void torch_beam(void)
{
    const gaddr a = gp_fx_applied_texture("tSpotProjector_LightMap");
    const gp_res *r = a ? gp_res_at(rd32(a + 8)) : NULL;
    if (!r || r->kind != R_TEXTURE || !r->tex) return;
    torch.beam = beam_for(r); torch.beam_of = rd32(a + 8);
}
/* where the beam goes and how wide it is, from the matrix of its picture */
static void torch_axis(const camera *c)
{
    float o2x[16], t[4][4];
    torch.ahead[0] = torch.ahead[1] = 0; torch.ahead[2] = 1; torch.half = 1;
    if (!gp_fx_applied_param("mSpotProjector_LightTransform", 4, 4, o2x)) return;
    from_view(o2x, 4, 4, c, t);
    double way[3], side[3];
    for (int i = 0; i < 3; i++) { way[i] = t[3][i]; side[i] = t[0][i] - 0.5 * t[3][i]; }
    const double w = sqrt(dot3d(way, way)), s = sqrt(dot3d(side, side));
    if (!(w > 1e-9) || !(s > 1e-9) || way[2] < 0.7 * w) return;
    for (int i = 0; i < 3; i++) torch.ahead[i] = way[i] / w;
    torch.half = 0.5 * w / s;
}
/* a light without shadows whose surface is about to be drawn: true when it is the flashlight and the mask holds its shadows */
static bool torch_light(void)
{
    float m[16], p[3], inv;
    camera c;
    if (!gp_enh.torch || view.index != view.main || strcmp(gp_fx_last_technique, "SpotProjector") || !gp_res_at(D.ps) || !on_backbuffer() ||
        !gp_fx_applied_param("mObjectToClip", 4, 4, m) || !camera_of(m, &c) || !gp_fx_applied_param("vObjectSpaceLightPos", 1, 3, p) || !gp_fx_applied_param("fInvLightRadius", 1, 1, &inv) || !(inv > 0)) return false;
    double at[3];
    for (int i = 0; i < 3; i++) at[i] = c.r[i][0] * p[0] + c.r[i][1] * p[1] + c.r[i][2] * p[2] + c.t[i];
    if (at[0] * at[0] + at[1] * at[1] + at[2] * at[2] > IN_HANDS * IN_HANDS) return false;
    torch.seen = frame_number;
    if (!world_update()) return false;
    const double up = sqrt(world.c.r[0][1] * world.c.r[0][1] + world.c.r[1][1] * world.c.r[1][1] + world.c.r[2][1] * world.c.r[2][1]);
    double hand[3];                                        /* from where the game has the light */
    for (int i = 0; i < 3; i++) hand[i] = torch_reach * (torch_offset[i] + torch_up * world.c.r[i][1] / up);
    /* The surfaces are lit from where the shadows fall from: from beside the eye, their relief shows. The weapon and the arms are too near
       to the hand for it, and stay as they are. */
    float bias;
    memcpy(&bias, &D.rs[195], 4);
    if (bias >= -0.1f && (torch.reg = gp_fx_applied_vertex_register("vObjectSpaceLightPos")) >= 0) {
        const double s2 = c.r[2][0] * c.r[2][0] + c.r[2][1] * c.r[2][1] + c.r[2][2] * c.r[2][2];
        memcpy(torch.place, &D.vs_const[4 * torch.reg], sizeof torch.place);
        for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) torch.place[i] += (float)(c.r[j][i] * hand[j] / s2);
    }
    torch_beam();
    if (torch.ready) return true;
    if (!torch.n) return false;                            /* just switched on: the surfaces are kept from the next frame on */
    const typeof(light) game = light;
    light_reset();
    light.casters = torch.casters; light.n = torch.n; light.torch = true; light.directional = false; light.cam = c; light.range = 1.0 / inv;
    for (int i = 0; i < 3; i++) light.light[i] = at[i] + hand[i];
    memcpy(torch.hand, hand, sizeof hand);
    torch_axis(&c);
    torch.ready = light_resolve();
    light = game;
    if (torch.ready) ran[RAN_TORCH]++;
    return torch.ready;
}

static id<MTLTexture> surface_color;
/* ---------------------------------------------------------------- the light of gunfire */
/* A flash of the player's own weapon is known by its place in front of the camera, any other by its light, which changes from frame to
   frame. What shines steadily, for long, flickers again and again, or comes back in the same place is a lamp, and is remembered as one.
   So is what flickers but never gets dark, even if it moves: the lights of vehicles. */
typedef struct { float at[3], first[3], view[3], color[3], bright, low, high, range; double born, seen; uint32_t frame; int rises; bool changed, lamp, own; } flash;
enum { FLASHES = 96 };
static flash flashes[FLASHES];
static double apart(const float *a, const float *b) { return sqrt(((double)a[0] - b[0]) * ((double)a[0] - b[0]) + ((double)a[1] - b[1]) * ((double)a[1] - b[1]) + ((double)a[2] - b[2]) * ((double)a[2] - b[2])); }
static void see_light(void)
{
    static float lamps[256][3];
    static int nlamps;
    static struct { float range, color[3]; } kinds[16];       /* of the lamps that move: the next one is known at once */
    static int nkinds;
    float m[16], p[3], color[3], inv;
    camera c, w;
    if (!gp_enh.flash || view.index != view.main || strcmp(gp_fx_last_technique, "Point") || !gp_fx_applied_param("mObjectToClip", 4, 4, m) || !camera_of(m, &c) ||
        !gp_fx_applied_param("vObjectSpaceLightPos", 1, 3, p) || !gp_fx_applied_param("fInvLightRadius", 1, 1, &inv) || !(inv > 0) ||
        !gp_fx_applied_param("vObjectLightColor", 1, 3, color) || !world_camera(&w)) return;
    flash now = { .bright = fmaxf(color[0], fmaxf(color[1], color[2])), .range = 1.0f / inv, .frame = frame_number };
    for (int i = 0; i < 3; i++) { now.view[i] = (float)(c.r[i][0] * p[0] + c.r[i][1] * p[1] + c.r[i][2] * p[2] + c.t[i]); now.color[i] = color[i]; }
    const double s2 = w.r[2][0] * w.r[2][0] + w.r[2][1] * w.r[2][1] + w.r[2][2] * w.r[2][2];
    for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) now.at[i] += (float)(w.r[j][i] * (now.view[j] - w.t[j]) / s2);
    if (!(now.bright > 0) || now.range > 1500) return;
    now.own = fabsf(now.view[0]) < 80 && now.view[1] > -100 && now.view[1] < 40 && now.view[2] > 20 && now.view[2] < 330;
    const double time = CACurrentMediaTime();
    flash *was = NULL, *oldest = &flashes[0];
    double nearest = 60;
    bool back = false;
    for (int i = 0; i < FLASHES; i++) {
        flash *f = &flashes[i];
        if (f->seen < oldest->seen) oldest = f;
        if (!f->seen || fabsf(f->range / now.range - 1) > 0.02f) continue;
        const double d = apart(f->at, now.at);
        if (f->frame == frame_number && d < 1) return;       /* another surface of the same light */
        if (f->frame != frame_number && time - f->seen < 0.3 && d < (f->lamp ? 5 * nearest : nearest)) { was = f; nearest = fmin(d, 60); }
        if (!f->own && !now.own && time - f->seen >= 0.3 && d < 1) back = true;
    }
    now.seen = time;
    now.low = was ? fminf(was->low, now.bright) : now.bright;
    now.high = was ? fmaxf(was->high, now.bright) : now.bright;
    if (was) {
        now.born = was->born; now.changed = was->changed || fabsf(now.bright / was->bright - 1) > 0.02f;
        now.rises = was->rises + (now.bright > 1.15f * was->bright); now.lamp = was->lamp;
        memcpy(now.first, was->first, sizeof now.first);
        const bool stays = apart(now.first, now.at) < 2;
        const double age = time - now.born;
        if (!now.lamp && ((stays && age > 0.25 && !now.changed) || (stays && age > 0.4 && now.rises > 1) || (!now.own && age > 3) ||
                          (!now.own && age > 0.2 && now.low > 0.6f * now.high && (now.rises > 1 || age > 0.5)))) {
            now.lamp = true;
            if (stays) memcpy(lamps[nlamps++ % 256], now.at, sizeof lamps[0]);
            else if (!now.own && now.low > 0.6f * now.high) {
                kinds[nkinds % 16].range = now.range;
                for (int k = 0; k < 3; k++) kinds[nkinds % 16].color[k] = now.color[k] / now.bright;
                nkinds++;
            }
        }
        *was = now;
    } else {
        now.born = time;
        memcpy(now.first, now.at, sizeof now.first);
        for (int i = 0; i < MIN(nlamps, 256) && !now.lamp; i++) now.lamp = apart(lamps[i], now.at) < 2;
        for (int i = 0; i < MIN(nkinds, 16) && !now.lamp && !now.own; i++)
            now.lamp = fabsf(kinds[i].range / now.range - 1) < 0.01f && fabsf(kinds[i].color[0] - now.color[0] / now.bright) < 0.02f &&
                       fabsf(kinds[i].color[1] - now.color[1] / now.bright) < 0.02f && fabsf(kinds[i].color[2] - now.color[2] / now.bright) < 0.02f;
        if (back && !now.lamp) { now.lamp = true; memcpy(lamps[nlamps++ % 256], now.at, sizeof lamps[0]); }
        *oldest = now;
    }
    if (gp_debug_tracing()) gp_log("T gunfire? at %.0f %.0f %.0f bright %.2f age %.2f rises %d%s%s%s", now.view[0], now.view[1], now.view[2], now.bright, time - now.born, now.rises, now.own ? " own" : "", now.changed ? " changed" : "", now.lamp ? " lamp" : "");
}
typedef struct { float proj[4]; uint32_t size[2]; float shift[2], light[4], color[4]; } flash_constants;      /* struct FL of enhance.metal */
_Static_assert(sizeof(flash_constants) == 64, "flash_constants differs from the shader's struct");
static void light_of_gunfire(void)
{
    if (!gp_enh.flash || !view.material || !torch.n) return;
    flash *best[2] = { NULL, NULL };                       /* of many at once, the two that light the most */
#define POWER(f) ((f)->bright * (f)->range)
    for (int i = 0; i < FLASHES; i++) {
        flash *f = &flashes[i];
        if (!f->seen || f->frame != frame_number || f->lamp || !(f->own || f->changed)) continue;
        if (!best[0] || POWER(f) > POWER(best[0])) { best[1] = best[0]; best[0] = f; }
        else if (!best[1] || POWER(f) > POWER(best[1])) best[1] = f;
    }
#undef POWER
    gp_res *bb = gp_res_at(D.backbuffer);
    for (int i = 0; i < 2 && best[i]; i++) {
        const float reach = fminf(best[i]->range * 2.0f, 1200.0f);
        const typeof(light) game = light;
        light_reset();
        light.casters = torch.casters; light.n = torch.n; light.torch = light.flash = true; light.directional = false; light.cam = world.c; light.range = reach;
        for (int k = 0; k < 3; k++) light.light[k] = best[i]->view[k];
        const bool ready = light_resolve();
        light = game;
        torch.ready = false;                                /* the mask was the flashlight's */
        if (!ready) return;
        flash_constants k = { .proj = { (float)world.c.px, (float)world.c.py, (float)world.c.a, (float)world.c.b }, .size = { (uint32_t)bb->tex.width, (uint32_t)bb->tex.height },
                              .shift = { D.jitter[0], D.jitter[1] }, .light = { best[i]->view[0], best[i]->view[1], best[i]->view[2], best[i]->range },
                              .color = { best[i]->color[0], best[i]->color[1], best[i]->color[2], reach } };
        bind_extra(1, geometry); bind_extra(2, surface_color);
        full_screen(@"flash_fs", mask, bb->tex, OVER, &k, sizeof k);
        ran[RAN_FLASH]++;
    }
}

/* ================================================================ CORTAO (third_party/CORTAO) */
#define CT_MIPS 8
typedef struct {
    float unproj[4], proj[4];
    float radius, nbias, maxc, mipb, islope, bft, bfb, dsens, nsens, cpow; uint32_t seed, mips;
    float da, db, px, py;
} cortao_constants;                                       /* struct CTC of cortao.metal */

static id<MTLTexture> visibility;                         /* the mean of the last frames */
static id<MTLTexture> scene_base;                         /* the scene before its lamps: ambient light, and what shines itself */
static id<MTLTexture> material, relief, surface_color;    /* of the opaque surfaces: specular color, gloss; normal with the detail of the normal map; diffuse color */
static void ambient_occlusion(id<MTL4ComputeCommandEncoder> ce, const camera *cam)
{
    static id<MTLTexture> packed, level[CT_MIPS], normal, raw, smooth, hist[2];
    static uint32_t last;
    static int cur;
    static const uint32_t samples[4] = { 0, 8, 12, 16 };
    static const float contact[4] = { 0, 1.8f, 3.2f, 5.0f };
    const camera c = *cam;
    ran[RAN_AO]++;
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.ds);
    NSUInteger w = bb->tex.width, h = bb->tex.height;
    if (packed && (packed.width != w || packed.height != h)) {
        for (int i = 0; i < CT_MIPS; i++) drop(&level[i]);
        drop(&packed); drop(&normal); drop(&raw); drop(&smooth); drop(&hist[0]); drop(&hist[1]); last = 0;
    }
    if (!packed) {
        MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        NSUInteger mips = 1;
        while (mips < CT_MIPS && (MAX(w, h) >> mips) >= 1) mips++;
        packed = texture(MTLTextureType2D, MTLPixelFormatR32Uint, w, h, mips, rw);
        normal = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, rw);
        raw = texture(MTLTextureType2D, MTLPixelFormatR16Float, w, h, 1, rw);
        smooth = texture(MTLTextureType2D, MTLPixelFormatR16Float, w, h, 1, rw);
        for (int i = 0; i < 2; i++) hist[i] = texture(MTLTextureType2D, MTLPixelFormatR16Float, w, h, 1, rw);
        for (NSUInteger i = 0; i < CT_MIPS; i++) {
            level[i] = level_view(packed, MIN(i, mips - 1));
        }
    }
    /* the parameters of CORTAOParameters.h for this camera, as in CortaoMetal.m of the CORTAO package; but with its dsens (512) and
       nsens (128) the filter skips most neighbors on rounded surfaces, and faces keep the noise as black dots */
    float p0 = (float)c.px, p5 = (float)c.py;
    cortao_constants k = {
        .unproj = { 2.0f / p0, -2.0f / p5, -1.0f / p0, 1.0f / p5 }, .proj = { 0.5f * p0, -0.5f * p5, -0.5f, -0.5f },
        .radius = 110.0f, .nbias = (1.0f / p0) / (float)w * sqrtf(2.0f), .mipb = log2f(p5 * (float)h * 0.5f) - 4.0f,
        .islope = 0.25f, .bft = 0.5f, .bfb = 0.0f, .dsens = 128.0f, .nsens = 6.0f, .cpow = contact[gp_enh.ao],
        .mips = (uint32_t)packed.mipmapLevelCount, .da = (float)c.a, .db = (float)c.b, .px = 1.0f / (float)w, .py = 1.0f / (float)h };
    float mac = (1.0f / p5) * 0.5f * 2.0f;                   /* a meter at two meters from the eye: from the floor to the top of a table */
    k.maxc = mac / sqrtf(mac * mac + 1.0f);
    uint32_t x = 0x2545F491u + (frame_number & 63) * 0x9E3779B9u;         /* other noise in each frame: ao_accum takes the mean */
    x ^= x >> 16; x *= 0x7FEB352Du; x ^= x >> 15; x *= 0x846CA68Bu; x ^= x >> 16;
    k.seed = x;

    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("ct_pre", -1)];
    [ctable setTexture:ds->tex.gpuResourceID atIndex:0];
    [ctable setTexture:normal.gpuResourceID atIndex:1];
    for (NSUInteger i = 0; i < CT_MIPS; i++) [ctable setTexture:level[i].gpuResourceID atIndex:2 + i];
    [ctable setTexture:relief.gpuResourceID atIndex:10];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "ct_pre");
    [ce setComputePipelineState:kernel("ct_main", (int)samples[gp_enh.ao])];
    [ctable setTexture:packed.gpuResourceID atIndex:0];
    [ctable setTexture:normal.gpuResourceID atIndex:1];
    [ctable setTexture:raw.gpuResourceID atIndex:2];
    [ce dispatchThreadgroups:MTLSizeMake((w + 15) / 16, (h + 15) / 16, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "ct_main");
    [ce setComputePipelineState:kernel("ct_filter", -1)];
    [ctable setTexture:packed.gpuResourceID atIndex:0];
    [ctable setTexture:raw.gpuResourceID atIndex:1];
    [ctable setTexture:smooth.gpuResourceID atIndex:2];
    [ce dispatchThreads:MTLSizeMake((w + 1) / 2, (h + 1) / 2, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "ct_filter");
    between_constants b = between();
    b.valid = last == frame_number && geometry_before();
    last = frame_number + 1;
    visibility = hist[cur ^ 1];
    [ctable setAddress:gp_transient(&b, sizeof b, 256, NULL) atIndex:0];
    id<MTLTexture> const t[5] = { smooth, hist[cur], visibility, geometry, b.valid ? geometry_was : geometry };
    for (NSUInteger i = 0; i < 5; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
    cur ^= 1;
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("ao_accum", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "ao_accum");
}

/* ---------------------------------------------------------------- the shadows of the fill lamps */
/* The game has lamps that only brighten a place (technique PointFill): up to three for each surface, in one pass, without shadows. Here
   each lamp gets a cube map that stays: what stands still around it is added while it is on the screen, and nothing is ever taken out,
   as the walls do not move. What moves goes into a second map, in every frame. The masks of up to eight lamps are ready before the
   first PointFill draw; its pixel shader multiplies the color of each lamp by its mask. */
enum { FILLS = 24, FILL_MASKS = 8 };
#define FILL_NEAR 24.0f                                   /* the fixture that a lamp sits in throws no shadow */
typedef struct {
    double at[3]; float range;
    uint32_t seen, drawn;             /* the last frame with it; the number of times its map was drawn */
    int slice, was;                   /* its mask in this frame and in the last one, or -1 */
    float strength;                   /* of its shadows: they come and go slowly, 0..1 */
    id<MTLTexture> still, moving;
    bool moves;                       /* something is in `moving` */
    uint64_t *walls; int nwalls;      /* what is in `still`: a hash table. Drawn again from another view a wall would shift a little, and shadow itself. */
} fill_lamp;
static fill_lamp fills[FILLS];
enum { WALLS = 4096 };
/* true: the wall is new to the lamp */
static bool new_wall(fill_lamp *l, const gp_enh_draw *c)
{
    if (!l->walls) l->walls = calloc(WALLS, sizeof *l->walls);
    const uint64_t key = (((c->indexed ? c->indices : c->addr[0] + c->first) * 0x9E3779B97F4A7C15ull) ^ ((uint64_t)c->count << 32 | (uint32_t)c->base) * 0xC2B2AE3D27D4EB4Full) | 1;
    uint32_t at = (uint32_t)(key >> 40) % WALLS;
    while (l->walls[at]) { if (l->walls[at] == key) return false; at = (at + 1) % WALLS; }
    if (l->nwalls >= WALLS * 3 / 4) return false;
    l->walls[at] = key; l->nwalls++;
    return true;
}
static struct { id<MTLTexture> now, hist[2], mask; int cur; uint32_t frame; uint32_t channel[3]; int reg; } fill;

/* the world place of a point in view space */
static void to_world(const double v[3], double out[3])
{
    const camera *c = &world.c;
    const double s2 = c->r[2][0] * c->r[2][0] + c->r[2][1] * c->r[2][1] + c->r[2][2] * c->r[2][2];
    for (int i = 0; i < 3; i++) { out[i] = 0; for (int j = 0; j < 3; j++) out[i] += c->r[j][i] * (v[j] - c->t[j]) / s2; }
}
/* the lamps of the surface about to be drawn: remembers them, and finds their masks */
static void fill_draw(void)
{
    float m[16], pos[12] = {0}, inv[4] = {0}, col[12] = {0};
    camera c;
    fill.reg = -1;
    if (!gp_enh.pcss || view.index != view.main || !world.ok || world.frame != frame_number + 1 || !gp_fx_applied_param("mObjectToClip", 4, 4, m) || !camera_of(m, &c)) return;
    const uint32_t n = gp_fx_applied_array("vObjectSpaceFillLightPos", 3, 4, pos);
    if (!n || gp_fx_applied_array("fInvFillLightRadius", 1, 4, inv) < n || gp_fx_applied_array("vObjectFillLightColor", 3, 4, col) < n) return;
    const double scale = sqrt(c.r[2][0] * c.r[2][0] + c.r[2][1] * c.r[2][1] + c.r[2][2] * c.r[2][2]);
    bool any = false;
    for (uint32_t i = 0; i < 3; i++) {
        fill.channel[i] = 255;
        if (i >= n || !(inv[i] > 0) || !(col[3 * i] + col[3 * i + 1] + col[3 * i + 2] > 0)) continue;
        double v[3], at[3];
        for (int j = 0; j < 3; j++) v[j] = c.r[j][0] * pos[3 * i] + c.r[j][1] * pos[3 * i + 1] + c.r[j][2] * pos[3 * i + 2] + c.t[j];
        to_world(v, at);
        const float range = (float)(scale / inv[i]);
        fill_lamp *l = NULL, *oldest = &fills[0];
        for (int j = 0; j < FILLS && !l; j++) {
            if (fills[j].seen < oldest->seen) oldest = &fills[j];
            if (fills[j].seen && fabsf(fills[j].range / range - 1) < 0.02f && fabs(fills[j].at[0] - at[0]) + fabs(fills[j].at[1] - at[1]) + fabs(fills[j].at[2] - at[2]) < 3) l = &fills[j];
        }
        if (!l) {
            if (oldest->seen + 2 > frame_number) continue;               /* more lamps than places */
            l = oldest;
            memcpy(l->at, at, sizeof l->at);
            l->range = range; l->drawn = 0; l->slice = l->was = -1; l->moves = false; l->strength = 0;
        }
        l->seen = frame_number + 1;
        if (l->slice >= 0 && fill.frame == frame_number + 1) { fill.channel[i] = (uint32_t)l->slice; any = true; }
    }
    if (any) fill.reg = gp_fx_applied_register("vObjectFillLightColor");
}
int gp_enh_fill_lamps(uint32_t channel[4])
{
    if (fill.reg < 0) return -1;
    memcpy(channel, fill.channel, sizeof fill.channel); channel[3] = 255;
    return fill.reg;
}

static void fill_cube(fill_lamp *l, id<MTLTexture> map, bool still, bool fresh, const double light_[3])
{
    static int list[MAX_CASTERS];
    const int still_vote = world_vote();
    int n = 0;
    if (still && fresh && l->walls) { memset(l->walls, 0, WALLS * sizeof *l->walls); l->nwalls = 0; }
    for (int i = 0; i < torch.n; i++) if (!torch.casters[i].held && (torch.casters[i].vote == still_vote) == still && (!still || new_wall(l, &torch.casters[i]))) list[n++] = i;
    if (!n && !fresh) return;
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.depthAttachment.texture = map;
    rp.depthAttachment.loadAction = fresh ? MTLLoadActionClear : MTLLoadActionLoad;
    rp.depthAttachment.clearDepth = 1.0;
    rp.depthAttachment.storeAction = MTLStoreActionStore;
    rp.renderTargetArrayLength = 6;
    rp.renderTargetWidth = rp.renderTargetHeight = map.width;
    id<MTL4RenderCommandEncoder> enc = [D.cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) gp_fatal("Metal: cannot open the shadow map pass");
    GP_SYNC_BARRIER(enc);
    begin_casters(enc, (uint32_t)map.width, true);
    caster_constants cc = { .near = FILL_NEAR, .far = l->range * 1.05f, .faces = 0 | 1 << 3 | 2 << 6 | 3 << 9 | 4 << 12 | 5 << 15 };
    for (int i = 0; i < 3; i++) {
        double t = 0;
        for (int j = 0; j < 3; j++) t -= world.c.r[j][i] * light_[j];
        cc.m[i][0] = (float)(world.c.r[0][i] / world.c.px); cc.m[i][1] = (float)(world.c.r[1][i] / world.c.py); cc.m[i][2] = (float)world.c.r[2][i]; cc.m[i][3] = (float)t;
    }
    [vtable setAddress:gp_transient(&cc, sizeof cc, 256, NULL) atIndex:19];
    for (int i = 0; i < n; i++) draw_caster(enc, &torch.casters[list[i]], 6);
    [enc endEncoding];
}
/* before the first lamp, with the geometry and the ambient occlusion of this frame */
static void fill_masks(void)
{
    static const uint32_t res[4] = { 0, 256, 384, 512 }, blockers[4] = { 0, 8, 10, 12 }, taps[4] = { 0, 12, 12, 12 };
    static const float softness[4] = { 0, 1.0f, 1.1f, 1.2f };
    static double last;
    if (!gp_enh.pcss || !torch.n) return;
    const double time = CACurrentMediaTime();
    if (time - last > 0.7) for (int i = 0; i < FILLS; i++) fills[i].drawn = 0;            /* a level was loaded: other walls */
    last = time;
    /* the lamps of the last frame: the nearest first */
    fill_lamp *list[FILL_MASKS];
    double far[FILL_MASKS];
    int n = 0, wanted_ = 0;
    for (int i = 0; i < FILLS; i++) {
        fill_lamp *l = &fills[i];
        l->was = fill.frame == frame_number ? l->slice : -1;
        l->slice = -1;
        if (!l->seen || l->seen + 1 < frame_number + 1) continue;
        double d = 0;
        for (int j = 0; j < 3; j++) { double v = world.c.t[j]; for (int o = 0; o < 3; o++) v += world.c.r[j][o] * l->at[o]; d += v * v; }
        d = sqrt(d) - l->range - (l->was >= 0 ? 100 : 0);                    /* two lamps as far away as each other do not take turns */
        wanted_++;
        int at = n < FILL_MASKS ? n++ : FILL_MASKS;
        while (at > 0 && far[at - 1] > d) { if (at < FILL_MASKS) { far[at] = far[at - 1]; list[at] = list[at - 1]; } at--; }
        if (at < FILL_MASKS) { far[at] = d; list[at] = l; }
    }
    if (!n) return;
    /* a lamp keeps its slice, so that its history is found */
    uint32_t used = 0, valid = 0, count = 0;
    for (int i = 0; i < n; i++) if (list[i]->was >= 0 && !(used >> list[i]->was & 1)) { list[i]->slice = list[i]->was; used |= 1u << list[i]->slice; valid |= 1u << list[i]->slice; }
    for (int i = 0; i < n; i++) if (list[i]->slice < 0) { int s = 0; while (used >> s & 1) s++; list[i]->slice = s; used |= 1u << s; }
    while (count < FILL_MASKS && used >> count) count++;

    between_constants k = between();
    const NSUInteger w = k.size[0], h = k.size[1], hw = k.half_size[0], hh = k.half_size[1];
    const MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (fill.mask && (fill.mask.width != w || fill.mask.height != h)) { drop(&fill.mask); drop(&fill.now); for (int i = 0; i < 2; i++) drop(&fill.hist[i]); valid = 0; }
    if (!fill.mask) {
        fill.mask = layered(MTLPixelFormatRGBA8Unorm, w, h, 2, rw);
        fill.now = layered(MTLPixelFormatR8Unorm, hw, hh, FILL_MASKS, rw);
        for (int i = 0; i < 2; i++) fill.hist[i] = layered(MTLPixelFormatR8Unorm, hw, hh, FILL_MASKS, rw);
    }
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    /* 1. the maps. The walls that came into view are added; not more than three lamps start in one frame. */
    const uint32_t size = res[gp_enh.pcss];
    const int still_vote = world_vote();
    bool moving = false;
    for (int i = 0; i < torch.n && !moving; i++) moving = !torch.casters[i].held && torch.casters[i].vote != still_vote;
    int fresh = 0;
    double light_[FILL_MASKS][3];
    for (int i = 0; i < n; i++) {
        fill_lamp *l = list[i];
        for (int j = 0; j < 3; j++) { light_[i][j] = world.c.t[j]; for (int o = 0; o < 3; o++) light_[i][j] += world.c.r[j][o] * l->at[o]; }
        if (l->still && l->still.width != size) { drop(&l->still); drop(&l->moving); }
        if (!l->still) {
            l->still = texture(MTLTextureTypeCube, GP_ENH_MAP_FORMAT, size, size, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
            l->moving = texture(MTLTextureTypeCube, GP_ENH_MAP_FORMAT, size, size, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
            l->drawn = 0;
        }
        const bool first = !l->drawn;
        if (!first || fresh++ < 3) { fill_cube(l, l->still, true, first, light_[i]); l->drawn++; }
        l->moves = moving && far[i] < 1200;
        if (l->moves) fill_cube(l, l->moving, false, true, light_[i]);
    }
    gp_gputime_mark("fill lamps: shadow maps");
    /* 2. the masks */
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    [ce setArgumentTable:ctable];
    for (int i = 0; i < n; i++) {
        fill_lamp *l = list[i];
        if (!l->drawn) { l->slice = -1; continue; }
        mask_constants p = { .near = FILL_NEAR, .far = l->range * 1.05f, .range = l->range, .light = fminf(fmaxf(l->range * 0.03f, 8.0f), 28.0f) * softness[gp_enh.pcss], .size = { (uint32_t)w, (uint32_t)h },
                             .blockers = blockers[gp_enh.pcss], .taps = taps[gp_enh.pcss], .texel = 1.0f / (float)size, .limit = 0.22f * softness[gp_enh.pcss],
                             .shift = { D.jitter[0], D.jitter[1] }, .contact = l->moves, .frame = 1 + frame_number % 1024, .slack = 0.5f, .focus = 1 };
        memcpy(p.proj, k.proj, sizeof p.proj);
        for (int a = 0; a < 3; a++) for (int j = 0; j < 3; j++) { p.m[a][j] = (float)world.c.r[j][a]; p.m[a][3] -= (float)(world.c.r[j][a] * light_[i][j]); }
        const uint32_t slice = (uint32_t)l->slice;
        [ctable setAddress:gp_transient(&p, sizeof p, 256, NULL) atIndex:0];
        [ctable setAddress:gp_transient(&slice, sizeof slice, 256, NULL) atIndex:1];
        id<MTLTexture> const t[4] = { geometry, l->still, l->moving, fill.now };
        for (NSUInteger j = 0; j < 4; j++) [ctable setTexture:t[j].gpuResourceID atIndex:j];
        [ce setArgumentTable:ctable];
        [ce setComputePipelineState:kernel("lamp_shade", -1)];
        [ce dispatchThreads:MTLSizeMake(hw, hh, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    }
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "lamp_shade");
    k.count = count; k.valid = geometry_before() ? valid : 0; k.on = gp_enh.ao ? 1 : 0;
    /* A shadow that is there at once in one frame and gone in the next is seen as a flicker. When there are more lamps than masks, the
       farthest is the next to lose its own: it has faded by then. */
    for (int i = 0; i < 8; i++) k.dark[i] = 1;
    for (int i = 0; i < n; i++) {
        fill_lamp *l = list[i];
        if (l->slice < 0) continue;
        const bool leaves = wanted_ > FILL_MASKS && i == FILL_MASKS - 1;
        l->strength = leaves ? fmaxf(l->strength - 0.08f, 0) : fminf(l->strength + 0.08f, 1);
        k.dark[l->slice] = 1 + (fill_dark - 1) * l->strength;
    }
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    id<MTLTexture> const a[5] = { fill.now, fill.hist[fill.cur], fill.hist[fill.cur ^ 1], geometry, k.valid ? geometry_was : geometry };
    for (NSUInteger i = 0; i < 5; i++) [ctable setTexture:a[i].gpuResourceID atIndex:i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("lamp_accum", -1)];
    [ce dispatchThreads:MTLSizeMake(hw, hh, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "lamp_accum");
    fill.cur ^= 1;
    id<MTLTexture> const o[4] = { fill.hist[fill.cur], fill.mask, geometry, gp_enh.ao ? visibility : geometry_level[3] };
    for (NSUInteger i = 0; i < 4; i++) [ctable setTexture:o[i].gpuResourceID atIndex:i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("lamp_apply", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [ce endEncoding];
    gp_gputime_mark("lamp_apply");
    D.pass_invalid = true;
    fill.frame = frame_number + 1;
    ran[RAN_FILLS] += (uint32_t)n;
}
id<MTLTexture> gp_enh_lamp_masks(void) { return fill.mask; }

/* ================================================================ screen-space reflections */
typedef struct {
    float proj[4], prev[4][4];
    uint32_t size[2], traced[2], div, steps, frame, valid;
    float maxd, pad[3];
} ssr_constants;                                          /* struct SR of enhance.metal */
_Static_assert(sizeof(ssr_constants) == 128, "ssr_constants differs from the shader's struct");

/* the maps of the material about to be drawn into the opaque scene */
static void take_material(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    if (material && (material.width != bb->tex.width || material.height != bb->tex.height)) { drop(&material); drop(&surface_color); drop(&relief); }
    if (!material) material = texture(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    if (!surface_color) surface_color = texture(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    if (!relief) relief = texture(MTLTextureType2D, MTLPixelFormatRG16Snorm, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    if (!view.material) { view.material = D.material_clear = true; }
    D.gbuffer = material; D.gbuffer_color = surface_color; D.gbuffer_bump = relief;
    gaddr map = gp_fx_applied_texture("tSpecularMap");
    gp_res *r = map ? gp_res_at(rd32(map + 8)) : NULL;
    if (r && r->kind == R_TEXTURE && r->tex && gp_fx_applied_param("fMaxSpecularPower", 1, 1, &D.material_power)) D.material_map = rd32(map + 8);
    map = gp_fx_applied_texture("tDiffuseMap");
    r = map ? gp_res_at(rd32(map + 8)) : NULL;
    if (r && r->kind == R_TEXTURE && r->tex) D.color_map = rd32(map + 8);
}

/* Ambient occlusion, indirect light and reflections: what they need from each other and the pass that puts them onto the scene
   (enhance.metal, half_scene and apply_fs) */
enum { ON_AO = 1, ON_GI = 2, ON_SSR = 4, ON_BOUNCE = 8, SHOW_AO = 16, SHOW_GI = 32, SHOW_SSR = 64, SHOW_MATERIAL = 128, ON_GLOW = 256, ON_FAR = 512, ON_SWAP = 1024 };
typedef struct {
    float proj[4], prev[4][4];
    uint32_t size[2], half_size[2], traced[2], div, on;
    float light, mirror, swap, passed;
} apply_constants;                                        /* struct AP of enhance.metal */
_Static_assert(sizeof(apply_constants) == 128, "apply_constants differs from the shader's struct");
static apply_constants onto;
static id<MTLTexture> scene, scene_top;                   /* in linear light, at half size, with its mip levels */
static uint32_t scene_frame;

/* `light`: the indirect light of this frame (ON_GI) or of the last one (ON_BOUNCE) */
static void half_scene(id<MTL4ComputeCommandEncoder> ce, uint32_t on, id<MTLTexture> light_map)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    const NSUInteger w = onto.half_size[0], h = onto.half_size[1];
    scene_frame = frame_number;
    if (scene && (scene.width != w || scene.height != h)) { drop(&scene_top); drop(&scene); }
    NSUInteger mips = 1;
    while (mips < 6 && (MIN(w, h) >> mips) >= 4) mips++;
    if (!scene) { scene = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, mips, MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead); scene_top = level_view(scene, 0); }
    apply_constants k = onto;
    k.on = on;
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    id<MTLTexture> const t[6] = { bb->tex, scene_top, bb->tex, geometry, surface_color, light_map ? light_map : bb->tex };
    for (NSUInteger i = 0; i < 6; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("half_scene", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    if (mips > 1) {
        [ce barrierAfterEncoderStages:MTLStageDispatch beforeEncoderStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
        [ce generateMipmapsForTexture:scene];
    }
    [ce barrierAfterEncoderStages:MTLStageBlit | MTLStageDispatch beforeEncoderStages:MTLStageDispatch visibilityOptions:MTL4VisibilityOptionDevice];
    gp_gputime_mark_in(ce, "half_scene");
}

/* the nearest depth in tiles of 4x4, 8x8 ... 256x256 pixels */
#define NEAR_LEVELS 7
static id<MTLTexture> nearest_depth, nearest_level[NEAR_LEVELS];
static void near_depth(id<MTL4ComputeCommandEncoder> ce, int part)       /* 0, a barrier, 1, a barrier */
{
    gp_res *ds = gp_res_at(D.ds);
    const NSUInteger w = ((ds->tex.width + 255) & ~255ul) / 4, h = ((ds->tex.height + 255) & ~255ul) / 4;
    if (nearest_depth && (nearest_depth.width != w || nearest_depth.height != h)) { for (int i = 0; i < NEAR_LEVELS; i++) drop(&nearest_level[i]); drop(&nearest_depth); }
    if (!nearest_depth) {
        nearest_depth = texture(MTLTextureType2D, MTLPixelFormatR32Float, w, h, NEAR_LEVELS, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        for (NSUInteger i = 0; i < NEAR_LEVELS; i++) nearest_level[i] = level_view(nearest_depth, i);
    }
    [ctable setTexture:(part ? nearest_level[3] : ds->tex).gpuResourceID atIndex:0];
    for (NSUInteger i = 0; i < 4; i++) [ctable setTexture:nearest_level[part ? 3 + i : i].gpuResourceID atIndex:1 + i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel(part ? "near_next" : "near_prep", -1)];
    [ce setThreadgroupMemoryLength:64 * sizeof(float) atIndex:0];
    [ce dispatchThreads:MTLSizeMake(w >> 3 * part, h >> 3 * part, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}

static id<MTLTexture> slant;                              /* the Fresnel term of what reflects, at half size */
/* returns the reflected light of this frame */
static id<MTLTexture> reflections(id<MTL4ComputeCommandEncoder> ce, uint32_t before, id<MTLTexture> light_map)
{
    static const struct { uint32_t div, steps; } quality[4] = { { 0, 0 }, { 2, 32 }, { 2, 56 }, { 2, 72 } };
    static id<MTLTexture> now, hist[2], zhist[2];
    static uint32_t last_frame;
    static int cur;
    ran[RAN_SSR]++;
    const camera c = world.c;
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.ds);
    const NSUInteger w = bb->tex.width, h = bb->tex.height, div = quality[gp_enh.ssr].div, tw = (w + div - 1) / div, th = (h + div - 1) / div;
    if (now && (now.width != tw || now.height != th)) { drop(&now); for (int i = 0; i < 2; i++) { drop(&hist[i]); drop(&zhist[i]); } drop(&slant); last_frame = 0; }
    if (!now) {
        const MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        now = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, tw, th, 1, rw);
        slant = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, tw, th, 1, rw);
        for (int i = 0; i < 2; i++) { hist[i] = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, tw, th, 1, rw); zhist[i] = texture(MTLTextureType2D, MTLPixelFormatR32Float, tw, th, 1, rw); }
    }
    static const float strength[4] = { 0, 1.2f, 1.8f, 2.6f };
    ssr_constants k = { .proj = { (float)c.px, (float)c.py, (float)c.a, (float)c.b }, .size = { (uint32_t)w, (uint32_t)h }, .traced = { (uint32_t)tw, (uint32_t)th },
                        .div = (uint32_t)div, .steps = quality[gp_enh.ssr].steps, .frame = frame_number, .valid = world.valid && last_frame && last_frame + 1 == frame_number, .maxd = 2000.0f, .pad = { strength[gp_enh.ssr] } };
    memcpy(k.prev, world.prev, sizeof k.prev);
    last_frame = frame_number;

    onto.traced[0] = (uint32_t)tw; onto.traced[1] = (uint32_t)th; onto.div = (uint32_t)div; onto.mirror = strength[gp_enh.ssr];
    /* 1. the scene in linear light; 2. rays, mean over time */
    half_scene(ce, before, light_map);
    const uint64_t constants = gp_transient(&k, sizeof k, 256, NULL);
    [ctable setAddress:constants atIndex:0];
    [ctable setTexture:ds->tex.gpuResourceID atIndex:0];
    [ctable setTexture:scene.gpuResourceID atIndex:1];
    [ctable setTexture:material.gpuResourceID atIndex:2];
    [ctable setTexture:now.gpuResourceID atIndex:3];
    [ctable setTexture:geometry.gpuResourceID atIndex:4];
    [ctable setTexture:nearest_depth.gpuResourceID atIndex:5];
    [ctable setTexture:relief.gpuResourceID atIndex:6];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("ssr_trace", -1)];                /* every second pixel, the others in the next frame */
    [ce dispatchThreads:MTLSizeMake((tw + 1) / 2, th, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "ssr_trace");
    [ctable setTexture:now.gpuResourceID atIndex:0];
    [ctable setTexture:hist[cur].gpuResourceID atIndex:1];
    [ctable setTexture:zhist[cur].gpuResourceID atIndex:2];
    [ctable setTexture:geometry.gpuResourceID atIndex:3];
    [ctable setTexture:material.gpuResourceID atIndex:6];
    [ctable setTexture:slant.gpuResourceID atIndex:7];
    [ctable setTexture:relief.gpuResourceID atIndex:8];
    cur ^= 1;
    [ctable setTexture:hist[cur].gpuResourceID atIndex:4];
    [ctable setTexture:zhist[cur].gpuResourceID atIndex:5];
    [ce setComputePipelineState:kernel("ssr_accum", -1)];
    [ce dispatchThreads:MTLSizeMake(tw, th, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "ssr_accum");
    return hist[cur];
}

/* ================================================================ bounce light that stays (shaders/probes.metal) */
typedef struct {
    float proj[4], to_world[3][4], to_view[3][4], turn[3][4];
    int32_t cell0[4], probe0[4];
    uint32_t size[2], half_size[2];
    float cell, probe;
    uint32_t frame, count, rays; float strength; uint32_t walls, pad;
} probe_constants;                                        /* struct DD of probes.metal */
_Static_assert(sizeof(probe_constants) == 240, "probe_constants differs from the shader's struct");
enum { CELLS_X = 128, CELLS_Y = 64, PROBES_X = 32, PROBES_Y = 16, PROBES = PROBES_X * PROBES_Y * PROBES_X, PROBE_RAYS = 64, PROBES_NOW = 768 };
#define CELL 25.0
#define PROBE (4 * CELL)
static struct { id<MTLBuffer> cells, probes, rays, walls; id<MTLTexture> light, depth; uint64_t constants; } far;
static uint32_t probe_slot(const int32_t p[3]) { return (uint32_t)((p[0] & (PROBES_X - 1)) + PROBES_X * ((p[2] & (PROBES_X - 1)) + PROBES_X * (p[1] & (PROBES_Y - 1)))); }
/* The surfaces on the screen go into the grid, and some of the probes learn what light arrives at them. `scene` holds this frame. */
static void probes(id<MTL4ComputeCommandEncoder> ce)
{
    static const uint32_t updates[4] = { 0, 256, 512, PROBES_NOW };
    static uint32_t picked[PROBES], next;
    static int32_t level;
    static double seen, was[3];
    const camera *c = &world.c;
    const double s2 = c->r[2][0] * c->r[2][0] + c->r[2][1] * c->r[2][1] + c->r[2][2] * c->r[2][2];
    if (!far.cells) {
        far.cells = [gp_mtl newBufferWithLength:CELLS_X * CELLS_Y * CELLS_X * 16 options:MTLResourceStorageModePrivate];
        far.probes = [gp_mtl newBufferWithLength:PROBES * 16 options:MTLResourceStorageModePrivate];
        far.rays = [gp_mtl newBufferWithLength:PROBES_NOW * PROBE_RAYS * 8 options:MTLResourceStorageModePrivate];
        far.walls = [gp_mtl newBufferWithLength:PROBES * (4 + WALL_CELLS) options:MTLResourceStorageModePrivate];
        if (!far.cells || !far.probes || !far.rays || !far.walls) gp_fatal("Metal: no memory for the light probes");
        gp_residency_add(far.cells); gp_residency_add(far.probes); gp_residency_add(far.rays); gp_residency_add(far.walls);
        far.light = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, 1024, 1024, 1, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        far.depth = texture(MTLTextureType2D, MTLPixelFormatRG16Float, 1280, 1280, 1, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
        [ce fillBuffer:far.cells range:NSMakeRange(0, far.cells.length) value:0];
        [ce fillBuffer:far.probes range:NSMakeRange(0, far.probes.length) value:0];
        [ce fillBuffer:far.walls range:NSMakeRange(0, far.walls.length) value:0];
        [ce barrierAfterEncoderStages:MTLStageBlit beforeEncoderStages:MTLStageDispatch visibilityOptions:MTL4VisibilityOptionDevice];
    }
    probe_constants k = { .proj = { (float)c->px, (float)c->py, (float)c->a, (float)c->b }, .size = { onto.size[0], onto.size[1] }, .half_size = { onto.half_size[0], onto.half_size[1] },
                          .cell = (float)CELL, .probe = (float)PROBE, .frame = frame_number, .rays = PROBE_RAYS, .strength = probes_most };
    double at[3], ahead[3], moved = 0;
    for (int i = 0; i < 3; i++) {
        double t = 0;
        for (int j = 0; j < 3; j++) { k.to_view[i][j] = (float)c->r[i][j]; k.to_world[i][j] = (float)(c->r[j][i] / s2); t -= c->r[j][i] * c->t[j] / s2; }
        k.to_view[i][3] = (float)c->t[i]; k.to_world[i][3] = (float)t;
        at[i] = t; ahead[i] = c->r[2][i] / sqrt(s2); moved = fmax(moved, fabs(t - was[i])); was[i] = t;
    }
    /* another level uses the same places again: after a pause as long as loading takes, or a jump, nothing is known */
    const double time = CACurrentMediaTime();
    if (!level || time - seen > 1.5 || moved > 1000) level++;
    seen = time;
    int32_t centre[3];
    static const int32_t half[3] = { PROBES_X / 2, PROBES_Y / 2, PROBES_X / 2 };
    for (int i = 0; i < 3; i++) { centre[i] = (int32_t)floor(at[i] / PROBE); k.probe0[i] = centre[i] - half[i]; k.cell0[i] = 4 * k.probe0[i]; }
    k.cell0[3] = level;
    /* a random rotation (Shoemake 1992) */
    const double u = drand48(), v = 2 * M_PI * drand48(), w = 2 * M_PI * drand48(), q[4] = { sqrt(1 - u) * sin(v), sqrt(1 - u) * cos(v), sqrt(u) * sin(w), sqrt(u) * cos(w) };
    const double turn[3][3] = { { 1 - 2 * (q[1] * q[1] + q[2] * q[2]), 2 * (q[0] * q[1] - q[2] * q[3]), 2 * (q[0] * q[2] + q[1] * q[3]) },
                                { 2 * (q[0] * q[1] + q[2] * q[3]), 1 - 2 * (q[0] * q[0] + q[2] * q[2]), 2 * (q[1] * q[2] - q[0] * q[3]) },
                                { 2 * (q[0] * q[2] - q[1] * q[3]), 2 * (q[1] * q[2] + q[0] * q[3]), 1 - 2 * (q[0] * q[0] + q[1] * q[1]) } };
    for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) k.turn[i][j] = (float)turn[i][j];
    /* three quarters of the updates are for probes around the player and in front, the others for all in turn */
    int32_t list[PROBES_NOW][4];
    const uint32_t many = updates[gp_enh.gi];
    for (uint32_t tries = 0; k.count < many * 3 / 4 && tries < 4 * many; tries++) {
        int32_t p[3];
        for (int i = 0; i < 3; i++) p[i] = (int32_t)floor(at[i] / PROBE + 3 * ahead[i] + (i == 1 ? 6 : 12) * (drand48() - 0.5));
        const uint32_t s = probe_slot(p);
        if (picked[s] == frame_number) continue;
        picked[s] = frame_number;
        for (int i = 0; i < 3; i++) list[k.count][i] = p[i];
        list[k.count++][3] = 0;
    }
    for (uint32_t tries = 0; k.count < many && tries < many; tries++, next = (next + 5) % PROBES) {
        const int32_t s[3] = { (int32_t)next % PROBES_X, (int32_t)next / (PROBES_X * PROBES_X), (int32_t)next / PROBES_X % PROBES_X };
        if (picked[next] == frame_number) continue;
        picked[next] = frame_number;
        for (int i = 0; i < 3; i++) list[k.count][i] = k.probe0[i] + ((s[i] - k.probe0[i]) & (i == 1 ? PROBES_Y - 1 : PROBES_X - 1));
        list[k.count++][3] = 0;
    }
    if (!stays) k.count = 0;
    enum { WALLS_NOW = 1024 };
    static gp_wall_block fresh[WALLS_NOW];
    const uint32_t nfresh = gp_walls_new(k.probe0, fresh, WALLS_NOW, &k.walls);
    if (!walls_on) k.walls = 0;
    far.constants = gp_transient(&k, sizeof k, 256, NULL);
    [ctable setAddress:far.constants atIndex:0];
    [ctable setAddress:far.cells.gpuAddress atIndex:1];
    const uint64_t probe_list = gp_transient(list, 16 * many, 256, NULL);
    [ctable setAddress:probe_list atIndex:2];
    [ctable setAddress:far.rays.gpuAddress atIndex:3];
    [ctable setAddress:far.probes.gpuAddress atIndex:4];
    [ctable setAddress:far.walls.gpuAddress atIndex:5];
    [ce setArgumentTable:ctable];
#define STEP(p, tx, ty, tz, gx, gy, gz) do { [ce setComputePipelineState:kernel(p, -1)]; [ce dispatchThreads:MTLSizeMake(tx, ty, tz) threadsPerThreadgroup:MTLSizeMake(gx, gy, gz)]; } while (0)
    [ctable setTexture:geometry.gpuResourceID atIndex:0];
    [ctable setTexture:scene.gpuResourceID atIndex:1];
    if (nfresh) {
        [ctable setAddress:gp_transient(fresh, nfresh * (uint32_t)sizeof *fresh, 256, NULL) atIndex:2];
        STEP("dd_walls", nfresh, 1, 1, 32, 1, 1);
        between_dispatches(ce);
        [ctable setAddress:probe_list atIndex:2];
    }
    if (!k.count) return;
    STEP("dd_forget", CELLS_X, CELLS_Y / 8, CELLS_X, 8, 8, 1);
    between_dispatches(ce);
    STEP("dd_remember", (k.half_size[0] + 1) / 2, (k.half_size[1] + 1) / 2, 1, 8, 8, 1);
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "dd_remember");
    STEP("dd_trace", PROBE_RAYS, k.count, 1, 32, 1, 1);
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "dd_trace");
    [ctable setTexture:far.light.gpuResourceID atIndex:0];
    [ctable setTexture:far.depth.gpuResourceID atIndex:1];
    STEP("dd_light", 8, 8, k.count, 8, 8, 1);
    STEP("dd_depth", 10, 10, k.count, 10, 10, 1);
    between_dispatches(ce);
    STEP("dd_done", k.count, 1, 1, 32, 1, 1);
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "dd_light");
#undef STEP
}

/* ================================================================ indirect light */
typedef struct {
    float proj[4], prev[4][4];
    uint32_t size[2], traced[2], slices, steps, frame, valid;
    float radius, intensity, thickness; uint32_t show;
} indirect_constants;                                     /* struct GI of indirect.metal */
_Static_assert(sizeof(indirect_constants) == 128, "indirect_constants differs from the shader's struct");
/* returns the light on the surfaces, at half size */
static id<MTLTexture> indirect_light(id<MTL4ComputeCommandEncoder> ce, uint32_t before)
{
    static const struct { uint32_t slices, steps; } quality[4] = { { 0, 0 }, { 1, 8 }, { 2, 8 }, { 2, 12 } };
    static const float part[4] = { 0, 0.55f, 0.8f, 1.0f };
    const float strength[4] = { 0, part[1] * bounce_most, part[2] * bounce_most, bounce_most };
    static id<MTLTexture> now, hist[2], smooth[2];
    static uint32_t last_frame;
    static int cur;
    ran[RAN_GI]++;
    gp_res *bb = gp_res_at(D.backbuffer);
    const NSUInteger w = bb->tex.width, h = bb->tex.height, tw = (w + 1) / 2, th = (h + 1) / 2;
    if (now && (now.width != tw || now.height != th)) { drop(&now); for (int i = 0; i < 2; i++) { drop(&hist[i]); drop(&smooth[i]); } last_frame = 0; }
    if (!now) {
        const MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        now = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, tw, th, 1, rw);
        for (int i = 0; i < 2; i++) { hist[i] = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, tw, th, 1, rw); smooth[i] = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, tw, th, 1, rw); }
    }
    indirect_constants k = { .proj = { (float)world.c.px, (float)world.c.py, (float)world.c.a, (float)world.c.b }, .size = { (uint32_t)w, (uint32_t)h }, .traced = { (uint32_t)tw, (uint32_t)th },
                             .slices = quality[gp_enh.gi].slices, .steps = quality[gp_enh.gi].steps, .frame = frame_number, .valid = world.valid && last_frame && last_frame + 1 == frame_number,
                             .radius = 500.0f, .intensity = strength[gp_enh.gi], .thickness = 25.0f };
    memcpy(k.prev, world.prev, sizeof k.prev);
    last_frame = frame_number;
    onto.light = strength[gp_enh.gi];
    half_scene(ce, before | (stays ? ON_FAR : 0) | (k.valid ? ON_BOUNCE : 0), hist[cur]);
    probes(ce);
    const MTLSize grid = MTLSizeMake(tw, th, 1), group = MTLSizeMake(8, 8, 1);
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ctable setAddress:far.constants atIndex:1];
    [ctable setAddress:far.probes.gpuAddress atIndex:2];
    [ce setArgumentTable:ctable];
#define PASS(p, ...) do { id<MTLTexture> const t_[] = { __VA_ARGS__ }; for (NSUInteger i_ = 0; i_ < sizeof t_ / sizeof *t_; i_++) [ctable setTexture:t_[i_].gpuResourceID atIndex:i_]; \
        [ce setComputePipelineState:kernel(p, -1)]; [ce dispatchThreads:grid threadsPerThreadgroup:group]; between_dispatches(ce); gp_gputime_mark_in(ce, p); } while (0)
    PASS("gi_trace", geometry, scene, now, far.light, far.depth);
    PASS("gi_accum", now, hist[cur], hist[cur ^ 1]);
    cur ^= 1;
    id<MTLTexture> from = hist[cur];
    for (int i = 0; i < 3; i++) {
        const int32_t gap = 1 << i;
        [ctable setAddress:gp_transient(&gap, sizeof gap, 256, NULL) atIndex:1];
        PASS("gi_blur", from, geometry, smooth[i & 1]);
        from = smooth[i & 1];
    }
#undef PASS
    return from;
}

/* ================================================================ SMAA */
typedef struct { float proj[4], prev[4][4]; uint32_t size[2], overlay, pad; } motion_constants;     /* struct MO of smaa.metal */
_Static_assert(sizeof(motion_constants) == 96, "motion_constants differs from the shader's struct");
static id<MTLTexture> motion[2];                          /* of the even and the odd frames */

static void draw_movers(bool hands);
static void draw_motion(const camera *c, bool overlay)
{
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.auto_depth);
    motion_constants k = { .proj = { (float)c->px, (float)c->py, (float)c->a, (float)c->b }, .size = { (uint32_t)bb->tex.width, (uint32_t)bb->tex.height }, .overlay = overlay };
    memcpy(k.prev, world.prev, sizeof k.prev);
    full_screen(@"motion_fs", ds->tex, motion[frame_number & 1], overlay ? OVER : REPLACE, &k, sizeof k);
}
/* the end of the world's view: its depth is about to be cleared for the weapon in the player's hands */
static void world_done(void)
{
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.auto_depth);
    if (!(gp_enh.smaa || gp_enh.blur || gp_enh.temporal) || view.motion || !view.ambient || view.index != view.main || !ds || !world_update()) return;
    const NSUInteger w = bb->tex.width, h = bb->tex.height;
    if (ds->tex.width != w || ds->tex.height != h) return;
    if (motion[0] && (motion[0].width != w || motion[0].height != h)) for (int i = 0; i < 2; i++) drop(&motion[i]);
    if (!motion[0]) for (int i = 0; i < 2; i++) motion[i] = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    draw_motion(&world.c, false);
    view.motion = true;
    draw_movers(false);
}
/* the end of the scene: the motion of the weapon */
static void hands_done(void)
{
    camera c;
    if (!view.motion || view.index == view.main || !view.ambient || !world_camera(&c)) return;
    draw_motion(&c, true);
    draw_movers(true);
}

/* ---------------------------------------------------------------- motion blur (shaders/blur.metal) */
typedef struct {
    uint64_t key;                     /* the same surface in two frames */
    gp_enh_draw draw; uint32_t slot;
    bool model, hands, placed, taken; /* hands: of the player's weapon; placed: `place` is known; taken: already found its successor */
    float clip[16], place[3][4];      /* object -> clip space; object -> world */
    float constants[256][4];
} mover;
static struct { mover *list; int n; } movers[2];          /* of the even and the odd frames */

int gp_enh_moves(void)
{
    if (!(gp_enh.blur || gp_enh.temporal) || !view.scene || view.index < view.main || D.rt[0] != D.backbuffer || strcmp(gp_fx_last_technique, "Ambient") || !D.rs[14] || !on_backbuffer()) return -1;
    const gp_res *vb = gp_res_at(D.streams[0].vb);
    if (!vb || (vb->usage & 0x200)) return -1;             /* D3DUSAGE_DYNAMIC: the last frame's vertices are gone */
    const int n = movers[frame_number & 1].n;
    return n < GP_ENH_MOVERS ? n : -1;
}
void gp_enh_mover(const gp_enh_draw *d, uint32_t slot, bool model, const void *constants)
{
    typeof(movers[0]) *now = &movers[frame_number & 1];
    if (!now->list) now->list = calloc(GP_ENH_MOVERS, sizeof *now->list);
    if (!now->list || now->n >= GP_ENH_MOVERS) return;
    mover *m = &now->list[now->n];
    if (!gp_fx_applied_param("mObjectToClip", 4, 4, m->clip)) return;
    now->n++;
    m->draw = *d; m->slot = slot; m->model = model; m->hands = view.index != view.main; m->placed = m->taken = false;
    const uint64_t part[8] = { D.vs, D.streams[0].vb, D.streams[0].offset, D.indices, d->first, (uint64_t)(int64_t)d->base, d->count, d->indices };
    m->key = 1469598103934665603ull;
    for (int i = 0; i < 8; i++) m->key = (m->key ^ part[i]) * 1099511628211ull;
    memcpy(m->constants, constants, sizeof m->constants);
}
/* object -> world: through the view, back with the world's camera */
static bool place(mover *m)
{
    camera o;
    if (!camera_of(m->clip, &o)) return false;
    const camera *c = &world.c;
    for (int i = 0; i < 3; i++) {
        const double s2 = c->r[0][0] * c->r[0][0] + c->r[0][1] * c->r[0][1] + c->r[0][2] * c->r[0][2];
        for (int j = 0; j < 3; j++) m->place[i][j] = (float)((c->r[0][i] * o.r[0][j] + c->r[1][i] * o.r[1][j] + c->r[2][i] * o.r[2][j]) / s2);
        m->place[i][3] = (float)((c->r[0][i] * (o.t[0] - c->t[0]) + c->r[1][i] * (o.t[1] - c->t[1]) + c->r[2][i] * (o.t[2] - c->t[2])) / s2);
    }
    return true;
}
/* The surfaces of the world (or of the weapon) that moved, over the motion of the camera. */
static void draw_movers(bool hands)
{
    typeof(movers[0]) *now = &movers[frame_number & 1], *last = &movers[(frame_number & 1) ^ 1];
    gp_res *ds = gp_res_at(D.auto_depth);
    if (!(gp_enh.blur || gp_enh.temporal) || !world.valid || !now->n || !ds) return;
    id<MTL4RenderCommandEncoder> enc = nil;
    int drawn = 0;
    for (int i = 0; i < now->n; i++) {
        mover *m = &now->list[i], *was = NULL;
        if (m->hands != hands) continue;
        if (!hands) m->placed = place(m);
        float nearest = 0;
        for (int j = 0; j < last->n; j++) {                /* of several alike the one that was closest */
            mover *o = &last->list[j];
            if (o->key != m->key || o->taken || o->hands != hands) continue;
            float d = 0;
            for (int a = 0; a < 3; a++) d += hands || !m->placed || !o->placed ? 0 : fabsf(m->place[a][3] - o->place[a][3]);
            if (m->model) for (int a = 0; a < 3; a++) d += fabsf(m->constants[a][3] - o->constants[a][3]);
            if (!was || d < nearest) { was = o; nearest = d; }
        }
        if (!was) continue;
        was->taken = true;
        if (!hands && !m->model && m->placed && was->placed) {                   /* stands still: the camera's motion is enough */
            bool same = true;
            for (int a = 0; a < 3 && same; a++) {
                for (int b = 0; b < 3; b++) same = same && fabsf(m->place[a][b] - was->place[a][b]) < 5e-4f;
                same = same && fabsf(m->place[a][3] - was->place[a][3]) < 0.1f;
            }
            if (same) continue;
        }
        id<MTLRenderPipelineState> p = gp_d3d9_mover_pipeline(m->slot, ds->tex.pixelFormat);
        if (!p) continue;
        const uint64_t constants = gp_transient(was->constants, sizeof was->constants, 256, NULL);
        if (!enc) {
            gp_d3d9_begin_frame();
            gp_d3d9_end_pass();
            MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
            rp.colorAttachments[0].texture = motion[frame_number & 1];
            rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            rp.depthAttachment.texture = rp.stencilAttachment.texture = ds->tex;
            rp.depthAttachment.loadAction = rp.stencilAttachment.loadAction = MTLLoadActionLoad;
            rp.depthAttachment.storeAction = rp.stencilAttachment.storeAction = MTLStoreActionStore;
            enc = [D.cmd renderCommandEncoderWithDescriptor:rp];
            if (!enc) gp_fatal("Metal: cannot open the motion pass");
            GP_SYNC_BARRIER(enc);
            static id<MTLDepthStencilState> behind;
            if (!behind) {
                MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
                d.depthCompareFunction = MTLCompareFunctionLessEqual;
                behind = [gp_mtl newDepthStencilStateWithDescriptor:d];
            }
            [enc setDepthStencilState:behind];
            [enc setCullMode:MTLCullModeNone];
            [enc setViewport:(MTLViewport){ 0, 0, ds->tex.width, ds->tex.height, 0, 1 }];
        }
        const gp_enh_draw *c = &m->draw;
        [enc setRenderPipelineState:p];
        /* the game's own bias, which holds the weapon in front of the walls; a little more, as another shader may place the surface differently */
        [enc setDepthBias:c->bias - 16 slopeScale:c->slope - 1 clamp:0];
        for (int s = 0; s < 16; s++) if (c->streams & (1u << s)) [vtable setAddress:c->addr[s] attributeStride:c->stride[s] atIndex:(NSUInteger)s];
        [vtable setAddress:c->constants atIndex:16];
        [vtable setAddress:c->misc atIndex:17];
        [vtable setAddress:c->ints atIndex:18];
        [vtable setAddress:constants atIndex:19];
        [enc setArgumentTable:vtable atStages:MTLRenderStageVertex];
        if (c->indexed) [enc drawIndexedPrimitives:c->prim indexCount:c->count indexType:c->index_type indexBuffer:c->indices indexBufferLength:c->index_bytes instanceCount:1 baseVertex:c->base baseInstance:0];
        else [enc drawPrimitives:c->prim vertexStart:c->first vertexCount:c->count];
        drawn++;
    }
    if (gp_debug_tracing()) gp_log("T motion of %s: %d of %d surfaces", hands ? "the weapon" : "the world", drawn, now->n);
    if (!enc) return;
    [enc endEncoding];
    gp_gputime_mark("motion of objects");
    D.pass_invalid = true;
}
static id<MTLTexture> area_texture(void (*fill)(uint8_t *), NSUInteger w, NSUInteger h)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gp_mtl newTextureWithDescriptor:d];
    uint8_t *data = malloc(w * h * 2);
    if (!t || !data) gp_fatal("SMAA: no memory for an area texture");
    gp_residency_add(t);
    fill(data);
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:data bytesPerRow:w * 2];
    free(data);
    return t;
}
static void smaa(void)
{
    static id<MTLTexture> edges, weights, blended[2], ortho, diag;
    static uint32_t last_frame;
    static float last_jitter;
    gp_res *bb = gp_res_at(D.backbuffer);
    const NSUInteger w = bb->tex.width, h = bb->tex.height;
    const MTLTextureUsage use = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    if (!ortho) {
        ortho = area_texture(gp_smaa_ortho, 16 * GP_SMAA_ORTHO, GP_SMAA_SETS * GP_SMAA_ORTHO);
        diag = area_texture(gp_smaa_diag, 4 * GP_SMAA_DIAG, GP_SMAA_SETS * 4 * GP_SMAA_DIAG);
    }
    if (edges && (edges.width != w || edges.height != h)) { drop(&edges); drop(&weights); drop(&blended[0]); drop(&blended[1]); last_frame = 0; }
    if (!edges) {
        edges = texture(MTLTextureType2D, MTLPixelFormatRG8Unorm, w, h, 1, use);
        weights = texture(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, w, h, 1, use);
        for (int i = 0; i < 2; i++) blended[i] = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, use);
    }
    const uint32_t at = frame_number & 1, known = view.motion;
    id<MTLTexture> speed = known ? motion[at] : edges;     /* not read when unknown */
    bind_extra(1, known ? speed : weights);
    full_screen(@"smaa_edges", bb->tex, edges, REPLACE, &known, sizeof known);
    /* the area textures know the offsets of both frames */
    const int32_t set = D.jitter[0] > 0 ? 1 : D.jitter[0] < 0 ? 2 : 0, sets[4] = { set, set, set, 0 };
    bind_extra(1, diag); bind_extra(2, ortho);
    full_screen(@"smaa_weights", edges, weights, REPLACE, sets, sizeof sets);
    const uint32_t temporal = gp_enh.smaa == 2 && known;
    bind_extra(1, weights); bind_extra(2, speed);
    full_screen(@"smaa_blend", bb->tex, blended[at], REPLACE, &temporal, sizeof temporal);
    const uint32_t history = temporal && world.valid && last_frame && last_frame + 1 == frame_number && D.jitter[0] != 0 && last_jitter == -D.jitter[0];
    bind_extra(1, blended[at ^ 1]); bind_extra(2, speed); bind_extra(3, known ? motion[at ^ 1] : edges);
    full_screen(@"smaa_resolve", blended[at], bb->tex, REPLACE, &history, sizeof history);
    last_frame = temporal ? frame_number : 0;
    last_jitter = D.jitter[0];
}

/* ================================================================ bloom */
#define BLOOM_LEVELS 6
typedef struct { float texel[2], step[2], threshold, knee, scale, pad; } bloom_constants;       /* struct BP of enhance.metal */
/* returns the glow, and in k how it is added */
static id<MTLTexture> bloom(id<MTLTexture> scene, bloom_constants *out)
{
    static id<MTLTexture> level[BLOOM_LEVELS];
    static const float intensity[4] = { 0, 0.6f, 1.0f, 1.5f };
    bloom_constants k = { .threshold = 0.55f, .knee = 0.25f, .scale = intensity[gp_enh.bloom] / BLOOM_LEVELS };
    const NSUInteger w = scene.width, h = scene.height;
    if (level[0] && (level[0].width != w / 2 || level[0].height != h / 2)) for (int i = 0; i < BLOOM_LEVELS; i++) drop(&level[i]);
    if (!level[0]) for (int i = 0; i < BLOOM_LEVELS; i++) level[i] = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, MAX(w >> (i + 1), 1u), MAX(h >> (i + 1), 1u), 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
#define SIZES(out, sx, sy) (k.texel[0] = 1.0f / (float)(out).width, k.texel[1] = 1.0f / (float)(out).height, k.step[0] = (sx), k.step[1] = (sy))
    SIZES(level[0], 1.0f / (float)w, 1.0f / (float)h);
    full_screen(@"bloom_pre_fs", scene, level[0], REPLACE, &k, sizeof k);
    for (int i = 1; i < BLOOM_LEVELS; i++) {
        SIZES(level[i], 0.5f / (float)level[i].width, 0.5f / (float)level[i].height);
        full_screen(@"bloom_down_fs", level[i - 1], level[i], REPLACE, &k, sizeof k);
    }
    for (int i = BLOOM_LEVELS - 2; i >= 0; i--) {          /* each level adds the ones below it */
        SIZES(level[i], 0.5f / (float)level[i].width, 0.5f / (float)level[i].height);
        full_screen(@"bloom_up_fs", level[i + 1], level[i], ADD, &k, sizeof k);
    }
    SIZES(scene, 0.5f / (float)w, 0.5f / (float)h);
    *out = k;
    return level[0];
#undef SIZES
}

/* ================================================================ tone mapping, the size of the scene */
/* The back buffer's texture. `full` has the game's resolution. While the scene is drawn smaller (MetalFX), `small` and
   `small_depth` take its place, until the scene is scaled up into `full` before the first HUD draw. */
static id<MTLTexture> full, full_depth, small, small_depth, spares[2];   /* spares: the scene is mapped from one texture into the other, small and full */
#define spare spares[gp_res_at(D.backbuffer)->tex == full]
static uint32_t last_copy;                                /* a copy of the unmapped scene that nothing was drawn after */

MTLPixelFormat gp_enh_backbuffer_format(void)
{
    return gp_enh.tonemap || gp_enh.hdr ? MTLPixelFormatRGBA16Float : gp_enh.banding ? MTLPixelFormatRGBA16Unorm : MTLPixelFormatBGRA8Unorm;
}

static float fixed_headroom(void)
{
    static float fixed = -1;
    if (fixed < 0) fixed = getenv("GP_HEADROOM") ? (float)atof(getenv("GP_HEADROOM")) : 0;
    return fixed;
}
static float display_headroom(void)
{
    float h = fixed_headroom() > 0 ? fixed_headroom() : (float)NSScreen.mainScreen.maximumExtendedDynamicRangeColorComponentValue;
    return h > 1.0f ? fminf(h, 16.0f) : 1.0f;
}
/* cd/m2 of the display's SDR white. macOS does not tell it. Apple's displays offer their largest headroom at an SDR white of
   100 cd/m2, and the headroom falls as the user makes the screen brighter, so the quotient gives a good estimate. */
static float sdr_white(void)
{
    float most = fixed_headroom() > 0 ? 16.0f : (float)NSScreen.mainScreen.maximumPotentialExtendedDynamicRangeColorComponentValue;
    float h = display_headroom();
    return most > h ? 100.0f * most / h : 100.0f;
}
float gp_enh_headroom(void) { return gp_enh.peak ? fmaxf((float)gp_enh.peak / sdr_white(), 1.0f) : display_headroom(); }
float gp_enh_paper_white(void)
{
    if (!gp_enh.hdr || !gp_enh.paper) return 1.0f;
    return fminf((float)gp_enh.paper / sdr_white(), gp_enh_headroom());
}

static void clear_depth(id<MTLTexture> t)
{
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    MTL4RenderPassDescriptor *rp = [MTL4RenderPassDescriptor new];
    rp.depthAttachment.texture = rp.stencilAttachment.texture = t;
    rp.depthAttachment.loadAction = rp.stencilAttachment.loadAction = MTLLoadActionClear;
    rp.depthAttachment.storeAction = rp.stencilAttachment.storeAction = MTLStoreActionStore;
    rp.depthAttachment.clearDepth = 1.0;
    id<MTL4RenderCommandEncoder> enc = [D.cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) gp_fatal("Metal: cannot clear the depth buffer");
    GP_SYNC_BARRIER(enc);
    [enc endEncoding];
    D.pass_invalid = true;
}

/* a texture like the scene's, to draw the next version of it into; then swap_scene() */
static void need_spare(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    if (spare && (spare.width != bb->tex.width || spare.height != bb->tex.height || spare.pixelFormat != bb->tex.pixelFormat)) drop(&spare);
    if (!spare) spare = texture(MTLTextureType2D, bb->tex.pixelFormat, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
}
static void swap_scene(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    const bool whole = bb->tex == full;
    id<MTLTexture> t = bb->tex;
    bb->tex = spares[whole]; spares[whole] = t;
    if (whole) full = bb->tex; else small = bb->tex;
}

typedef struct { float proj[4], prev[4][4]; uint32_t size[2], tile, camera; float open, most; uint32_t held, pad; } blur_constants;   /* struct BL of blur.metal */
_Static_assert(sizeof(blur_constants) == 112, "blur_constants differs from the shader's struct");
static double frame_time = 1.0 / 60;                      /* the mean of the last frames, in seconds */
static void motion_blur(void)
{
    static id<MTLTexture> speed, tile, near;
    if (!view.motion || !world.valid) return;
    gp_res *bb = gp_res_at(D.backbuffer);
    const NSUInteger w = bb->tex.width, h = bb->tex.height, t = MAX((h + 53) / 54, 4u), tw = (w + t - 1) / t, th = (h + t - 1) / t;
    if (speed && (speed.width != w || speed.height != h)) { drop(&speed); drop(&tile); drop(&near); }
    if (!speed) {
        const MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        speed = texture(MTLTextureType2D, MTLPixelFormatRGBA16Float, w, h, 1, rw);
        tile = texture(MTLTextureType2D, MTLPixelFormatRG16Float, tw, th, 1, rw);
        near = texture(MTLTextureType2D, MTLPixelFormatRG16Float, tw, th, 1, rw);
    }
    /* the shutter is open for a hundredth of a second, whatever the frame rate; the blur reaches half its length each way, into the next tile at most */
    blur_constants k = { .proj = { (float)world.c.px, (float)world.c.py, (float)world.c.a, (float)world.c.b }, .size = { (uint32_t)w, (uint32_t)h }, .tile = (uint32_t)t,
                         .camera = gp_enh.blur == 2, .open = (float)fmin(0.01 / frame_time, 1.5), .most = 2.0f * (float)t,
                         .held = geometry && geometry_frame == frame_number + 1 };
    memcpy(k.prev, world.prev, sizeof k.prev);
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
    [ctable setTexture:motion[frame_number & 1].gpuResourceID atIndex:0];
    [ctable setTexture:speed.gpuResourceID atIndex:1];
    [ctable setTexture:(k.held ? geometry : motion[frame_number & 1]).gpuResourceID atIndex:2];       /* not read when it is not known */
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("blur_prep", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    [ctable setTexture:speed.gpuResourceID atIndex:0];
    [ctable setTexture:tile.gpuResourceID atIndex:1];
    [ce setComputePipelineState:kernel("blur_tile", -1)];
    [ce dispatchThreads:MTLSizeMake(tw, th, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    [ctable setTexture:tile.gpuResourceID atIndex:0];
    [ctable setTexture:near.gpuResourceID atIndex:1];
    [ce setComputePipelineState:kernel("blur_near", -1)];
    [ce dispatchThreads:MTLSizeMake(tw, th, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [ce endEncoding];
    gp_gputime_mark("blur_near");
    need_spare();
    bind_extra(1, speed); bind_extra(2, near);
    full_screen(@"blur_fs", bb->tex, spare, REPLACE, &k, sizeof k);
    swap_scene();
    ran[RAN_BLUR]++;
}

/* ---------------------------------------------------------------- temporal MetalFX: what the scaler needs besides the image */
static id<MTLTexture> opaque_scene, added[2], scaler_motion, scaler_depth, scaler_mask;
/* the scene before the first translucent surface */
static void keep_opaque(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    if (opaque_scene && (opaque_scene.width != bb->tex.width || opaque_scene.height != bb->tex.height)) drop(&opaque_scene);
    if (!opaque_scene) opaque_scene = texture(MTLTextureType2D, MTLPixelFormatRG11B10Float, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    const float one = 1.0f;
    full_screen(@"copy_fs", bb->tex, opaque_scene, REPLACE, &one, sizeof one);
    view.opaque_kept = true;
}
static bool prepare_scaler(void)
{
    static uint32_t last_frame;
    gp_res *bb = gp_res_at(D.backbuffer);
    const NSUInteger w = bb->tex.width, h = bb->tex.height;
    if (!view.motion || !world.valid || motion[0].width != w || motion[0].height != h) return false;
    if (scaler_motion && (scaler_motion.width != w || scaler_motion.height != h)) { drop(&scaler_motion); drop(&scaler_depth); drop(&scaler_mask); drop(&added[0]); drop(&added[1]); last_frame = 0; }
    if (!scaler_motion) {
        const MTLTextureUsage rw = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        scaler_motion = texture(MTLTextureType2D, MTLPixelFormatRG16Float, w, h, 1, rw);
        scaler_depth = texture(MTLTextureType2D, MTLPixelFormatR32Float, w, h, 1, rw);
        scaler_mask = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, w, h, 1, rw);
        for (int i = 0; i < 2; i++) added[i] = texture(MTLTextureType2D, MTLPixelFormatR16Float, w, h, 1, rw);
    }
    const bool kept = view.opaque_kept && opaque_scene.width == w && opaque_scene.height == h;
    const uint32_t k[4] = { (uint32_t)w, (uint32_t)h, kept, kept && last_frame && last_frame + 1 == frame_number };
    last_frame = kept ? frame_number : 0;
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    id<MTLTexture> const t[8] = { motion[frame_number & 1], bb->tex, kept ? opaque_scene : bb->tex, added[(frame_number & 1) ^ 1], added[frame_number & 1], scaler_motion, scaler_depth, scaler_mask };
    for (NSUInteger i = 0; i < 8; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
    [ctable setAddress:gp_transient(k, sizeof k, 256, NULL) atIndex:0];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("scaler_prep", -1)];
    [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [ce endEncoding];
    gp_gputime_mark("scaler_prep");
    D.pass_invalid = true;
    return true;
}
/* The part of a pixel by which frame n is drawn aside, -0.5 to 0.5: Halton's sequence. The smaller the scene, the longer it is. */
static void aside(uint32_t n, float scale, float out[2])
{
    n = n % (uint32_t)ceilf(8.0f / (scale * scale)) + 1;
    for (uint32_t k = 0; k < 2; k++) {
        const uint32_t base = 2 + k;
        float f = 1, x = 0;
        for (uint32_t i = n; i; i /= base) { f /= (float)base; x += f * (float)(i % base); }
        out[k] = x - 0.5f;
    }
}

/* the end of the 3D scene: bloom, tone mapping, MetalFX. Without a scene the smaller image is only scaled up. */
/* ---------------------------------------------------------------- the look of a film camera (shaders/film.metal) */
/* Part of the GT7 tone mapping: with the original one the picture stays the original's. */
typedef struct { uint32_t size[2]; float aim, slow, passed, scale; uint32_t grain, fresh; } film_constants;        /* struct FM */
_Static_assert(sizeof(film_constants) == 32, "film_constants differs from the shader's struct");
static id<MTLBuffer> film_state;                          /* struct FilmFocus, and at FILM_TONE struct FilmTone */
enum { FILM_TONE = 256 };
static void film_measure(const char *name, id<MTLTexture> from, const film_constants *k, NSUInteger offset)
{
    if (!film_state) {
        if (!(film_state = [gp_mtl newBufferWithLength:2 * FILM_TONE options:MTLResourceStorageModePrivate])) gp_fatal("Metal: no memory for the look of the picture");
        gp_residency_add(film_state);
    }
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    [ctable setAddress:gp_transient(k, sizeof *k, 256, NULL) atIndex:0];
    [ctable setAddress:film_state.gpuAddress + offset atIndex:1];
    [ctable setTexture:from.gpuResourceID atIndex:0];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel(name, -1)];
    [ce setThreadgroupMemoryLength:256 * 16 atIndex:0];
    [ce dispatchThreads:MTLSizeMake(256, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [ce endEncoding];
    D.pass_invalid = true;
}
/* Soft backgrounds in scenes without a weapon in the hands, in slow motion and, less, when aiming. In all other play the lens draws everything sharp. */
static void depth_of_field(void)
{
    static double seen, ran_at, wide_since;
    static float wide, aim, slow;
    if (!gp_enh.tonemap || !(film_on & 2) || !world.ok || !geometry || geometry_frame != frame_number + 1) return;
    gp_res *bb = gp_res_at(D.backbuffer);
    const double time = CACurrentMediaTime(), passed = fmin(time - seen, 0.1);
    const bool fresh = time - seen > 1;
    seen = time;
    /* the widest view is the normal one: aiming narrows it */
    const float now = (float)world.c.py;
    if (fresh || !(wide > 0) || now <= wide * 1.02f) { if (fresh || !(wide > 0) || now < wide) wide = now; wide_since = time; }
    else if (!view.held && time - wide_since > 8) wide = now;                     /* another camera */
    const float zoomed = fminf(fmaxf((now / wide - 1.03f) / 0.12f, 0), 1), speed = gp_game_speed(), slower = fminf(fmaxf((0.95f - speed) / 0.25f, 0), 1);
    aim += (zoomed - aim) * (1 - expf(-(float)passed / 0.12f));
    slow += (slower - slow) * (1 - expf(-(float)passed / 0.25f));
    if (fresh) aim = slow = 0;
    if (!view.held || aim > 0.02f || slow > 0.02f) {
        film_constants k = { .size = { (uint32_t)bb->tex.width, (uint32_t)bb->tex.height }, .aim = aim, .slow = slow, .passed = (float)passed,
                             .scale = (float)bb->tex.height / 1080, .fresh = fresh || time - ran_at > 0.2 };
        ran_at = time;
        film_measure("film_focus", geometry, &k, 0);
        need_spare();
        bind_extra(1, geometry); [ctable setAddress:film_state.gpuAddress atIndex:1];
        full_screen(@"dof_fs", bb->tex, spare, REPLACE, &k, sizeof k);
        swap_scene();
    }
}
static void film_look(void)
{
    static double seen;
    if (!gp_enh.tonemap || !(film_on & 1)) return;
    gp_res *bb = gp_res_at(D.backbuffer);
    const double time = CACurrentMediaTime();
    film_constants k = { .size = { (uint32_t)bb->tex.width, (uint32_t)bb->tex.height }, .passed = (float)fmin(time - seen, 0.1),
                         .scale = (float)bb->tex.height / 1080, .grain = (uint32_t)(fmod(time, 3600) * 24), .fresh = time - seen > 1 };
    seen = time;
    film_measure("film_sum", bb->tex, &k, FILM_TONE);
    [ctable setAddress:film_state.gpuAddress + FILM_TONE atIndex:1];
    full_screen(@"film_fs", geometry ? geometry : bb->tex, bb->tex, OVER, &k, sizeof k);
}

static void map_scene(void)
{
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.auto_depth);
    const bool scene = view.scene;
    if (scene) { world_done(); hands_done(); depth_of_field(); }
    view.mapped = true;
    const bool combine = scene && gp_enh.temporal && prepare_scaler();
    bloom_constants glow = {0};
    id<MTLTexture> glow_map = nil;
    if (scene && gp_enh.bloom && MIN(bb->tex.width, bb->tex.height) >= 128) { glow_map = bloom(bb->tex, &glow); ran[RAN_BLOOM]++; }
    if (glow_map && bb->tex.pixelFormat != MTLPixelFormatRGBA16Float) full_screen(@"bloom_add_fs", glow_map, bb->tex, OVER, &glow, sizeof glow);
    if (scene && bb->tex.pixelFormat == MTLPixelFormatRGBA16Float) {
        need_spare();
        struct { uint32_t gt7, hdr; float headroom, white; bloom_constants bloom; } k = { (uint32_t)gp_enh.tonemap, (uint32_t)gp_enh.hdr, fmaxf(gp_enh_headroom() / gp_enh_paper_white(), 1.0f), 0, glow };
        /* the intensity I (ICtCp) of the brightest white: the PQ curve at 250 cd/m2 times the headroom */
        const float ym = powf(2.5f * (k.hdr ? k.headroom : 1.0f) / 100.0f, 0.1593017578125f);
        k.white = powf((0.8359375f + 18.8515625f * ym) / (1.0f + 18.6875f * ym), 78.84375f);
        bind_extra(1, glow_map ? glow_map : bb->tex);
        full_screen(@"tonemap_fs", bb->tex, spare, REPLACE, &k, sizeof k);
        ran[RAN_TONEMAP]++;
        swap_scene();
    }
    if (scene && gp_enh.smaa && !gp_enh.temporal) { smaa(); ran[RAN_SMAA]++; }
    if (scene && gp_enh.blur && !combine) motion_blur();
    const float jitter[2] = { D.jitter[0], D.jitter[1] };
    D.jitter[0] = D.jitter[1] = D.mip_bias = 0;
    const bool smaller = small && bb->tex == small;
    if (combine) {
        static uint32_t last_frame;
        gp_d3d9_begin_frame();
        gp_d3d9_end_pass();
        gp_present_combine_scene(D.cmd, bb->tex, full, scaler_motion, scaler_depth, scaler_mask, jitter, last_frame + 1 != frame_number);
        last_frame = frame_number;
        ran[RAN_TEMPORAL]++;
        gp_gputime_mark("temporal MetalFX");
        D.pass_invalid = true;
    }
    if (smaller) {
        if (!combine) {
            gp_d3d9_begin_frame();
            gp_d3d9_end_pass();
            gp_present_scale_scene(D.cmd, small, full, gp_enh.hdr);
        }
        ran[RAN_METALFX]++;
        bb->tex = full;
        if (ds && full_depth) { ds->tex = full_depth; clear_depth(full_depth); }
        D.scale_x = D.scale_y = 1; D.mip_bias = 0;
        D.pass_invalid = true;
    }
    if (combine && gp_enh.blur) motion_blur();
    if (scene) film_look();
    gp_res *copy = gp_res_at(last_copy);                  /* the game's copy of the finished scene, for its overlays */
    float one = 1.0f;
    if (copy && copy->tex) full_screen(@"copy_fs", bb->tex, copy->tex, REPLACE, &one, sizeof one);
    last_copy = 0;
}

/* the textures of the next frame */
static void set_targets(bool smaller, bool scene)
{
    gp_res *bb = gp_res_at(D.backbuffer), *ds = gp_res_at(D.auto_depth);
    if (!bb) return;
    const MTLPixelFormat f = gp_enh_backbuffer_format();
    if (!full) { full = bb->tex; full_depth = ds ? ds->tex : nil; }
    if (full.pixelFormat != f) {
        drop(&full);
        full = texture(MTLTextureType2D, f, bb->width, bb->height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    }
    for (int i = 0; i < 2; i++) if (spares[i] && spares[i].pixelFormat != f) drop(&spares[i]);
    if (!smaller) drop(&spares[0]);
    const NSUInteger w = MAX((bb->width * (uint32_t)gp_enh.metalfx + 50) / 100, 64u), h = MAX((bb->height * (uint32_t)gp_enh.metalfx + 50) / 100, 64u);
    if (small && (!smaller || small.width != w || small.height != h || small.pixelFormat != f)) { drop(&small); drop(&small_depth); }
    if (smaller && !small) {
        small = texture(MTLTextureType2D, f, w, h, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        if (ds) small_depth = texture(MTLTextureType2D, full_depth.pixelFormat, w, h, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        gp_log("MetalFX: the scene is drawn at %lux%lu and scaled up to %ux%u", (unsigned long)w, (unsigned long)h, bb->width, bb->height);
    }
    bb->tex = smaller ? small : full;
    if (ds) ds->tex = smaller ? small_depth : full_depth;
    D.scale_x = smaller ? (float)w / (float)bb->width : 1.0f;
    D.scale_y = smaller ? (float)h / (float)bb->height : 1.0f;
    D.mip_bias = (smaller ? log2f(D.scale_x) : 0.0f) - (gp_enh.temporal && scene ? 0.5f : 0.0f);       /* the texture detail of the full resolution; several frames show more */
    D.pass_invalid = true;
}
/* new back buffers: a 3D scene may follow before the next Present, and map_scene has to know which texture is the full one */
void gp_enh_new_targets(void) { set_targets(false, false); }
void gp_enh_reset(void) { drop(&full); drop(&full_depth); drop(&small); drop(&small_depth); drop(&spares[0]); drop(&spares[1]); last_copy = 0; }

/* ================================================================ HDR calibration image */
static id<MTLTexture> panel_text(int peak, int paper, int width, int height)
{
    static id<MTLTexture> t;
    static int made[4];
    const int want[4] = { peak, paper, width, height };
    if (t && !memcmp(want, made, sizeof want)) return t;
    memcpy(made, want, sizeof want);
    if (t) gp_d3d9_release_texture_later(t);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:(NSUInteger)width height:(NSUInteger)height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModeShared;
    t = [gp_mtl newTextureWithDescriptor:d];
    gp_residency_add(t);
    NSString *text = [NSString stringWithFormat:
        @"Peak brightness %@: raise it until the disc in the square just disappears. The ring must stay visible.\n"
        @"Paper white %@: the bar is the white of the menus. Choose what is comfortable to read.\n"
        @"Changes show when you leave the Performance menu.",
        peak ? [NSString stringWithFormat:@"%d", peak] : [NSString stringWithFormat:@"automatic (%.0f)", (double)(display_headroom() * sdr_white())],
        paper ? [NSString stringWithFormat:@"%d", paper] : [NSString stringWithFormat:@"automatic (%.0f)", (double)sdr_white()]];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(NULL, (size_t)width, (size_t)height, 8, (size_t)width * 4, cs, (uint32_t)kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaNoneSkipFirst);
    if (!cg) gp_fatal("cannot draw the calibration text");
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:cg flipped:NO];
    [text drawInRect:NSMakeRect(width * 0.035, 0, width * 0.93, height * 0.94)
      withAttributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:height * 0.145], NSForegroundColorAttributeName: NSColor.whiteColor }];
    [NSGraphicsContext restoreGraphicsState];
    [t replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)width, (NSUInteger)height) mipmapLevel:0 withBytes:CGBitmapContextGetData(cg) bytesPerRow:(NSUInteger)width * 4];
    CGContextRelease(cg); CGColorSpaceRelease(cs);
    return t;
}
static void calibration_image(void)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    const float h = floorf((float)bb->tex.height * 0.36f), w = floorf(h * 1.7f);
    struct { float origin[2], size[2], peak, paper; } k = { { floorf((float)bb->tex.width - w - h * 0.08f), floorf(h * 0.08f) }, { w, h }, gp_enh_headroom(), gp_enh_paper_white() };
    full_screen(@"calib_fs", panel_text(gp_enh.peak, gp_enh.paper, (int)w, (int)(h * 0.32f)), bb->tex, OVER, &k, sizeof k);
}

/* The flat light of the game goes where the indirect light goes, and the picture stays as bright as it was (enhance.metal, swap_sum) */
static id<MTLBuffer> swap_state;
static id<MTLTexture> scene_unfilled, scene_soft;         /* the scene before the fill lamps; the flat light alone */
static bool swap_light(id<MTL4ComputeCommandEncoder> ce, id<MTLTexture> light_map)
{
    static const float part[4] = { 0, 0.6f, 0.85f, 1.0f };
    static double seen;
    if (!view.soft || !light_map) return false;
    enum { SUMS = 256, SUM_BYTES = 17 * 4 };                /* struct Swap, struct SwapSum */
    const double time = CACurrentMediaTime(), passed = time - seen;
    seen = time;
    const bool first = !swap_state;
    if (first) {
        if (!(swap_state = [gp_mtl newBufferWithLength:SUMS + SUM_BYTES options:MTLResourceStorageModePrivate])) gp_fatal("Metal: no memory for the light of a picture");
        gp_residency_add(swap_state);
    }
    if (first || passed > 1) {                             /* another level, or back from the menu */
        [ce barrierAfterEncoderStages:MTLStageDispatch beforeEncoderStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
        [ce fillBuffer:swap_state range:NSMakeRange(0, swap_state.length) value:0];
        [ce barrierAfterEncoderStages:MTLStageBlit beforeEncoderStages:MTLStageDispatch visibilityOptions:MTL4VisibilityOptionDevice];
    }
    onto.swap = part[gp_enh.gi]; onto.passed = (float)fmin(passed, 0.1);
    [ctable setAddress:gp_transient(&onto, sizeof onto, 256, NULL) atIndex:0];
    [ctable setAddress:swap_state.gpuAddress atIndex:1];
    [ctable setAddress:swap_state.gpuAddress + SUMS atIndex:2];
    id<MTLTexture> const t[5] = { gp_res_at(D.backbuffer)->tex, geometry, light_map, surface_color, scene_soft };
    for (NSUInteger i = 0; i < 5; i++) [ctable setTexture:t[i].gpuResourceID atIndex:i];
    [ce setArgumentTable:ctable];
    [ce setComputePipelineState:kernel("swap_sum", -1)];
    [ce dispatchThreads:MTLSizeMake((onto.size[0] + 7) / 8, (onto.size[1] + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    between_dispatches(ce);
    [ce setComputePipelineState:kernel("swap_done", -1)];
    [ce dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    between_dispatches(ce);
    gp_gputime_mark_in(ce, "swap_sum");
    return true;
}

/* ================================================================ hooks */
static void surface_effects(void)
{
    uint32_t on = (gp_enh.gi && view.material ? ON_GI : 0) | (gp_enh.ssr && view.material ? ON_SSR : 0);
    if (!on) return;
    need_geometry(&world.c);
    gp_res *bb = gp_res_at(D.backbuffer);
    const uint32_t w = (uint32_t)bb->tex.width, h = (uint32_t)bb->tex.height;
    onto = (apply_constants){ .proj = { (float)world.c.px, (float)world.c.py, (float)world.c.a, (float)world.c.b }, .size = { w, h },
                              .half_size = { (w + 1) / 2, (h + 1) / 2 }, .traced = { w, h }, .div = 1 };
    memcpy(onto.prev, world.prev, sizeof onto.prev);
    gp_d3d9_begin_frame();
    gp_d3d9_end_pass();
    id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
    GP_SYNC_BARRIER(ce);
    id<MTLTexture> light_map = nil, mirrored = nil;
    const bool air = view.glow;
    if (air) { blur_glow(ce); on |= ON_GLOW; view.glow = false; }
    if (on & ON_SSR) { near_depth(ce, 0); between_dispatches(ce); near_depth(ce, 1); }
    if (air || on & ON_SSR) between_dispatches(ce);
    if (on & ON_GI) { light_map = indirect_light(ce, 0); if (swap_light(ce, light_map)) on |= ON_SWAP; }
    if (on & ON_SSR) mirrored = reflections(ce, on & ON_GI, light_map);
    [ce endEncoding];
    static int show = -1;                                  /* developer: ao, gi, ssr or material instead of the scene */
    if (show < 0) {
        const char *e = getenv("GP_SHOW") ? getenv("GP_SHOW") : "";
        show = !strcmp(e, "ao") ? SHOW_AO : !strcmp(e, "gi") ? SHOW_GI : !strcmp(e, "ssr") ? SHOW_SSR : !strcmp(e, "material") ? SHOW_MATERIAL : 0;
    }
    onto.on = on | (gp_enh.ao ? ON_AO : 0) | (uint32_t)(show == SHOW_AO && !gp_enh.ao ? 0 : show);
    id<MTLTexture> const none = geometry_level[3];
    bind_extra(1, geometry); bind_extra(2, light_map ? light_map : none); bind_extra(3, on & ON_GI ? surface_color : none);
    bind_extra(4, mirrored ? mirrored : none); bind_extra(5, on & ON_SSR ? material : none); bind_extra(6, air ? glow_map : none); bind_extra(7, on & ON_SSR ? slant : none);
    bind_extra(8, on & ON_SWAP ? scene_soft : none); if (swap_state) [ctable setAddress:swap_state.gpuAddress atIndex:1];
    full_screen(@"apply_fs", gp_enh.ao ? visibility : none, bb->tex, OVER, &onto, sizeof onto);
}

/* The scene with all of its lamps: holds back what is far brighter than white, and shades corners and gaps (enhance.metal, settle_fs) */
static void settle_light(void)
{
    if (!view.material || !view.based) return;
    gp_res *bb = gp_res_at(D.backbuffer);
    struct { float shade; uint32_t on; float pad[2]; } k = { 0.9f, (gp_enh.ao ? 1 : 0) | (bb->tex.pixelFormat == MTLPixelFormatRGBA16Float ? 2 : 0), { 0 } };
    if (!k.on) return;
    need_geometry(&world.c);
    bind_extra(1, geometry); bind_extra(2, surface_color); bind_extra(3, scene_base);
    full_screen(@"settle_fs", gp_enh.ao ? visibility : geometry_level[3], bb->tex, OVER, &k, sizeof k);
}

/* the opaque part of the weapon and the arms is finished */
static bool held_fine;                                    /* the weapon's model is a fine one, whose faces are as they should look */
typedef struct { float proj[4]; uint32_t size[2], on, fine; float radius, mirror, light, dark; } held_constants;       /* struct HA of enhance.metal */
_Static_assert(sizeof(held_constants) == 48, "held_constants differs from the shader's struct");
static void held_effects(void)
{
    static id<MTLTexture> shade;
    static const float mirror[4] = { 0, 0.6f, 0.8f, 1.0f }, light[4] = { 0, 0.5f, 0.75f, 1.0f };
    if (!view.held || !view.material || !view.geometry || !(gp_enh.ao || gp_enh.ssr || gp_enh.gi)) return;
    gp_res *bb = gp_res_at(D.backbuffer);
    const camera c = world.c;
    const NSUInteger w = bb->tex.width, h = bb->tex.height;
    const bool room = scene && scene_frame == frame_number;
    held_constants k = { .proj = { (float)c.px, (float)c.py, (float)c.a, (float)c.b }, .size = { (uint32_t)w, (uint32_t)h },
                         .on = (gp_enh.ao ? ON_AO : 0) | (gp_enh.ssr && room ? ON_SSR : 0) | (gp_enh.gi && room ? ON_GI : 0),
                         .fine = held_fine, .radius = 7.0f, .mirror = mirror[gp_enh.ssr], .light = light[gp_enh.gi], .dark = 2.6f };
    if (shade && (shade.width != w || shade.height != h)) drop(&shade);
    if (!shade) shade = texture(MTLTextureType2D, MTLPixelFormatR8Unorm, w, h, 1, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    if (k.on & ON_AO) {
        gp_d3d9_begin_frame();
        gp_d3d9_end_pass();
        id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
        GP_SYNC_BARRIER(ce);
        [ctable setAddress:gp_transient(&k, sizeof k, 256, NULL) atIndex:0];
        [ctable setTexture:geometry.gpuResourceID atIndex:0]; [ctable setTexture:shade.gpuResourceID atIndex:1]; [ctable setTexture:surface_color.gpuResourceID atIndex:2];
        [ce setArgumentTable:ctable];
        [ce setComputePipelineState:kernel("held_shade", -1)];
        [ce dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce endEncoding];
        gp_gputime_mark("held_shade");
        D.pass_invalid = true;
    }
    id<MTLTexture> const none = geometry_level[3];
    bind_extra(1, geometry); bind_extra(2, room ? scene : none); bind_extra(3, surface_color); bind_extra(4, material); bind_extra(5, relief);
    full_screen(@"held_fs", shade, bb->tex, OVER, &k, sizeof k);
    ran[RAN_HANDS]++;
}

/* The surfaces have their ambient light, and the depth is complete; the lamps come next. */
static void ambient_done(void)
{
    if (view.ambient_done || !(gp_enh.ao || gp_enh.pcss || gp_enh.tonemap || gp_enh.hdr || gp_enh.gi) || !view.ambient || view.index != view.main || !on_backbuffer()) return;
    view.ambient_done = true;
    if (!world_update() || !view.material) return;
    need_geometry(&world.c);
    if (gp_enh.ao) {
        gp_d3d9_begin_frame();
        gp_d3d9_end_pass();
        id<MTL4ComputeCommandEncoder> ce = [D.cmd computeCommandEncoder];
        GP_SYNC_BARRIER(ce);
        ambient_occlusion(ce, &world.c);
        [ce endEncoding];
        D.pass_invalid = true;
        bind_extra(1, geometry); bind_extra(2, surface_color);
        full_screen(@"ao_fs", visibility, gp_res_at(D.backbuffer)->tex, MULTIPLY, NULL, 0);
    }
    gp_res *bb = gp_res_at(D.backbuffer);
    if (scene_base && (scene_base.width != bb->tex.width || scene_base.height != bb->tex.height)) drop(&scene_base);
    if (!scene_base) scene_base = texture(MTLTextureType2D, MTLPixelFormatRG11B10Float, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    full_screen(@"base_fs", bb->tex, scene_base, REPLACE, NULL, 0);
    view.based = true;
    fill_masks();
}

/* the game's flat light, for swap_light(): the ambient light, and the fill lamps, which it draws last */
static id<MTLTexture> picture(id<MTLTexture> __strong *t)
{
    gp_res *bb = gp_res_at(D.backbuffer);
    if (*t && ((*t).width != bb->tex.width || (*t).height != bb->tex.height)) drop(t);
    if (!*t) *t = texture(MTLTextureType2D, MTLPixelFormatRG11B10Float, bb->tex.width, bb->tex.height, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    return *t;
}
static void fill_begins(void)
{
    if (!gp_enh.gi || !swap_on || view.filled || !view.based || !view.material || view.opaque_done || view.index != view.main || !on_backbuffer()) return;
    full_screen(@"base_fs", gp_res_at(D.backbuffer)->tex, picture(&scene_unfilled), REPLACE, NULL, 0);
    view.filled = true;
}
static void soft_light(void)
{
    if (!gp_enh.gi || !swap_on || !view.based || !view.material) return;
    need_geometry(&world.c);
    id<MTLTexture> const now = gp_res_at(D.backbuffer)->tex;
    bind_extra(1, surface_color); bind_extra(2, scene_base); bind_extra(3, view.filled ? scene_unfilled : now);
    full_screen(@"soft_fs", now, picture(&scene_soft), REPLACE, NULL, 0);
    view.soft = true;
}

/* the opaque scene of the world is finished */
static void opaque_done(void)
{
    if (view.opaque_done || !(gp_enh.tonemap || gp_enh.hdr || gp_enh.ao || gp_enh.ssr || gp_enh.gi || gp_enh.soft || gp_enh.flash || gp_enh.temporal || view.glow) || !view.ambient || view.index != view.main || !on_backbuffer()) return;
    ambient_done();
    view.opaque_done = true;
    if (!world_update()) return;
    if (gp_enh.soft) need_geometry(&world.c);
    finish_smoke();
    soft_light();
    light_of_gunfire();
    settle_light();
    surface_effects();
    held_effects();
    apply_volumetric();
    if (gp_enh.temporal) keep_opaque();
}

static bool torch_on(void) { return gp_enh.torch && torch.seen && frame_number - torch.seen <= 1; }
/* The level for the sound and the flashlight: what is drawn with the matrix that most of the "Ambient" block has. Only known after it. */
static struct { int view; uint32_t n; struct { int vote; const void *v; uint32_t stride, nv; const uint16_t *i; uint32_t count; int32_t base; } part[1024]; } heard;
void gp_enh_level(const void *v, uint32_t stride, uint32_t nv, const uint16_t *i, uint32_t count, int32_t base)
{
    if (!(gp_ac_ready() || torch_on()) || view.vote < 0 || view.index != view.main || D.rt[0] != D.backbuffer || !D.rs[14] || strcmp(gp_fx_last_technique, "Ambient")) return;
    if (heard.view != view.index) { heard.view = view.index; heard.n = 0; }
    if (heard.n < 1024) heard.part[heard.n++] = (__typeof__(heard.part[0])){ view.vote, v, stride, nv, i, count, base };
}
static void level_done(void)
{
    /* another level: after a pause, from other vertices */
    static const void *known[16];
    static uint32_t nknown;
    static uint64_t level, last;
    const int best = world_vote();
    camera c;
    if (heard.view == view.index && best >= 0 && camera_of(view.votes[best].m, &c)) {
        double at[3] = { 0 };
        for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) at[i] -= c.r[j][i] * c.t[j];
        /* the way from the eye to the flashlight and a little beyond */
        const float gap = 12;
        float from[3], way[3], room = 1, reach = 0;
        for (int i = 0; i < 3; i++) { from[i] = (float)at[i]; way[i] = i == 1 ? (float)torch_up : 0; for (int j = 0; j < 3; j++) way[i] += (float)(c.r[j][i] * torch_offset[j]); reach += way[i] * way[i]; }
        reach = sqrtf(reach);
        for (int i = 0; i < 3; i++) way[i] *= (reach + gap) / reach;
        reach += gap;
        const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const bool pause = now - last > 500000000ull;
        last = now;
        for (uint32_t k = 0; k < heard.n; k++) {
            if (heard.part[k].vote != best) continue;
            const void *id = (const uint8_t *)heard.part[k].v + heard.part[k].nv;       /* where they are and how many */
            bool old = false;
            for (uint32_t i = 0; i < nknown && !old; i++) old = known[i] == id;
            if (!old) {
                if (pause || !level || nknown == 16) { level++; nknown = 0; }
                known[nknown++] = id;
            }
            if (torch_on()) room = fminf(room, free_way(from, way, heard.part[k].v, heard.part[k].stride, heard.part[k].nv, heard.part[k].i, heard.part[k].count, heard.part[k].base));
            gp_ac_level(level, heard.part[k].v, heard.part[k].stride, heard.part[k].nv, heard.part[k].i, heard.part[k].count, heard.part[k].base);
        }
        gp_ac_camera(at);
        const float free = fmaxf(room * reach - gap, 0) / (reach - gap);
        torch_reach = free < torch_reach ? free : torch_reach + (free - torch_reach) * fminf(6 * (float)frame_time, 1);
    }
    heard.n = 0;
}

int gp_enh_draw_begin(void)
{
    D.gbuffer = nil; D.material_map = D.color_map = 0;
    torch.casts = false; torch.reg = -1; torch.beam = nil;
    fill.reg = -1;
    /* The game softens a light's shadow by drawing the stencil into the alpha channel of another target, blurring it and copying it
       into the scene's alpha. Where PCSS makes the shadow, or nothing went into the stencil, these three passes have no use. */
    if (gp_enh.pcss && light.open && !light.volumes && !D.rs[7] && (D.rs[168] & 15) == 8 && (D.rs[52] || (light.blurless && D.rt[0] == D.backbuffer))) {
        light.blurless = true;
        return GP_ENH_SKIP;
    }
    if (D.rt[0] != D.backbuffer) return GP_ENH_PLAIN;
    if (!on_backbuffer()) {
        /* the HUD may be drawn without a depth buffer */
        if (!D.rs[7] && view.scene && !view.mapped && (D.rs[168] & 7) && full_viewport(gp_res_at(D.backbuffer))) map_scene();
        last_copy = 0;
        return GP_ENH_PLAIN;
    }
    if (heard.n && strcmp(gp_fx_last_technique, "Ambient")) level_done();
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
        view.geometry = false;
        if (gp_enh.tonemap || gp_enh.hdr || gp_enh.ao || gp_enh.pcss || gp_enh.ssr || gp_enh.gi || gp_enh.smaa || gp_enh.soft || gp_enh.torch || gp_enh.flash || gp_enh.blur || gp_enh.temporal || gp_ac_ready()) vote_for();
        if ((gp_enh.tonemap || gp_enh.hdr || gp_enh.ao || gp_enh.pcss || gp_enh.ssr || gp_enh.gi || gp_enh.flash) && view.index == view.main) take_material();
        /* gunfire comes without a warning */
        torch.casts = (gp_enh.pcss || gp_enh.flash || torch_on()) && view.index == view.main;
        return GP_ENH_PLAIN;
    }
    const bool filling = color && !strcmp(gp_fx_last_technique, "PointFill");
    if (filling || light_technique() || shadow_technique()) ambient_done();
    if (filling) { fill_begins(); fill_draw(); }
    else if (view.filled && color && light_technique()) view.filled = false;       /* a lamp after them: what they gave cannot be told any more */
    if (gp_enh.pcss && D.rs[52] && !color && shadow_technique()) {
        if (light.ready) light_reset();
        if (!light.n) light_begin();
        if (!light.usable) light.volumes = true;
        return light.usable ? GP_ENH_CASTER : GP_ENH_PLAIN;
    }
    if (color && light_technique()) see_light();
    if (!strcmp(gp_fx_last_technique, "Translucent") && color) opaque_done();
    else if (light_technique() && ((D.rs[52] && D.rs[56] == 3) || (D.rs[27] && D.rs[19] == 7))) {
        /* a light with shadows: the stencil test, or the blurred stencil in the destination alpha */
        if (light.usable && light.n && gp_res_at(D.ps)) {
            if (!light.ready) { torch.ready = false; if ((light.ready = light_resolve())) ran[RAN_SHADOWS]++; }
            if (light.ready) { light.open = false; return GP_ENH_MASKED; }
        }
        if (light.blurless) { light.open = false; smoke_plain_light(); if (gp_enh.volumetric) plain_light(); return GP_ENH_LIT; }
    } else if (light_technique() && color) {
        if (torch_light()) return GP_ENH_MASKED;
        smoke_plain_light();
        if (gp_enh.volumetric) plain_light();
    }
    return GP_ENH_PLAIN;
}

/* ---------------------------------------------------------------- physically based light (sm_pbr of gp_sm.c, gp_surface.m) */
static uint32_t applied_map(const char *name)
{
    const gaddr map = gp_fx_applied_texture(name);
    gp_res *r = map ? gp_res_at(rd32(map + 8)) : NULL;
    return r && r->kind == R_TEXTURE && r->tex ? rd32(map + 8) : 0;
}
uint32_t gp_enh_opaque_texture(void)
{
    return D.rt[0] == D.backbuffer && D.rs[14] && view.index == view.main && !strcmp(gp_fx_last_technique, "Ambient") ? applied_map("tDiffuseMap") : 0;
}
static bool surface_held;
bool gp_enh_held(void) { return surface_held; }
int gp_enh_surface(bool model, uint32_t *specular, uint32_t *color, uint32_t *bumps, id<MTLTexture> *normal)
{
    *normal = nil;
    surface_held = false;
    if (!gp_enh.pbr || D.rt[0] != D.backbuffer) return 0;
    const bool lit = D.rs[27] && light_technique();
    if (!(lit || D.material_map) || !(*specular = applied_map("tSpecularMap"))) return 0;
    /* The game draws the weapon and the arms before the camera with a depth bias of -0.5, so that they do not sink into walls. Soldiers
       hold guns of the same materials, but without it. */
    float bias;
    memcpy(&bias, &D.rs[195], 4);
    const bool mine = hands && bias < -0.1f;
    int type = 0;
    if ((*color = applied_map("tDiffuseMap"))) {
        /* the game sets only the maps a pass reads: outside the light passes the normal map is still that of another material */
        *bumps = lit ? applied_map("tNormalMap") : 0;
        id<MTLTexture> b = *bumps ? gp_res_at(*bumps)->tex : nil;
        if (b.width <= 16 && b.height <= 16) b = nil;      /* the engine's blank one */
        gp_surface_of(gp_res_at(*color)->tex, b, !*bumps ? RELIEF_NONE : mine ? RELIEF_HELD : !model ? RELIEF : RELIEF_SKIN, &type, normal);
        surface_held = mine && type & SURFACE_HELD;
        if (type == (SURFACE_HELD | 20) && !surface_held) type = 0;       /* the gun of a soldier, or one that lies about */
        if (lit && type & SURFACE_SKIN) { ran[RAN_PBR]++; return 3; }
        type &= SURFACE_HELD - 1;
        if (surface_held && D.material_map) {
            view.held = true;
            if (type >= 20) held_fine = gp_res_at(*color)->tex.width > 1024;          /* as gp_surface.m: a weapon of port/blender */
        }
    }
    /* 20 to 29 and 77 are kinds of metal, 9 is a wire fence */
    const bool metal = (type >= 20 && type <= 29) || type == 77 || type == 9;
    if (!lit) return metal ? 2 : 0;
    ran[metal ? RAN_METAL : RAN_PBR]++;
    return metal ? 2 : 1;
}

/* the normal map of the opaque surface about to be drawn, with the detail that physically based light adds; nil: none */
id<MTLTexture> gp_enh_bumps(bool model, float view_[4])
{
    float m[16];
    camera c;
    const uint32_t map = applied_map("tNormalMap"), color = applied_map("tDiffuseMap");
    if (!gp_fx_applied_param("mObjectToClip", 4, 4, m) || !camera_of(m, &c)) return nil;
    const gp_res *bb = gp_res_at(D.backbuffer);
    const float w = (float)bb->tex.width, h = (float)bb->tex.height;
    view_[0] = (float)(2 / c.px) / w; view_[1] = (float)((1 + 1 / w) / c.px); view_[2] = (float)((1 + 1 / h) / c.py); view_[3] = (float)(2 / c.py) / h;
    id<MTLTexture> b = map ? gp_res_at(map)->tex : nil, finer = nil;
    if (b.width <= 16 && b.height <= 16) b = nil;          /* the engine's blank one */
    float bias;
    memcpy(&bias, &D.rs[195], 4);
    int type;
    if (gp_enh.pbr && map && color) gp_surface_of(gp_res_at(color)->tex, b, hands && bias < -0.1f ? RELIEF_HELD : !model ? RELIEF : RELIEF_SKIN, &type, &finer);
    return finer ? finer : b;
}

id<MTLTexture> gp_enh_geometry(void) { return geometry; }
float gp_enh_stand_in(bool lamp)
{
    static const float part[4] = { 0, 0.6f, 0.85f, 1.0f };
    if (!gp_enh.gi || D.rt[0] != D.backbuffer || view.index != view.main) return 1.0f;
    float bias;
    memcpy(&bias, &D.rs[195], 4);
    if (bias < -0.1f) return 1.0f;                         /* the weapon: no light of the room reaches it but this */
    return 1.0f - part[gp_enh.gi] * (1.0f - (lamp ? fill_left : flat_left));
}
float gp_enh_soft(void)
{
    if (!gp_enh.soft || !view.opaque_done || !view.geometry || view.index != view.main || strcmp(gp_fx_last_technique, "Translucent") || D.rt[0] != D.backbuffer) return 0;
    if (!D.rs[27] || D.rs[14] || !D.rs[7] || !(D.rs[168] & 7) || D.rs[171] != 1 || !D.vs) return 0;
    /* the game writes sprites into a dynamic vertex buffer in every frame; panes and stains that belong to the level lie in a static
       one, close to the wall, and would vanish */
    const gp_res *vb = gp_res_at(D.streams[0].vb);
    if (!vb || !(vb->usage & 0x200)) return 0;             /* D3DUSAGE_DYNAMIC */
    /* sprites and beams lie on top of the scene with their alpha or add to it; glass and stains multiply */
    if (!(D.rs[19] == 5 && (D.rs[20] == 6 || D.rs[20] == 2)) && !(D.rs[19] == 2 && D.rs[20] == 2)) return 0;
    return D.rs[20] == 2 ? 6.0f : 12.0f;
}

void gp_enh_clear(uint32_t flags)
{
    if (D.rt[0] != D.backbuffer) return;
    if (flags & 4) { light_reset(); light.open = true; }
    if (!(flags & 2)) return;
    opaque_done();                                         /* a view without translucent parts ends here */
    if (!view.mapped) world_done();
    if (view.ambient > view.best_ambient) { view.best = view.index; view.best_ambient = view.ambient; }
    view.index++;
    view.ambient = view.nvotes = 0;
    view.held = view.ambient_done = view.opaque_done = view.material = view.geometry = view.glow = view.glow_clear = view.filled = view.soft = false;
}

void gp_enh_stretch(uint32_t src, uint32_t dst)
{
    if (src != D.backbuffer) return;
    opaque_done();                                         /* refracting surfaces take a copy of the scene before they draw */
    gp_res *s = gp_res_at(src), *d = gp_res_at(dst), *owner = gp_res_at(d->owner);
    if (s->tex.pixelFormat == MTLPixelFormatBGRA8Unorm) return;
    if (d->width == s->width && d->height == s->height) {
        /* the copy gets the range and precision of the scene */
        if (d->tex.pixelFormat != s->tex.pixelFormat && !d->sysmem && owner && owner->kind == R_TEXTURE && owner->levels == 1 && owner->tex == d->tex && !owner->sysmem) {
            id<MTLTexture> old = d->tex;
            d->tex = owner->tex = texture(MTLTextureType2D, s->tex.pixelFormat, d->width, d->height, 1, old.usage);
            gp_d3d9_release_texture_later(old);
        }
        last_copy = view.mapped ? 0 : dst;
    }
}

void gp_enh_frame_done(void)
{
    if ((view.scene || D.scale_x != 1.0f) && !view.mapped) { if (view.scene && D.rt[0] == D.backbuffer) opaque_done(); map_scene(); }
    if (gp_enh.calibration && gp_enh.hdr) calibration_image();
}

void gp_enh_frame_start(void)
{
    if (view.ambient > view.best_ambient) { view.best = view.index; view.best_ambient = view.ambient; }
    int world = view.best;
    const bool scene = view.scene;
    static double shown;
    const double time = CACurrentMediaTime();
    if (shown > 0 && time - shown < 0.25) frame_time += (time - shown - frame_time) * 0.15;
    shown = time;
    frame_number++;
    movers[frame_number & 1].n = 0;
    memset(&view, 0, sizeof view);
    view.main = world;
    light_reset();
    nglowing = 0;
    torch.n = 0; torch.ready = false;
    smoke_frame_start();
    last_copy = 0;
    const gp_enh_options old = gp_enh;
    read_variables();
    take_options();
    ran_report(scene, memcmp(&old, &gp_enh, sizeof old) != 0);
    /* menus are drawn at the full resolution: only a frame after one with a 3D scene starts smaller */
    set_targets(scene && gp_enh.metalfx && gp_enh.metalfx < 100, scene);
    D.jitter[0] = D.jitter[1] = scene && gp_enh.smaa == 2 ? (frame_number & 1 ? 0.25f : -0.25f) : 0.0f;
    if (gp_enh.temporal && scene) aside(frame_number, D.scale_x, D.jitter);
    gp_upscale_frame();
    if ((old.hdr != gp_enh.hdr || !old.metalfx != !gp_enh.metalfx) && D.layer) gp_present_setup(D.layer, D.width, D.height);
}
