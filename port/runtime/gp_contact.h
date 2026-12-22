/* The dispatch list of the contact shadows (gp_contact.c, shaders/contact.metal). */
#ifndef GP_CONTACT_H
#define GP_CONTACT_H
#include <stdint.h>
#define GP_CONTACT_WAVE 64
#define GP_CONTACT_MOST 8
typedef struct { int32_t groups[3], offset[2]; } gp_contact_dispatch;
/* clip: the light in clip space (w 0: a direction); rect: left, top, right, bottom of the pixels that need the shadow.
   light: on the screen, for the shader. Returns the number of dispatches (at most GP_CONTACT_MOST). */
int gp_contact_dispatches(const float clip[4], int width, int height, const int32_t rect[4], float light[4], gp_contact_dispatch *list);
#endif
