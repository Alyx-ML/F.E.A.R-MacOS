/* Takes the game's computer detection out.
   The game rates the computer against tables from 2005: on the first start and with "Auto-detect" in the options. On a Mac
   the result was the lowest detail and a resolution of 1024x768 at most. It also adds up the video memory that the settings
   need by the same tables, and warns when there is less: it asks DirectX's diagnostics for the memory and, without an answer,
   counts 0 MB.
   The tables are looked up by name. With the names changed in GameClient.dll the detection finds nothing to change, the
   resolution is the player's, and the settings need no memory: there is nothing to warn about. A missing field counts as 0.
   Where the game has no measurement yet, on the first start and whenever the pages Performance and Display open, it shows a box,
   "Detecting System Performance", and measures. The object that keeps the result is told that this was done.
   The row "Auto-detect" is taken out of the Performance page after the game has built the page. */
#include "gp_api.h"
#include <ctype.h>
#include <string.h>
#include <strings.h>

static gaddr build_page;                                   /* the page's own function */
static uint32_t rows_at;                                   /* offset of the list of rows in a page: {?, begin, end, ...} */
static gaddr row_help;                                     /* the row's help text, by which it is recognised */

/* the string as a whole; 0: missing */
static gaddr find_string(const gp_module *m, const char *s)
{
    const char *image = (const char *)G(m->base), *p = image;
    const size_t n = strlen(s) + 1;
    /* the start of a string: after the end of another, or at a multiple of 4 after a number; not the end of a longer name */
    while ((p = memmem(p + 1, m->size - (size_t)(p + 1 - image), s, n)))
        if (!p[-1] || (!((p - image) & 3) && !isalnum((unsigned char)p[-1]) && p[-1] != '_')) return m->base + (gaddr)(p - image);
    return 0;
}

static uint32_t BuildPage_(gp_thread *t)
{
    const uint32_t page = t->cpu._ecx, result = gp_call_guest_this(t, build_page, page, 0, NULL);
    const gaddr list = page + rows_at, begin = rd32(list + 4), end = rd32(list + 8);
    if (!begin || end <= begin || end - begin > 256) return result;
    for (gaddr row = begin; row < end; row += 4)
        for (uint32_t i = 0; i < 0x100; i += 4)
            if (rd32(rd32(row) + i) == row_help) {
                memmove(G(row), G(row + 4), end - row - 4);
                wr32(list + 8, end - 4);
                return result;
            }
    return result;
}
const gp_api gp_api_detect[] = { { "gameclient", "BuildPage", 0, BuildPage_ }, { 0 } };

/* The function of the page is the one that names the row:
     push name; mov ecx,page; call create; cmp eax,ebx; je +8; push eax; mov ecx,page; call add
   `add` starts with the offset of the list. The page's table of virtual functions has the function's address. */
static bool hide_row(gp_module *m)
{
    const gaddr name = find_string(m, "Performance_Auto");
    row_help = find_string(m, "Performance_Auto_Help");
    if (!name || !row_help) return false;
    const uint8_t *image = G(m->base), *at = NULL;
    uint8_t push[5] = { 0x68 };
    memcpy(push + 1, &name, 4);
    for (const uint8_t *p = image; (p = memmem(p, m->size - (size_t)(p - image), push, 5)); p++) { if (at) return false; at = p; }
    if (!at || (size_t)(at - image) + 32 > m->size) return false;
    if (at[7] != 0xe8 || memcmp(at + 12, "\x3b\xc3\x74\x08\x50", 5) || at[19] != 0xe8) return false;
    int32_t to; memcpy(&to, at + 20, 4);
    const int64_t add = (at - image) + 24 + to;
    if (add < 0 || add + 32 > m->size) return false;
    const uint8_t *lea = memmem(image + add, 24, "\x8d\xbe", 2);            /* lea edi,[esi+offset] */
    if (!lea) return false;
    memcpy(&rows_at, lea + 2, 4);
    if (rows_at > 0x1000) return false;

    uint32_t pe; memcpy(&pe, image + 0x3c, 4);
    uint16_t sections, optional; memcpy(&sections, image + pe + 6, 2); memcpy(&optional, image + pe + 20, 2);
    const gaddr site = m->base + (gaddr)(at - image);
    gaddr best = 0, entry = 0;
    for (int i = 0; i < sections; i++) {
        const uint8_t *s = image + pe + 24 + optional + 40 * i;
        uint32_t size, start; memcpy(&size, s + 8, 4); memcpy(&start, s + 12, 4);
        if (memcmp(s, ".rdata", 6)) continue;
        for (uint32_t o = start; o + 4 <= start + size && o + 4 <= m->size; o += 4) {
            const gaddr f = rd32(m->base + o);
            if (f <= site && site - f < 0x400 && f > best) { best = f; entry = m->base + o; }
        }
    }
    if (!best) return false;
    build_page = best;
    wr32(entry, gp_native_thunk("gameclient", "BuildPage"));
    return true;
}

static gaddr detector;                                     /* the function that returns the object with the measurements */
static uint8_t measured_at;                                /* offset of how much it has measured in there; 2: everything */

/* The pages have, before the box:
     call detector; cmp [eax+measured_at],1 or 2; jge or je past it; mov ecx,screen; push 0; push name; call show
   The first start has the box in a function of its own, called once:  call function; mov byte [first],0  */
static bool skip_box(gp_module *m)
{
    const uint8_t *image = G(m->base);
    detector = 0;
    for (int first = 0; first < 2; first++) {
        const gaddr name = find_string(m, first ? "PerformanceMessage_FirstTimeAutoDetect" : "PerformanceMessage_DetectVideoMemory");
        if (!name) return false;
        uint8_t push[5] = { 0x68 };
        memcpy(push + 1, &name, 4);
        const uint8_t *at = memmem(image, m->size, push, 5);
        if (!at) return false;
        const int64_t o = at - image;
        if (!first) {
            if (o < 32 || at[-19] != 0xe8 || at[-14] != 0x83 || at[-13] != 0x78 || at[-11] != 1 || at[-10] != 0x7d) return false;
            int32_t to; memcpy(&to, at - 18, 4);
            const int64_t f = o - 14 + to;
            if (f < 0 || f >= m->size) return false;
            measured_at = at[-12]; detector = m->base + (gaddr)f;
            continue;
        }
        for (int64_t i = 0; i + 12 <= m->size; i++) {
            int32_t to; memcpy(&to, image + i + 1, 4);
            if (image[i] != 0xe8 || image[i + 5] != 0xc6 || image[i + 6] != 0x05 || image[i + 11] || i + 5 + to > o || i + 5 + to < o - 0x60) continue;
            uint32_t flag; memcpy(&flag, image + i + 7, 4);
            if (flag < m->base || flag - m->base >= m->size || *(uint8_t *)G(flag) != 1) continue;
            *(uint8_t *)G(flag) = 0;
            return true;
        }
        return false;
    }
    return false;
}
void gp_detection_done(gp_module *m, gp_thread *t)
{
    if (!detector || strcasecmp(m->name, "GameClient.dll")) return;
    wr32(gp_call_guest(t, detector, 0, NULL) + measured_at, 2);
}

void gp_no_detection(gp_module *m)
{
    if (strcasecmp(m->name, "GameClient.dll")) return;
    static const char *const names[] = { "AutoDetect", "Performance_ScreenWidth", "Performance_ScreenHeight",
                                         "VideoMemory", "AdditionalVideoMemory", "AGPMemory", "AdditionalData" };
    static const char frame[] = "\0\0\x80\x36" "AntiAliasFSOverSample";       /* pixels to MB of a frame, 4 / 2^20, and the name after it */
    char *at = memmem(G(m->base), m->size, frame, sizeof frame);
    if (at) memset(at, 0, 4);
    else gp_log("%s: the size of a frame was not found: the game may warn about video memory", m->name);
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
        gaddr a; int found = 0;
        while ((a = find_string(m, names[i]))) { *(char *)G(a) = '~'; found++; }
        if (!found) gp_log("%s has no %s: the game may change the detail settings by itself or warn about them", m->name, names[i]);
    }
    if (!skip_box(m)) gp_log("%s: the box \"Detecting System Performance\" was not found: it may still show", m->name);
    if (!hide_row(m)) gp_log("%s: the row \"Auto-detect\" was not found and stays; it changes nothing", m->name);
}
