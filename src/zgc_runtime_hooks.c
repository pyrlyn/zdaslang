// Narrow consumer-runtime hooks for the pinned gc-rc archive only. No Daslang
// Runtime or stock object is linked. Actual -Dleakcheck callbacks count regions.
#define _POSIX_C_SOURCE 200809L
#include "kxgc.h"
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

_Static_assert(KXGC_API_VERSION == 1, "wrong KXGC ABI");
_Static_assert(sizeof(void *) == 8 && sizeof(KxVTab) == 40, "64-bit KX header/vtable only");
_Static_assert(offsetof(KxVTab, rel) == 0 && offsetof(KxVTab, trav) == 8 &&
    offsetof(KxVTab, relo) == 16 && offsetof(KxVTab, freemem) == 24 && offsetof(KxVTab, cyclic) == 32,
    "wrong KX vtable offsets");

int rt_rel_draining = 0;
int rt_relo_owner = 0;
_Thread_local int rt_trav_mode = RT_TRAV_SCAN;

struct ZdasZgcCounters { int64_t allocated, freed, live, pauses; };
static struct ZdasZgcCounters counters;

void rt_panic(const char *msg) {
    fprintf(stderr, "managed probe: %s\n", msg ? msg : "collector panic");
    abort();
}
int64_t rt_nanos(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) rt_panic("monotonic clock failed");
    return (int64_t)ts.tv_sec * INT64_C(1000000000) + ts.tv_nsec;
}
void rt_gc_note_pause(int64_t ns) { (void)ns; ++counters.pauses; }
void rt_leak_obj(int64_t delta) {
    if (delta == 1) { ++counters.allocated; ++counters.live; }
    else if (delta == -1 && counters.live > 0) { ++counters.freed; --counters.live; }
    else rt_panic("invalid object-accounting transition");
}
void zdas_zgc_counters(struct ZdasZgcCounters *out) { *out = counters; }
