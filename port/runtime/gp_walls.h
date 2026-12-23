/* The walls of the level that is played, for the light probes (gp_enhance.m, probes()). They come from the level's own file, so they are
   known before the player has seen them. */
#ifndef GP_WALLS_H
#define GP_WALLS_H
#include <stdint.h>

enum { WALL_SIDE = 4, WALL_CELLS = WALL_SIDE * WALL_SIDE * WALL_SIDE };       /* a block of cells: as large as the distance of two probes */
/* a block for the shader's grid. cell: which way the walls in it face: bits +x -x +y -y +z -z; 0: none */
typedef struct { uint32_t slot, stamp; uint8_t cell[WALL_CELLS]; } gp_wall_block;       /* struct WallNew of probes.metal */

/* Renderer: the level is drawn from these buffers. Finds its file and reads it in a thread of its own. */
void gp_walls_level(const uint8_t *vertices, uint32_t vertex_bytes, uint32_t index_bytes);
/* Renderer, once in a frame. The walls in the grid of 32 x 16 x 32 blocks from `first` on that the shader does not have yet, the nearest
   to the middle before the others; at most `most` of them. *level: the number that their stamps have, 0: no walls are known. */
uint32_t gp_walls_new(const int32_t first[3], gp_wall_block *out, uint32_t most, uint32_t *level);
#endif
