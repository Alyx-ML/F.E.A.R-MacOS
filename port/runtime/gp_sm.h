/* Direct3D 9 shader bytecode (vs_1_1..vs_2_x, ps_1_1..ps_2_x) to Metal Shading Language. */
#ifndef GP_SM_H
#define GP_SM_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Binding layout shared with the draw code:
 *   vertex:   buffer(0..7) streams (stage_in), buffer(16) float4 c[256], buffer(17) sm_vs_misc,
 *             buffer(18) int4 i[16] + uint b[16]; texture/sampler(0..3) vertex textures
 *   fragment: buffer(0) float4 c[224], buffer(1) sm_ps_misc, buffer(2) int4 i[16] + uint b[16];
 *             texture/sampler(0..15)
 * Stage interface: [[position]], user(d0), user(d1), user(t0..t7), user(fog), [[point_size]] */

enum { SM_TEX_2D, SM_TEX_CUBE, SM_TEX_3D, SM_TEX_SHADOW2D };   /* per sampler, 2 bits in the key */

typedef struct {
    /* vertex shaders: per input register, which vertex format class feeds it:
       0 absent (reads 0,0,0,1), 1 float, 2 unsigned integer, 3 signed integer */
    uint8_t input_class[16];
    /* pixel shaders: sampler types (ps_1_x has no dcl; ps_2_x overrides from dcl) */
    uint8_t sampler_type[16];
    bool point_size;                  /* the vertex shader writes oPts / point sprites are drawn */
    uint8_t clip_planes;              /* D3DRS_CLIPPLANEENABLE bits for vertex shaders */
    bool ps_texcoord_projected[8];    /* ps_1_x "tex" honours D3DTTFF_PROJECTED */
    /* graphics enhancements (gp_enhance.m) */
    uint8_t shadow;                   /* vertex: render into a shadow map; 1 = cube faces by instance, 2 = directional, 3 = as 1, but without what is
                                         within arm's reach of the light. buffer(19) = sm_shadow */
    bool shadow_mask;                 /* pixel: colour times the shadow mask, texture(16) */
    uint8_t material;                 /* pixel: also writes the material to color 1; 1: none (zero), 2: the specular map (texture(17)) and its gloss */
    bool held;                        /* pixel: the player holds it: with material alpha 1 in color 2, else 0; with pbr 2 more of it is bare metal */
    bool material_color;              /* pixel, with material: the diffuse map (texture(18)) to color 2, else zero */
    uint8_t bump;                     /* pixel, with material: the normal of the normal map (texture(21)) in view space, octahedral, to color 3, else zero;
                                         2: a model, whose normal maps have the other axis upside down */
    uint8_t lamps;                    /* pixel: the constants of the game's three fill lamps from register lamps - 1 on are multiplied by the lamps' masks
                                         in texture(22); which mask is whose is in sm_ps_misc.lamp */
    uint8_t soft;                     /* pixel: fades out in front of the scene behind it, whose depth is in texture(19) (gp_enhance.m, geometry);
                                         1: the alpha, 2: the color */
    bool lit;                         /* pixel, with soft: smoke takes the light of the place it is in from texture(20) (gp_enhance.m, smoke) */
    bool calm;                        /* pixel: highlights narrower than a pixel become wider and darker instead of sparkling */
    uint8_t pbr;                      /* pixel: physically based light on surfaces with a normal and a specular map (texture(17)); 2: of metal,
                                         3: faces and hands, both with the diffuse map in texture(18); with shadow_mask
                                         3 also reads the depth in texture(19), as soft does */
    bool clothed;                     /* pixel, pbr 3: clothes with some skin */
    uint8_t through;                  /* pixel, pbr 3 with shadow_mask: light also shines through skin. The shadow map is in texture(23), 1: a cube, 2: flat */
    bool motion;                      /* vertex: where the vertex is and where it was in the last frame, whose constants are in buffer(19) */
    bool float_target;                /* pixel: the render target is floating point: keep alpha in 0..1 as an 8-bit target does */
} sm_key;

typedef struct {
    float pos_fixup[4];               /* xy: added * w to the clip position (half-pixel), zw unused */
    float clip_planes[6][4];
} sm_vs_misc;

/* the layout of struct sm_ps_misc in the Metal source (gp_sm.c), where a float4 starts on 16 bytes */
typedef struct {
    float alpha_ref;                  /* 0..1 */
    uint32_t alpha_func;              /* D3DCMPFUNC; 8 = always (no test) */
    uint32_t fog_mode;                /* 0 off, 1 exp, 2 exp2, 3 linear (table fog), 4 vertex fog factor */
    float fog_start, fog_end, fog_density;
    float spec_power, soft;           /* spec_power: the material's fMaxSpecularPower (sm_key.material); soft: distance of sm_key.soft */
    float fog_color[4];
    float lod_bias[16];
    float bumpenv[8][4];              /* ps_1_x texbem matrices (00 01 10 11) */
    float view[4];                    /* sm_key.bump: pixel -> view space at depth 1: x * [0] - [1], [2] - y * [3] */
    uint32_t lamp[4];                 /* sm_key.lamps: the mask of each fill lamp, 0 to 7; more: it has none */
    float rect[4];                    /* sm_key.pbr 3 with shadow_mask: the pixels that the mask is made for: left, top, right, bottom */
    float per_unit, pad[3];           /* and how many pixels a unit covers at view depth 1 */
    float through[4][4];              /* sm_key.through: pixel x, y, 1 (times the view depth) and 1 -> the light's space; .w: near and far plane, how much larger
                                         the map shows what is along its axis, size of a texel. Flat: .w of the first is the length of the map's depth, of the second 1 / its width */
} sm_ps_misc;
_Static_assert(offsetof(sm_ps_misc, fog_color) == 32 && offsetof(sm_ps_misc, lod_bias) == 48 && offsetof(sm_ps_misc, bumpenv) == 112 && offsetof(sm_ps_misc, rect) == 272 && offsetof(sm_ps_misc, through) == 304 && sizeof(sm_ps_misc) == 368,
               "sm_ps_misc differs from the shader's struct");

/* usage/index of each vertex shader input register (from dcl), filled by sm_translate */
typedef struct {
    uint16_t input_mask;
    uint8_t usage[16], usage_index[16];
    uint16_t sampler_mask;            /* samplers the shader samples */
    uint8_t sampler_dcl[16];          /* ps_2 dcl texture types (SM_TEX_*), 255 = not declared */
    uint8_t outputs;                  /* bit0 oD0 bit1 oD1 bit2 fog bit3 point size; texcoords in out_tex */
    uint8_t out_tex;
    uint8_t ps_inputs_tex, ps_inputs_color;
    uint8_t color_outputs;            /* pixel shader render target outputs */
    bool writes_depth;
} sm_info;

/* returns malloc'd MSL source (entry point "gp_main"), NULL with err on failure */
char *sm_translate(const uint32_t *code, uint32_t words, const sm_key *key, sm_info *info, char *err, uint32_t errlen);
/* inspect without generating code (inputs, samplers) */
bool sm_scan(const uint32_t *code, uint32_t words, sm_info *info, char *err, uint32_t errlen);

#endif
