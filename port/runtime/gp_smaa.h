/* Area textures of SMAA (gp_smaa.c), two bytes per texel. Subsample set 0: SMAA 1x; 1 and 2: the two frames of SMAA T2x. */
#ifndef GP_SMAA_H
#define GP_SMAA_H
#include <stdint.h>
#define GP_SMAA_SETS 3
#define GP_SMAA_ORTHO 33                                  /* distances 0..32 */
#define GP_SMAA_DIAG 20
void gp_smaa_ortho(uint8_t *out);                         /* 16 * 33 by 3 * 33 */
void gp_smaa_diag(uint8_t *out);                          /* 4 * 20 by 3 * 80 */
#endif
