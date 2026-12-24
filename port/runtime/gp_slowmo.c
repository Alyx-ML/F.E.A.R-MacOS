/* Whether the game is in slow motion: the time scale of the engine's simulation timer.

   FEAR.exe offers its timers to the game as "ILTTimer.Client" and "ILTTimer.Server". Two of the functions show where things are:
       GetSimulationTimer:  mov eax,[manager]; mov ecx,[eax+timer]; call AddRef; mov ecx,[manager]; mov eax,[ecx+timer]; ret
       GetTimerTimeScale:   mov edx,[eax+48]; mov ecx,[esp+8]; mov [ecx],edx; mov edx,[eax+4C]; mov eax,[esp+C]; mov [eax],edx; xor eax,eax; ret 0C
   Nothing is called or changed, only read. If a version of the game looks different, it never is in slow motion. */
#include "gp.h"
#include "gp_slowmo.h"
#include <string.h>

static struct { gaddr manager; uint32_t timer; } place[2];
static int nplaces;
static uint32_t scale_at;
static void search(gp_module *m)
{
    static const char scale[] = "\x8b\x4c\x24\x08\x89\x11\x8b\x50\x4c\x8b\x44\x24\x0c\x89\x10\x33\xc0\xc2\x0c";
    const uint8_t *p = G(m->base);
    for (uint32_t i = 0; i + 40 < m->size; i++) {
        if (p[i] == 0x8b && p[i + 1] == 0x50 && p[i + 2] == 0x48 && !memcmp(p + i + 3, scale, sizeof scale - 1)) scale_at = 0x48;
        if (nplaces < 2 && p[i] == 0xa1 && p[i + 5] == 0x8b && p[i + 6] == 0x88 && p[i + 11] == 0xe8 && p[i + 16] == 0x8b && p[i + 17] == 0x0d &&
            !memcmp(p + i + 1, p + i + 18, 4) && p[i + 22] == 0x8b && p[i + 23] == 0x81 && !memcmp(p + i + 7, p + i + 24, 4) && p[i + 28] == 0xc3) {
            memcpy(&place[nplaces].manager, p + i + 1, 4);
            memcpy(&place[nplaces].timer, p + i + 7, 4);
            if (place[nplaces].manager - m->base < m->size - 4 && place[nplaces].timer < 0x4000) nplaces++;
        }
    }
    gp_log("slow motion: %s", nplaces && scale_at ? "the engine's timer is known" : "not found in this version of the game");
}
float gp_game_speed(void)
{
    static bool searched;
    if (!searched) {
        gp_module *m = gp_module_by_name("FEAR.exe");
        if (!m) return 1;
        searched = true;
        search(m);
    }
    float speed = 1;
    for (int i = 0; scale_at && i < nplaces; i++) {
        const gaddr manager = rd32(place[i].manager), timer = manager >= 0x10000 ? rd32(manager + place[i].timer) : 0;
        if (timer < 0x10000) continue;
        const uint32_t n = rd32(timer + scale_at), d = rd32(timer + scale_at + 4);
        if (n && d && n < d && d <= 0xffff && (float)n / (float)d < speed) speed = (float)n / (float)d;
    }
    return speed;
}
