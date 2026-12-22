/* The GPU time of every pass of a frame, from Metal's timestamps between the encoders. */
#import <Metal/Metal.h>
#include "gp.h"
#include "gp_api.h"
#include "gp_d3d9_state.h"
#include "gp_gputime.h"
#include <string.h>

enum { MARKS = 400, SUMS = 64, MEASURED = 60 };
static struct { id<MTL4CounterHeap> heap; int n; const char *name[MARKS]; uint64_t serial; } frames[FRAMES + 1];
static int cur = -1, left, collected;
static struct { const char *name; double ms; int count; } sums[SUMS];
static int nsums;
static double total;

void gp_gputime_request(void) { if (!left) { left = MEASURED; collected = nsums = 0; total = 0; } }

static void collect(int i)
{
    if (!frames[i].n) return;
    NSData *d = [frames[i].heap resolveCounterRange:NSMakeRange(0, (NSUInteger)frames[i].n)];
    const MTL4TimestampHeapEntry *e = d.bytes;
    const double ms = 1000.0 / (double)[gp_mtl queryTimestampFrequency];
    for (int k = 1; e && k < frames[i].n; k++) {
        const double t = e[k].timestamp > e[k - 1].timestamp ? (double)(e[k].timestamp - e[k - 1].timestamp) * ms : 0;
        int s = 0;
        while (s < nsums && strcmp(sums[s].name, frames[i].name[k])) s++;
        if (s == nsums) { if (nsums == SUMS) continue; sums[nsums].name = frames[i].name[k]; sums[nsums].ms = 0; sums[nsums++].count = 0; }
        sums[s].ms += t; sums[s].count++; total += t;
    }
    frames[i].n = 0;
    if (++collected < MEASURED) return;
    gp_log("gpu: %.2f ms per frame", total / MEASURED);
    for (int s = 0; s < nsums; s++) gp_log("gpu: %7.3f ms %5.1f x %s", sums[s].ms / MEASURED, (double)sums[s].count / MEASURED, sums[s].name);
}

void gp_gputime_begin(void)
{
    const uint64_t done = D.frame_event.signaledValue;
    for (int i = 0; i <= FRAMES; i++) if (frames[i].n && frames[i].serial <= done) collect(i);
    cur = -1;
    if (!left) return;
    for (int i = 0; i <= FRAMES && cur < 0; i++) if (!frames[i].n) cur = i;
    if (cur < 0) return;
    if (!frames[cur].heap) {
        MTL4CounterHeapDescriptor *d = [MTL4CounterHeapDescriptor new];
        d.type = MTL4CounterHeapTypeTimestamp; d.count = MARKS;
        NSError *e = nil;
        frames[cur].heap = [gp_mtl newCounterHeapWithDescriptor:d error:&e];
        if (!frames[cur].heap) { gp_log("gpu: no timestamps: %s", e.localizedDescription.UTF8String); left = 0; cur = -1; return; }
    }
    left--;
    frames[cur].serial = D.frame_serial + 1;
    gp_gputime_mark("");
}
void gp_gputime_mark(const char *what)
{
    if (cur < 0 || frames[cur].n == MARKS) return;
    frames[cur].name[frames[cur].n] = what;
    [D.cmd writeTimestampIntoHeap:frames[cur].heap atIndex:(NSUInteger)frames[cur].n++];
}
void gp_gputime_mark_in(id<MTL4ComputeCommandEncoder> ce, const char *what)
{
    if (cur < 0 || frames[cur].n == MARKS) return;
    frames[cur].name[frames[cur].n] = what;
    [ce writeTimestampWithGranularity:MTL4TimestampGranularityPrecise intoHeap:frames[cur].heap atIndex:(NSUInteger)frames[cur].n++];
}
void gp_gputime_end(void) { gp_gputime_mark("present and rest"); cur = -1; }
