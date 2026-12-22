/* The game's own aim assist, switched on while a controller is used (gp_aimassist.c). */
#ifndef GP_AIMASSIST_H
#define GP_AIMASSIST_H
#include "gp.h"

void gp_aim_assist(bool on);        /* on the game's main thread, as often as wanted */
/* changes the loaded database; interface: the game's IDatabaseMgr. False: not the expected data */
bool gp_aim_assist_set(gaddr interface, bool on, int *parts, int *weapons);

#endif
