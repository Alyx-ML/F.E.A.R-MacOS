/* An archive that has only what is new in it, and takes the rest from the game's own archives. port/blender/archive.py writes it. */
#ifndef GP_JOINED_H
#define GP_JOINED_H
#include <stdbool.h>
#include <sys/types.h>

bool gp_joined_open(const char *path);                       /* once, before the game starts; false: it does not fit the game's archives */
off_t gp_joined_size(void);                                  /* as the game sees it */
ssize_t gp_joined_read(int fd, void *to, size_t n);          /* as read(); fd is open on the archive and has the position in what the game sees */

#endif
