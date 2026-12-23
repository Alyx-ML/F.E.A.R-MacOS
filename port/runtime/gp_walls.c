/* The walls of the level that is played (gp_walls.h).
   A level's file (Worlds\...\*.World00p) holds what the game draws of it: one list of vertices, one of triangles, and a table of meshes
   with their materials. The engine puts the two lists into two buffers as they are. Their sizes and some of the vertices tell which file
   it is. Every solid triangle marks the cells that it goes through. What is let out: glass, fences and leaves, which let light through;
   the sky; and doors and other moving things, whose places in the file are not those in the level. */
#include "gp.h"
#include "gp_walls.h"
#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#define CELL 25.0f                                         /* gp_enhance.m */
#ifndef BACKDROP
#define BACKDROP 200                                       /* cells: 50 m */
#endif
#define INTO 0.15f                                         /* dd_remember puts a surface this part of a cell behind itself */
enum { PROBES_X = 32, PROBES_Y = 16, SLOTS = PROBES_X * PROBES_Y * PROBES_X, SAMPLES = 8, SAMPLE = 32 };

/* ---------------------------------------------------------------- the game's archives */
typedef struct { uint64_t name; int archive; uint64_t at, size; } entry;
typedef struct { int archive; uint64_t at, size; uint32_t vb, ib; uint64_t vertices; uint8_t sample[SAMPLES][SAMPLE]; } level_file;
static char *archives[256]; static int narchives;
static entry *materials; static size_t nmaterials, most_materials;
static level_file *levels; static int nlevels;

static uint64_t hash_name(uint64_t h, const char *s, size_t n)
{
    for (size_t i = 0; i < n; i++) h = (h ^ (uint64_t)(s[i] == '/' ? '\\' : tolower((unsigned char)s[i]))) * 0x100000001b3ull;
    return h;
}
#define HASH0 0xcbf29ce484222325ull
static uint64_t sample_at(uint32_t vb, int i) { return (uint64_t)(vb - SAMPLE) * (uint32_t)i / (SAMPLES - 1) & ~15ull; }

static void read_level_head(int fd, int archive, uint64_t at, uint64_t size)
{
    uint32_t head[2], h[15];
    level_file l = { .archive = archive, .at = at, .size = size };
    if (size < 4096 || pread(fd, head, 8, (off_t)at) != 8 || head[0] != 113 || head[1] + 60ull > size || pread(fd, h, 60, (off_t)(at + head[1])) != 60) return;
    l.vertices = head[1] + 60ull; l.vb = h[13]; l.ib = h[14];
    if (l.vb < 1024 || l.ib < 6 || l.vertices + l.vb + l.ib > size) return;
    for (int i = 0; i < SAMPLES; i++) if (pread(fd, l.sample[i], SAMPLE, (off_t)(at + l.vertices + sample_at(l.vb, i))) != SAMPLE) return;
    level_file *more = realloc(levels, (size_t)(nlevels + 1) * sizeof *levels);
    if (!more) return;
    levels = more; levels[nlevels++] = l;
}
static void read_archive(const char *path)
{
    const int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0 || narchives == 256) { if (fd >= 0) close(fd); return; }
    uint32_t h[12];
    uint8_t *m = NULL;
    if (pread(fd, h, 48, 0) == 48 && !memcmp(h, "LTAR", 4) && h[2] && h[2] < 64u << 20 && h[3] < 1u << 20 && h[4] < 1u << 20) {
        const size_t files = 48 + (size_t)h[2], dirs = files + (size_t)h[4] * 32, end = dirs + (size_t)h[3] * 16;
        if ((m = malloc(end)) && pread(fd, m, end, 0) == (ssize_t)end) {
            const char *names = (const char *)m + 48;
            m[files - 1] = 0;
            archives[narchives] = strdup(path);
            uint32_t k = 0;
            for (uint32_t i = 0; i < h[3]; i++) {
                uint32_t d[4];                             /* name, first folder in it, next folder, number of files */
                memcpy(d, m + dirs + 16 * (size_t)i, 16);
                for (uint32_t j = 0; j < d[3] && k < h[4]; j++, k++) {
                    struct { uint32_t name, at[2], packed[2], size[2], compression; } f;
                    memcpy(&f, m + files + 32 * (size_t)k, 32);
                    if (f.name >= h[2] || d[0] >= h[2] || f.compression) continue;
                    const char *dir = names + d[0], *name = names + f.name, *dot = strrchr(name, '.');
                    uint64_t at, size;
                    memcpy(&at, f.at, 8); memcpy(&size, f.size, 8);
                    if (dot && !strcasecmp(dot, ".world00p")) read_level_head(fd, narchives, at, size);
                    if (!dot || strcasecmp(dot, ".mat00")) continue;
                    if (nmaterials == most_materials) {
                        entry *more = realloc(materials, (most_materials = most_materials * 2 + 4096) * sizeof *more);
                        if (!more) { most_materials = nmaterials; continue; }
                        materials = more;
                    }
                    uint64_t n = hash_name(HASH0, dir, strlen(dir));
                    if (*dir) n = hash_name(n, "\\", 1);
                    materials[nmaterials++] = (entry){ hash_name(n, name, strlen(name)), narchives, at, size };
                }
            }
            narchives++;
        }
    }
    free(m);
    close(fd);
}
static int by_name(const void *a, const void *b)
{
    const entry *x = a, *y = b;
    return x->name != y->name ? (x->name < y->name ? -1 : 1) : x->archive - y->archive;
}
static int by_text(const void *a, const void *b) { return strcasecmp(*(char *const *)a, *(char *const *)b); }
static void read_folder(const char *folder)
{
    char *found[256], path[1200];
    int n = 0;
    DIR *d = opendir(folder);
    if (!d) return;
    for (struct dirent *e; n < 256 && (e = readdir(d));) {
        const char *dot = strrchr(e->d_name, '.');
        if (dot && !strcasecmp(dot, ".arch00")) found[n++] = strdup(e->d_name);
    }
    closedir(d);
    qsort(found, (size_t)n, sizeof *found, by_text);
    for (int i = 0; i < n; i++) { snprintf(path, sizeof path, "%s/%s", folder, found[i]); read_archive(path); free(found[i]); }
}
static void read_archives(void)
{
    /* an expansion lies in a folder of the game's and uses the game's archives as well */
    const char *name = strrchr(gp_game_dir, '/');
    if (name && !strncasecmp(name + 1, "FEARXP", 6)) {
        char game[1024];
        snprintf(game, sizeof game, "%.*s", (int)(name - gp_game_dir), gp_game_dir);
        read_folder(game);
    }
    read_folder(gp_game_dir);
    if (nmaterials) qsort(materials, nmaterials, sizeof *materials, by_name);
}

/* ---------------------------------------------------------------- the walls */
typedef struct { uint64_t key; uint8_t cell[WALL_CELLS]; } block;       /* key 0: free */
typedef struct { block *b; uint32_t size, n, number; int file; } walls;
static uint64_t key_of(int x, int y, int z) { return 1ull << 63 | (uint64_t)(x & 0xfffff) << 40 | (uint64_t)(y & 0xfffff) << 20 | (uint64_t)(z & 0xfffff); }
static uint32_t place_of(uint64_t key, uint32_t size) { return (uint32_t)((key * 0x9E3779B97F4A7C15ull) >> 32) & (size - 1); }
static const block *find_block(const walls *w, uint64_t key)
{
    for (uint32_t i = place_of(key, w->size); w->b[i].key; i = (i + 1) & (w->size - 1)) if (w->b[i].key == key) return &w->b[i];
    return NULL;
}
static block *make_block(walls *w, uint64_t key)
{
    if (w->n >= w->size / 4 * 3) {
        walls more = { .b = calloc((size_t)w->size * 2, sizeof(block)), .size = w->size * 2, .n = w->n };
        if (!more.b) return NULL;
        for (uint32_t i = 0; i < w->size; i++) if (w->b[i].key) {
            uint32_t at = place_of(w->b[i].key, more.size);
            while (more.b[at].key) at = (at + 1) & (more.size - 1);
            more.b[at] = w->b[i];
        }
        free(w->b);
        *w = more;
    }
    uint32_t i = place_of(key, w->size);
    for (; w->b[i].key; i = (i + 1) & (w->size - 1)) if (w->b[i].key == key) return &w->b[i];
    w->b[i].key = key; w->n++;
    return &w->b[i];
}
static void mark(walls *w, const int c[3], uint8_t faces)
{
    static _Thread_local struct { const walls *w; uint32_t n; uint64_t key; block *b; } last;
    const uint64_t key = key_of(c[0] >> 2, c[1] >> 2, c[2] >> 2);
    if (last.w != w || last.key != key || last.n != w->n) {
        block *b = make_block(w, key);
        if (!b) return;
        last.w = w; last.key = key; last.b = b; last.n = w->n;
    }
    last.b->cell[(c[0] & 3) + 4 * ((c[2] & 3) + 4 * (c[1] & 3))] |= faces;
}
/* The cells of a triangle: seen along the axis that it faces most, the one at each column whose middle it covers. A ray that goes from cell
   to cell through their sides then cannot slip through, and the wall is no thicker than one cell. */
static void fill_triangle(walls *w, float p[3][3])
{
    float n[3], a[3], b[3];
    for (int i = 0; i < 3; i++) { a[i] = p[1][i] - p[0][i]; b[i] = p[2][i] - p[0][i]; }
    n[0] = a[1] * b[2] - a[2] * b[1]; n[1] = a[2] * b[0] - a[0] * b[2]; n[2] = a[0] * b[1] - a[1] * b[0];
    const float len = sqrtf(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    if (!(len > 1e-3f)) return;
    int up = 0;
    uint8_t faces = 0;
    for (int i = 0; i < 3; i++) {
        n[i] /= len;
        if (n[i] > 0.3f) faces |= (uint8_t)(1 << (2 * i));
        if (n[i] < -0.3f) faces |= (uint8_t)(2 << (2 * i));
        if (fabsf(n[i]) > fabsf(n[up])) up = i;
    }
    for (int k = 0; k < 3; k++) for (int i = 0; i < 3; i++) { p[k][i] = p[k][i] / CELL - INTO * n[i]; if (!(fabsf(p[k][i]) < 100000)) return; }
    /* the hills and house fronts around a level are huge, and too far away to light anything */
    float size = 0;
    for (int i = 0; i < 3; i++) size = fmaxf(size, fmaxf(p[0][i], fmaxf(p[1][i], p[2][i])) - fminf(p[0][i], fminf(p[1][i], p[2][i])));
    if (size > BACKDROP) return;
    const int u = (up + 1) % 3, v = (up + 2) % 3;
    const float lo = fminf(p[0][v], fminf(p[1][v], p[2][v])), hi = fmaxf(p[0][v], fmaxf(p[1][v], p[2][v]));
    const float edge = 1e-3f;                              /* columns on the edge of two triangles belong to both */
    for (int y = (int)ceilf(lo - 0.5f - edge); (float)y + 0.5f <= hi + edge; y++) {
        const float at = fminf(fmaxf((float)y + 0.5f, lo), hi);
        float from = 1e9f, to = -1e9f;
        for (int k = 0; k < 3; k++) {
            const float *s = p[k], *e = p[(k + 1) % 3];
            if (fminf(s[v], e[v]) > at || fmaxf(s[v], e[v]) < at) continue;
            const float t = e[v] != s[v] ? (at - s[v]) / (e[v] - s[v]) : 0, x = s[u] + (e[u] - s[u]) * t;
            from = fminf(from, x); to = fmaxf(to, x);
            if (e[v] == s[v]) { from = fminf(from, e[u]); to = fmaxf(to, e[u]); }
        }
        for (int x = (int)ceilf(from - 0.5f - edge); (float)x + 0.5f <= to + edge; x++) {
            int c[3];
            c[u] = x; c[v] = y;
            c[up] = (int)floorf(p[0][up] - (n[u] * ((float)x + 0.5f - p[0][u]) + n[v] * ((float)y + 0.5f - p[0][v])) / n[up]);
            mark(w, c, faces);
        }
    }
}
/* the material stops light */
static bool solid(const char *name, size_t length)
{
    const entry want = { .name = hash_name(HASH0, name, length) };
    size_t lo = 0, hi = nmaterials;
    while (lo < hi) { const size_t mid = (lo + hi) / 2; if (materials[mid].name <= want.name) lo = mid + 1; else hi = mid; }
    if (!lo || materials[lo - 1].name != want.name) return false;            /* the last of the same name: a later archive replaces an earlier one */
    const entry *e = &materials[lo - 1];
    char b[300] = { 0 };
    const int fd = open(archives[e->archive], O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    const ssize_t n = pread(fd, b, e->size < 299 ? e->size : 299, (off_t)e->at);
    close(fd);
    uint16_t l;
    memcpy(&l, b + 8, 2);
    if (n < 12 || memcmp(b, "LTMI", 4) || l < 5 || 10 + l > n) return false;
    b[10 + l] = 0;
    const char *shader = strcasestr(b + 10, "\\solid\\");
    if (!shader) return strcasestr(b + 10, "\\prototype\\specular") != NULL;
    static const char *const open_[] = { "glass", "sky", "specular_alphatest", "effect" };
    for (int i = 0; i < 4; i++) if (!strncasecmp(shader + 7, open_[i], strlen(open_[i]))) return false;
    return true;
}
static bool read_walls(const level_file *l, walls *w)
{
    const int fd = open(archives[l->archive], O_RDONLY | O_CLOEXEC);
    const size_t size = (size_t)(l->size - l->vertices);
    uint8_t *b = fd >= 0 && size < 1u << 30 ? malloc(size) : NULL;
    bool ok = b && pread(fd, b, size, (off_t)(l->at + l->vertices)) == (ssize_t)size;
    if (fd >= 0) close(fd);
    uint32_t count = 0;
    size_t at = (size_t)l->vb + l->ib;
    /* the table: the number of meshes, and the first one, which has the first vertices and triangles */
    typedef struct { uint32_t first, vertices, stride, start, base, triangles, material, joints, layout; } mesh;
    mesh m;
    for (bool found = false; ok && !found; at++) {
        if (at + 40 > size || at > (size_t)l->vb + l->ib + (4u << 20)) { ok = false; break; }
        memcpy(&count, b + at, 4); memcpy(&m, b + at + 4, 36);
        found = count > 0 && count < 65536 && !m.first && m.vertices && m.stride >= 12 && m.stride < 200 && !m.start && m.triangles && m.joints < 256 && m.layout < 64;
        if (found) {                                       /* and the second one begins where it ends */
            mesh next = { 0 };
            if (count > 1 && at + 4 + 72 + m.joints <= size) memcpy(&next, b + at + 40 + m.joints, 36);
            found = count == 1 || (next.start == 3 * m.triangles && next.stride >= 12 && next.stride < 200);
        }
    }
    const size_t table = at + 3;                           /* past the number; the loop has gone one further */
    size_t end = table;
    for (uint32_t i = 0; ok && i < count; i++) {
        if (end + 36 > size) { ok = false; break; }
        memcpy(&m, b + end, 36);
        end += 36 + (size_t)m.joints;
    }
    /* the names of the materials */
    enum { MOST = 4096 };
    bool *stops = calloc(MOST, sizeof *stops);
    uint32_t names = 0;
    for (size_t limit = end + 400000; ok && end + 8 < size && end < limit; end++) {
        uint16_t n;
        memcpy(&n, b + end, 2);
        if (n > 6 && n < 200 && end + 2 + n <= size && !strncasecmp((const char *)b + end + 2 + n - 6, ".mat00", 6) && isprint(b[end + 2])) break;
    }
    while (ok && stops && names < MOST && end + 8 < size) {
        uint16_t n;
        memcpy(&n, b + end, 2);
        if (n <= 6 || n >= 200 || end + 2 + n > size || strncasecmp((const char *)b + end + 2 + n - 6, ".mat00", 6)) break;
        stops[names++] = solid((const char *)b + end + 2, n);
        end += 2 + (size_t)n;
    }
    ok = ok && stops && names;
    uint64_t triangles = 0;
    uint32_t moving = 0;
    size_t record = table;
    *w = (walls){ .b = ok ? calloc(1 << 16, sizeof(block)) : NULL, .size = 1 << 16 };
    ok = ok && w->b;
    for (uint32_t i = 0; ok && i < count; i++) {
        memcpy(&m, b + record, 36);
        record += 36 + (size_t)m.joints;
        if (m.material >= names || !stops[m.material] || m.stride < 24 || ((uint64_t)m.start + 3ull * m.triangles) * 2 > l->ib) continue;
        const uint8_t *index = b + l->vb + 2 * (size_t)m.start;
        float low[3] = { 1e9f, 1e9f, 1e9f }, high[3] = { -1e9f, -1e9f, -1e9f };
        bool inside = true;
        for (int pass = 0; pass < 2 && inside; pass++) {
            for (uint32_t t = 0; t < m.triangles && inside; t++) {
                float p[3][3];
                for (int k = 0; k < 3; k++) {
                    uint16_t x;
                    memcpy(&x, index + 2 * (3 * (size_t)t + (size_t)k), 2);
                    const uint64_t v = ((uint64_t)m.base + x) * m.stride;
                    if (v + 12 > l->vb) { inside = false; break; }
                    memcpy(p[k], b + v, 12);
                    if (!pass) for (int j = 0; j < 3; j++) { low[j] = fminf(low[j], p[k][j]); high[j] = fmaxf(high[j], p[k][j]); }
                }
                if (pass && inside) { fill_triangle(w, p); triangles++; }
            }
            /* what moves has its vertices around its own middle or hinge, not where it is in the level */
            bool own = !pass;
            for (int j = 0; j < 3; j++) own = own && low[j] <= 10 && high[j] >= -10 && high[j] - low[j] < 800;
            if (own) { moving++; inside = false; }
        }
    }
    if (ok) gp_log("graphics: walls of the level: %llu triangles of %u meshes in %u blocks; %u meshes move", (unsigned long long)triangles, count, w->n, moving);
    else { free(w->b); w->b = NULL; }
    free(stops);
    free(b);
    return ok;
}

/* ---------------------------------------------------------------- the thread */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static int wanted = -1;                                    /* under the lock: a level to read */
static _Atomic(walls *) done;                              /* what the thread has read; the renderer takes it */
static atomic_bool listed;                                 /* the archives are known; they do not change any more */
static void *reader(void *none)
{
    pthread_setname_np("walls");
    read_archives();
    atomic_store(&listed, true);
    static uint32_t number;
    for (;;) {
        pthread_mutex_lock(&lock);
        while (wanted < 0) pthread_cond_wait(&wake, &lock);
        const int which = wanted;
        wanted = -1;
        pthread_mutex_unlock(&lock);
        walls *w = calloc(1, sizeof *w);
        if (!w || !read_walls(&levels[which], w)) { free(w); gp_log("graphics: the walls of the level cannot be read"); continue; }
        w->number = ++number; w->file = which;
        walls *old = atomic_exchange(&done, w);
        if (old) { free(old->b); free(old); }
    }
    return none;
}

static walls *now;                                         /* of the renderer */
static struct { uint32_t vb, ib; int file; } level = { 0, 0, -1 };       /* that is drawn */
static struct { uint64_t key; } sent[SLOTS];    /* what each place of the shader's grid was looked up for */
static int32_t was[3];
static bool complete;

void gp_walls_level(const uint8_t *vertices, uint32_t vb, uint32_t ib)
{
    static const uint8_t *asked;
    if (vb == level.vb && ib == level.ib && vertices == asked) return;
    static bool started;
    if (!started) {
        started = true;
        pthread_t t;
        pthread_attr_t a;
        pthread_attr_init(&a);
        pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
        pthread_attr_set_qos_class_np(&a, QOS_CLASS_UTILITY, 0);
        if (pthread_create(&t, &a, reader, NULL)) gp_log("graphics: no thread for the walls");
        pthread_attr_destroy(&a);
    }
    if (!atomic_load(&listed)) return;                     /* asked again in the next frame */
    /* The lists of the buffers may be longer than those of the file: finer furniture is added to their ends. */
    int file = -1;
    for (int i = 0; i < nlevels; i++) {
        const level_file *l = &levels[i];
        if (l->vb > vb || l->ib > ib || (file >= 0 && l->vb <= levels[file].vb)) continue;
        bool same = true;
        for (int k = 0; k < SAMPLES && same; k++) same = !memcmp(vertices + sample_at(l->vb, k), l->sample[k], SAMPLE);
        if (same) file = i;
    }
    if (file < 0) return;                                  /* another large buffer, or one that is still being filled */
    asked = vertices; level.vb = vb; level.ib = ib;
    if (file == level.file) return;                        /* the same level once more */
    level.file = file;
    if (now) { free(now->b); free(now); now = NULL; }
    pthread_mutex_lock(&lock);
    wanted = file;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&lock);
}

static uint32_t stamp_of(const int32_t c[3], uint32_t number)       /* dd_stamp() of probes.metal, for the blocks */
{
    return ((uint32_t)(c[0] >> 5 & 1023) | (uint32_t)(c[1] >> 4 & 1023) << 10 | (uint32_t)(c[2] >> 5 & 1023) << 20) ^ (number * 2654435769u);
}
static int16_t order[SLOTS][3];
static int by_distance(const void *a, const void *b)
{
    int d[2];
    for (int i = 0; i < 2; i++) { const int16_t *p = i ? b : a; const int x = 2 * p[0] + 1 - PROBES_X, y = 2 * p[1] + 1 - PROBES_Y, z = 2 * p[2] + 1 - PROBES_X; d[i] = x * x + y * y + z * z; }
    return d[0] - d[1];
}
uint32_t gp_walls_new(const int32_t first[3], gp_wall_block *out, uint32_t most, uint32_t *number)
{
    walls *w = atomic_exchange(&done, NULL);
    if (w && w->file != level.file) { free(w->b); free(w); w = NULL; }      /* the player has gone on to another level */
    if (w) {
        if (now) { free(now->b); free(now); }
        now = w;
        memset(sent, 0, sizeof sent);
        complete = false;
    }
    *number = now ? now->number : 0;
    if (!now) return 0;
    if (memcmp(was, first, sizeof was)) { memcpy(was, first, sizeof was); complete = false; }
    if (complete) return 0;
    if (!order[0][0] && !order[SLOTS - 1][0]) {
        for (int i = 0; i < SLOTS; i++) { order[i][0] = (int16_t)(i % PROBES_X); order[i][1] = (int16_t)(i / (PROBES_X * PROBES_X)); order[i][2] = (int16_t)(i / PROBES_X % PROBES_X); }
        qsort(order, SLOTS, sizeof *order, by_distance);
    }
    uint32_t n = 0;
    for (int i = 0; i < SLOTS; i++) {
        const int32_t c[3] = { first[0] + order[i][0], first[1] + order[i][1], first[2] + order[i][2] };
        const uint32_t slot = (uint32_t)((c[0] & (PROBES_X - 1)) + PROBES_X * ((c[2] & (PROBES_X - 1)) + PROBES_X * (c[1] & (PROBES_Y - 1))));
        const uint64_t key = key_of(c[0], c[1], c[2]);
        if (sent[slot].key == key) continue;
        const block *b = find_block(now, key);
        if (b) {
            if (n == most) return n;                       /* the rest in the next frames */
            out[n].slot = slot; out[n].stamp = stamp_of(c, now->number);
            memcpy(out[n++].cell, b->cell, WALL_CELLS);
        }
        sent[slot].key = key;
    }
    complete = true;
    return n;
}
