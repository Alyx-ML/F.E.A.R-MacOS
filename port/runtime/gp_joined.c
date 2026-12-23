/* See gp_joined.h. The layout is described in port/blender/archive.py. */
#include "gp.h"
#include "gp_joined.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { uint64_t at, size, from, source; } piece;
static struct { uint64_t size; uint32_t nsources, npieces; int *files; piece *pieces; } joined;

static bool all(int fd, void *to, size_t n, off_t at)
{
    for (size_t got = 0; got < n;) {
        const ssize_t k = pread(fd, (char *)to + got, n - got, at + (off_t)got);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return false;
        got += (size_t)k;
    }
    return true;
}

bool gp_joined_open(const char *path)
{
    struct { char magic[8]; uint64_t size; uint32_t nsources, npieces; } head;
    struct { uint64_t size; char path[1024]; } source;
    const int own = open(path, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (own < 0 || fstat(own, &st) || !all(own, &head, sizeof head, 0) || memcmp(head.magic, "JOINED1", 8) || head.nsources > 64 || !head.npieces || head.npieces > 1u << 20) goto bad;
    joined.files = malloc((head.nsources + 1) * sizeof *joined.files);
    joined.pieces = malloc(head.npieces * sizeof *joined.pieces);
    if (!joined.files || !joined.pieces) gp_fatal("out of host memory");
    uint64_t sizes[65] = { (uint64_t)st.st_size };
    joined.files[0] = own;
    off_t at = sizeof head;
    for (uint32_t i = 1; i <= head.nsources; i++, at += sizeof source) {
        if (!all(own, &source, sizeof source, at) || source.path[sizeof source.path - 1]) goto bad;
        joined.files[i] = open(source.path, O_RDONLY | O_CLOEXEC);
        if (joined.files[i] < 0 || fstat(joined.files[i], &st) || (uint64_t)st.st_size != source.size) { gp_log("%s is not as it was when %s was made", source.path, path); return false; }
        sizes[i] = source.size;
    }
    if (!all(own, joined.pieces, head.npieces * sizeof *joined.pieces, at)) goto bad;
    uint64_t next = 0;
    for (uint32_t i = 0; i < head.npieces; i++) {
        const piece *p = &joined.pieces[i];
        if (p->at != next || !p->size || p->source > head.nsources || p->from > sizes[p->source] || p->size > sizes[p->source] - p->from) goto bad;
        next += p->size;
    }
    if (next != head.size) goto bad;
    joined.nsources = head.nsources; joined.npieces = head.npieces; joined.size = head.size;
    return true;
bad:
    gp_log("%s cannot be used", path);
    return false;
}

off_t gp_joined_size(void) { return (off_t)joined.size; }

ssize_t gp_joined_read(int fd, void *to, size_t n)
{
    const off_t at = lseek(fd, 0, SEEK_CUR);
    if (at < 0) return -1;
    if ((uint64_t)at >= joined.size || !n) return 0;
    uint32_t lo = 0, hi = joined.npieces - 1;                 /* the last piece that starts at or before it */
    while (lo < hi) {
        const uint32_t mid = (lo + hi + 1) / 2;
        if (joined.pieces[mid].at <= (uint64_t)at) lo = mid; else hi = mid - 1;
    }
    const piece *p = &joined.pieces[lo];
    const uint64_t in = (uint64_t)at - p->at, left = p->size - in;
    const ssize_t k = pread(joined.files[p->source], to, n < left ? n : (size_t)left, (off_t)(p->from + in));
    if (k > 0 && lseek(fd, at + k, SEEK_SET) < 0) return -1;
    return k;
}
