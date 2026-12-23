/* Takes the game's computer detection out.
   The game rates the computer against tables from 2005: on the first start and with "Auto-detect" in the options. On a Mac
   the result was the lowest detail and a resolution of 1024x768 at most. It also adds up the video memory that the settings
   need by the same tables, and warns when there is less: it asks DirectX's diagnostics for the memory and, without an answer,
   counts 0 MB.
   The tables are looked up by name. With the names changed in GameClient.dll the detection finds nothing to change, the
   resolution is the player's, and the settings need no memory: there is nothing to warn about. A missing field counts as 0.
   The row "Auto-detect" is taken out of the Performance page after the game has built the page. */
#include "gp_api.h"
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
    while ((p = memmem(p + 1, m->size - (size_t)(p + 1 - image), s, n))) if (!p[-1]) return m->base + (gaddr)(p - image);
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
    if (!hide_row(m)) gp_log("%s: the row \"Auto-detect\" was not found and stays; it changes nothing", m->name);
}
