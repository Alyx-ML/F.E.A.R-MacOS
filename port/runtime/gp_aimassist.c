/* Aim assist for game controllers: the game's own, which the PC version ships switched off.

   GameClient.dll updates its "AutoTarget" every frame. Among the enemies in front of the player it takes the visible body
   part nearest to the crosshair, within the weapon's AutoTargetAngle (a 10 degree cone) and AutoTargetRange, and turns the
   shots towards it at AutoTargetSpeed. The camera is not moved. Two values in the game database keep it from working:
   - AutoTarget of Character/Models/Skeletons/Nodes, the body parts it may choose: 0 for every one of them;
   - UseAutoTarget of Arsenal/Weapons/Default: 1, "on the lowest difficulty only". 2 is every difficulty.
   Both are changed here in the loaded database, and only while a controller is used, so mouse players keep the original
   game. The files stay as they are, and the converted code needs no change: the addresses are found in the loaded DLLs. */
#include "gp_aimassist.h"
#include <string.h>
#include <strings.h>
#include <time.h>

/* The game's database (GameDatabase.dll, IDatabaseMgr) keeps categories, records and attributes in 16-byte entries:
   name, parent, count, array. The count of an attribute has 16 bits and the type of its values follows it. */
#define ENTRY 16u
#define NAME(e) rd32(e)
#define COUNT(e) rd32((e) + 8)
#define ARRAY(e) rd32((e) + 12)
enum { TYPE_BOOL = 1, TYPE_INT = 3 };

static bool same_code(gp_module *m, gaddr fn, const char *code, uint32_t n)
{
    return fn >= m->base && fn - m->base < m->size - n && !memcmp(G(fn), code, n);
}
/* The three functions that show the layout above: FindDatabase, GetInt32 and GetBool */
static bool known_layout(gp_module *m, gaddr table)
{
    static const char find[] = "\x55\x57\x8b\x7c\x24\x0c\x85\xff\x8b\xe9\x74\x4c\x80\x3f\x00\x74\x47\x8b\x45\x0c\x53\x56\x8b\x75\x08\x3b\xf0\x74\x24";
    static const char get_int[] = "\x8b\x44\x24\x04\x85\xc0\x74\x1b\x80\x78\x0a\x03\x75\x15\x0f\xb7\x50\x08\x8b\x4c\x24\x08\x3b\xca\x73\x09\x8b\x40\x0c\x8b\x04\x88";
    static const char get_bool[] = "\x8b\x44\x24\x04\x85\xc0\x74\x1b\x80\x78\x0a\x01\x75\x15\x0f\xb7\x50\x08\x8b\x4c\x24\x08\x3b\xca\x73\x09\x8b\x40\x0c\x8a\x04\x88";
    if (table < m->base || table - m->base >= m->size - 0x9c) return false;
    return same_code(m, rd32(table), find, sizeof find - 1) && same_code(m, rd32(table + 0x7c), get_int, sizeof get_int - 1) &&
           same_code(m, rd32(table + 0x98), get_bool, sizeof get_bool - 1);
}

/* address of a zero-terminated string constant of the module, 0 if it has none */
static gaddr constant(gp_module *m, const char *s)
{
    char key[40] = { 0 };                                      /* with the zero before it: not the end of a longer one */
    size_t n = strlen(s);
    memcpy(key + 1, s, n);
    const uint8_t *p = memmem(G(m->base), m->size, key, n + 2);
    return p ? H(p) + 1 : 0;
}
/* The update function begins with
       mov ecx,[database]; mov ebp,[ecx]; push 0; push 0; mov edi,eax; push "UseAutoTarget"; push edi; call [ebp+0x58]
   and the function that turns the shots has
       call IsMultiplayer; test al,al; je; call ...; push 0; push 0; push "MPAutoTargetSpeed"
   in every version from 1.00 to 1.08. */
static bool find_addresses(gp_module *m, gaddr *database, gaddr *multiplayer)
{
    gaddr use = constant(m, "UseAutoTarget"), speed = constant(m, "MPAutoTargetSpeed");
    *database = *multiplayer = 0;
    if (!use || !speed) return false;
    for (gaddr a = m->base + 32, end = m->base + m->size - 16; a < end; a++) {
        if (rd8(a) != 0x68) continue;                          /* push constant */
        if (rd32(a + 1) == use && rd16(a - 14) == 0x0d8b && !memcmp(G(a - 8), "\x8b\x29\x6a\x00\x6a\x00\x8b\xf8", 8)) *database = rd32(a - 12);
        if (rd32(a + 1) == speed && rd8(a - 18) == 0xe8 && rd16(a - 13) == 0xc084 && rd8(a - 11) == 0x74 && rd8(a - 9) == 0xe8)
            *multiplayer = a - 13 + rd32(a - 17);
    }
    return *database && *multiplayer;
}

static gaddr category(gaddr db, const char *name)
{
    for (uint32_t i = 0, n = COUNT(db); i < n; i++) {
        gaddr e = ARRAY(db) + ENTRY * i;
        if (NAME(e) && !strcmp(G(NAME(e)), name)) return e;
    }
    return 0;
}
/* address of the first value of a record's attribute, 0 if there is none of that type */
static gaddr value(gaddr record, const char *name, int type)
{
    for (uint32_t i = 0, n = COUNT(record); i < n; i++) {
        gaddr e = ARRAY(record) + ENTRY * i;
        if (NAME(e) && !strcmp(G(NAME(e)), name)) return rd8(e + 10) == type && rd16(e + 8) ? ARRAY(e) : 0;
    }
    return 0;
}
/* The middle of the body and the head, so that a shot aimed at the head still goes there; limbs would only add work.
   The names are "Skeleton0_Upper_Torso", "Skeleton_PA_Head", "Skeleton2_Left_Pelvis"... Alma is not a target. */
static bool target_part(const char *record)
{
    static const char *const end[] = { "_head", "_head_alt", "torso", "_pelvis", "dronenode0", "turretnode0" };
    size_t n = strlen(record);
    for (size_t i = 0; i < sizeof end / sizeof *end; i++) {
        size_t k = strlen(end[i]);
        if (n >= k && !strcasecmp(record + n - k, end[i])) return true;
    }
    return false;
}

bool gp_aim_assist_set(gaddr interface, bool on, int *parts, int *weapons)
{
    gp_module *m = gp_module_by_name("GameDatabase.dll");
    *parts = *weapons = 0;
    if (!m || !interface || !known_layout(m, rd32(interface))) return false;
    for (gaddr p = rd32(interface + 8), end = rd32(interface + 12); p < end; p += 4) {      /* the loaded databases */
        gaddr db = rd32(p), nodes = db ? category(db, "Character/Models/Skeletons/Nodes") : 0;
        gaddr arms = db ? category(db, "Arsenal/Weapons/Default") : 0;
        if (!nodes || !arms) continue;
        for (uint32_t i = 0, n = COUNT(nodes); i < n; i++) {
            gaddr r = ARRAY(nodes) + ENTRY * i, v = value(r, "AutoTarget", TYPE_BOOL);
            if (v && NAME(r) && target_part(G(NAME(r)))) { wr32(v, on); ++*parts; }
        }
        for (uint32_t i = 0, n = COUNT(arms); i < n; i++) {
            gaddr v = value(ARRAY(arms) + ENTRY * i, "UseAutoTarget", TYPE_INT);
            if (v && rd32(v) == (on ? 1u : 2u)) wr32(v, on ? 2 : 1);
            if (v && rd32(v)) ++*weapons;
        }
    }
    return *parts && *weapons;
}

void gp_aim_assist(bool on)
{
    static bool applied, searched, failed;
    static uint64_t last_ns;
    static gaddr database, multiplayer;
    if (failed || (!on && !applied)) return;                   /* nothing to change for a mouse player */
    /* again twice a second: the game can load its database anew */
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (on == applied && now - last_ns < 500000000ull) return;
    gp_module *m = gp_module_by_name("GameClient.dll");
    if (!m || !m->loads) { applied = false; return; }
    if (!searched) {
        searched = true;
        if (!find_addresses(m, &database, &multiplayer)) {
            failed = true;
            gp_log("aim assist: not found in this version of the game");
            return;
        }
    }
    last_ns = now;
    gaddr interface = rd32(database);
    if (!interface) return;
    if (on && (gp_call_guest(gp_current(), multiplayer, 0, NULL) & 0xff)) on = false;       /* never against other players */
    int parts, weapons;
    if (!gp_aim_assist_set(interface, on, &parts, &weapons)) {
        failed = true;
        gp_log("aim assist: the game's database is not the expected one (%d body parts, %d weapons)", parts, weapons);
        return;
    }
    if (on != applied) gp_log("aim assist %s (%d body parts, %d weapons)", on ? "on: a controller is used" : "off", parts, weapons);
    applied = on;
}
