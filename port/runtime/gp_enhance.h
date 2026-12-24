/* Mac graphics enhancements: GT7 tone mapping, HDR (EDR) output and its calibration, PCSS soft shadows, CORTAO ambient
   occlusion, screen-space reflections, indirect light, volumetric light, soft smoke, motion blur, SMAA, bloom, less color banding, MetalFX
   upscaling, light of gunfire. Chosen in the game's own options menu (tools/options.py), which sets them as console variables that the player's
   profile keeps; the launcher has the switches for contact shadows, volumetric light, flashlight shadows, the light
   of gunfire, temporal MetalFX, physically based light ("Realistic Materials"), sharper textures and motion blur. */
#ifndef GP_ENHANCE_H
#define GP_ENHANCE_H
#include "gp.h"
#ifdef __OBJC__
#import <Metal/Metal.h>
#endif

typedef struct {
    int tonemap;                      /* 1: GT7, 0: the game's own clipping */
    int hdr;                          /* 1: EDR output */
    int pcss;                         /* 0 off (the game's stencil shadows), 1 low, 2 medium, 3 high */
    int ao;                           /* 0 off, 1 low, 2 medium, 3 high */
    int ssr;                          /* screen-space reflections: 0 off, 1 low, 2 medium, 3 high */
    int gi;                           /* indirect light: 0 off, 1 low, 2 medium, 3 high */
    int smaa;                         /* anti-aliasing: 0 off, 1 SMAA 1x, 2 SMAA 2x (T2x, two frames) */
    int bloom;                        /* dual Kawase bloom: 0 off, 1 low, 2 medium, 3 high */
    int banding;                      /* 1: 16 bits per color channel, dithered on the way to the display */
    int metalfx;                      /* percent of the game's resolution the scene is drawn at; 100: only the finished image is
                                         scaled to the window; 0 off */
    int peak, paper;                  /* HDR: peak brightness and paper white in cd/m2; 0: what the display reports */
    int calibration;                  /* 1: shows the HDR calibration image */
    int contact;                      /* 1: contact shadows, together with PCSS (launcher) */
    int volumetric;                   /* 1: volumetric light, with the shadow maps of PCSS (launcher) */
    int soft;                         /* 1: soft smoke; always on, developers can switch it off */
    int smoke;                        /* 1: smoke is lit by the lamps around it, together with volumetric light */
    int blur;                         /* motion blur: 0 off, 1 what moves by itself (always), 2 also what the camera moves (developers) */
    int calm;                         /* 1: highlights narrower than a pixel do not sparkle; always on, developers can switch it off */
    int pbr;                          /* 1: physically based light on surfaces, normal maps for those without one (launcher) */
    int textures;                     /* 1: sharper color textures (always, gp_upscale.m) */
    int torch;                        /* 1: the flashlight throws shadows, with the shadow maps of PCSS but also when that is off */
    int flash;                        /* 1: gunfire and explosions light the room, with shadows, with the shadow maps of PCSS (launcher) */
    int temporal;                     /* 1: MetalFX combines several frames, in place of its spatial scaler and of SMAA (the menu's third anti-aliasing) */
} gp_enh_options;
#define GP_CONTACT_KEY "NoContactShadows"   /* user defaults of the launcher */
#define GP_VOLUMETRIC_KEY "NoVolumetricLight"
#define GP_FLASH_KEY "GunfireLight"
#define GP_PBR_KEY "PhysicallyBasedLight"
#define GP_SOUND_KEY "Sound3D"               /* gp_dsound.m: 0 automatic, 1 headphones, 2 loudspeakers, 3 off */
extern gp_enh_options gp_enh;         /* the options of the current frame */

/* settings */
const char *gp_enh_default(int index, int *value);    /* console variable and starting value of an option; NULL after the last */
void gp_enh_setup(void);                              /* reads the options of the last session */
/* where the game keeps its pointer to the engine's client interface, and the offset of GetConsoleVariable in it */
void gp_enh_set_client(uint32_t address, uint32_t find);
void gp_enh_reload(void);                             /* developer: shaders from the folder GP_SHADERS */
void gp_enh_override(const char *name, int value);    /* developer override (headless input script); names: gp_enhance.m */

#ifdef __OBJC__
/* renderer hooks */
/* part of a level or an object is drawn from these triangles; the sound has its echo from the level's (gp_acoustics.h) */
void gp_enh_level(const void *vertices, uint32_t stride, uint32_t nvertices, const uint16_t *indices, uint32_t count, int32_t base);
enum { GP_ENH_PLAIN, GP_ENH_CASTER, GP_ENH_MASKED, GP_ENH_LIT, GP_ENH_SKIP };
/* before a draw. PLAIN: draw as usual. CASTER: a shadow volume that becomes a shadow map caster: hand the draw to
   gp_enh_caster instead of encoding it. MASKED: a shadowed light: multiply by gp_enh_mask() instead of the stencil test.
   LIT: a light without shadows, whose stencil test and destination alpha say nothing. SKIP: nothing to draw. */
int gp_enh_draw_begin(void);
/* skin under that mask: the pixels that it is made for, and how many of them a unit covers at view depth 1; 0: not known */
float gp_enh_skin_shadow(float rect[4]);
/* and the light that shines through it from behind: the shadow map, nil: none; from the pixel to its place there (sm_ps_misc.through) */
bool gp_enh_clothed(void);           /* after gp_enh_surface(): the skin is part of a texture of clothes */
id<MTLTexture> gp_enh_skin_through(float v[4][4]);
id<MTLTexture> gp_enh_mask(void);
/* The surface about to be drawn gets light from the game's fill lamps, and these have shadows: the first pixel shader constant with their
   colors, and the mask of each in gp_enh_lamp_masks(); more than 7: none. Negative: draw it as it is. */
int gp_enh_fill_lamps(uint32_t channel[4]);
/* The surface about to be drawn is lit by the flashlight: the vertex shader constant with the light's place, and that place in the hand
   (object space). Negative: draw it as it is. */
int gp_enh_torch_place(float place[4]);
/* the beam that takes the place of the flashlight's picture, or nil; index: the game's texture */
id<MTLTexture> gp_enh_torch_beam(uint32_t *index);
id<MTLTexture> gp_enh_lamp_masks(void);
/* the normal map of the opaque surface about to be drawn, or nil; view: sm_ps_misc.view */
id<MTLTexture> gp_enh_bumps(bool model, float view[4]);
/* the distance in front of the scene over which the translucent surface about to be drawn fades out; 0: it does not. The scene's
   depth is then in gp_enh_geometry(). */
float gp_enh_soft(void);
float gp_enh_stand_in(bool lamp);                    /* how much is left of the game's light without shadows: its fill lamps, or its ambient light */
/* The light that is about to fall on a surface is physically based (sm_key.pbr): 0 no, 1 yes, 2 on metal. model: its vertices follow
   bones. *specular, *color: its specular and diffuse map (resource index); *normal: a normal map to use instead of the texture *bumps (resource index),
   nil: none. */
int gp_enh_surface(bool model, uint32_t *specular, uint32_t *color, uint32_t *bumps, id<MTLTexture> *normal);
id<MTLTexture> gp_enh_geometry(void);
bool gp_enh_held(void);                               /* the player holds the surface that gp_enh_surface() was asked about last */
uint32_t gp_enh_opaque_texture(void);                 /* the color texture (resource index) of the opaque surface about to be drawn; 0: it is none */
typedef struct {
    id<MTLRenderPipelineState> pso;   /* layered, depth only, instance = layer (shader key "shadow") */
    uint32_t streams; uint64_t addr[16]; uint32_t stride[16];
    uint64_t constants, misc, ints;   /* vertex buffers 16, 17, 18; 19 is the light (sm_shadow) */
    MTLPrimitiveType prim; bool indexed;
    uint32_t count, first; int32_t base;
    MTLIndexType index_type; uint64_t indices; uint64_t index_bytes;
    float bias, slope;                /* depth bias; only for gp_enh_mover() */
    /* only for surfaces with holes (alpha test): what their pixel shader reads */
    uint16_t samplers; uint64_t ps_constants, ps_misc, ps_ints; MTLResourceID texture[16], sampler[16];
    /* set by gp_enh_torch_caster(): which object-to-clip matrix it has; the player holds it */
    int vote; bool held;
} gp_enh_draw;
void gp_enh_caster(const gp_enh_draw *d);
/* true when the surface about to be drawn also throws a shadow in the light of the flashlight: hand it to gp_enh_torch_caster() */
bool gp_enh_torch_casts(void);
void gp_enh_torch_caster(const gp_enh_draw *d);
/* The motion blur has to know how the surface about to be drawn moves: hand it to gp_enh_mover() with the returned slot. -1: not. */
int gp_enh_moves(void);
/* slot: of gp_d3d9_mover_pipeline(); model: its vertices follow bones; constants: 256 float4 of the vertex shader */
void gp_enh_mover(const gp_enh_draw *d, uint32_t slot, bool model, const void *constants);
#define GP_ENH_MOVERS 2048                            /* most of them in one frame */
#define GP_ENH_MOTION_FORMAT MTLPixelFormatRGBA16Float
id<MTLRenderPipelineState> gp_d3d9_mover_pipeline(uint32_t slot, MTLPixelFormat depth);   /* gp_d3d9_draw.m; nil: its shader is gone */
id<MTLTexture> gp_enh_smoke_light(void);              /* the light that the smoke about to be drawn is in; nil: draw it as it is */
#define GP_ENH_MAP_FORMAT MTLPixelFormatDepth32Float
void gp_enh_clear(uint32_t flags);                    /* IDirect3DDevice9::Clear, before it is encoded */
void gp_enh_stretch(uint32_t src, uint32_t dst);      /* StretchRect between two whole surfaces, before it is encoded */
void gp_enh_frame_done(void);                         /* in Present, before the back buffer is shown */
void gp_enh_frame_start(void);                        /* in Present, after the frame was submitted */
MTLPixelFormat gp_enh_backbuffer_format(void);
void gp_enh_copy(id<MTLTexture> from, id<MTLTexture> to);   /* same size; converts the format */
float gp_enh_headroom(void);                          /* the display's peak in units of SDR white, 1 or more */
float gp_enh_paper_white(void);                       /* HDR: the white of the game's image in the same units */
void gp_enh_new_targets(void);
void gp_enh_reset(void);                              /* the back buffers are new: forget the old ones */
#endif
#endif
