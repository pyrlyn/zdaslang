// Both lane hosts use the same driver, timings, seed grid and checks.
// The stock generated header is authoritative; own header declares the
// verified direct pure kernel ABI (not a drop-in stock Context ABI).
#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef ZDAS_STOCK_LIB
#include "zdas_bench.h"
typedef zdas_bench_ctx *Host;
static Host create(void) { return zdas_bench_create(); }
static uint32_t scalar(Host h, uint32_t seed, int32_t n) { return zdas_bench_scalar_loop(h, seed, n); }
static uint32_t branch(Host h, uint32_t seed, int32_t n) { return zdas_bench_branch_loop(h, seed, n); }
static int failed(Host h) { return zdas_bench_last_error(h) != NULL; }
static void finish(Host h) { zdas_bench_destroy(h); zdas_bench_shutdown_runtime(); }
#else
#include "zdas_own_aot.h"
typedef void *Host;
static Host create(void) { static char marker; return &marker; } // no runtime state, dummy nonnull marker never dereferenced
static uint32_t scalar(Host h, uint32_t seed, int32_t n) { (void)h; return zdas_bench_scalar(seed, n); }
static uint32_t branch(Host h, uint32_t seed, int32_t n) { (void)h; return zdas_bench_branch(seed, n); }
static int failed(Host h) { (void)h; return 0; }
static void finish(Host h) { (void)h; }
#endif

static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) abort();
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

static int verify_one(Host h, uint32_t seed, int32_t n) {
    uint32_t s = scalar(h, seed, n);
    if (failed(h)) return 0;
    uint32_t b = branch(h, seed, n);
    if (failed(h)) return 0;
    printf("ZDAS_AOT_VERIFY|%" PRIu32 "|%" PRId32 "|%" PRIu32 "|%" PRIu32 "\n", seed, n, s, b);
    return 1;
}
static int verify(Host h) {
    const uint32_t seeds[] = {0, 1, 2, 0x7fffffffU, 0x80000000U, 0xfffffffeU, UINT32_MAX};
    const int32_t bounds[] = {INT32_MIN, -7, -1, 0, 1, 2, 7, 31};
    for (size_t a = 0; a < sizeof(seeds)/sizeof(seeds[0]); ++a)
        for (size_t b = 0; b < sizeof(bounds)/sizeof(bounds[0]); ++b)
            if (!verify_one(h, seeds[a], bounds[b])) return 0;
    for (uint32_t r = 0; r < 8; ++r)
        if (!verify_one(h, 123456789U + r, 100000)) return 0;
    return verify_one(h, 0, 100000) && verify_one(h, UINT32_MAX, 100000);
}
int main(int argc, char **argv) {
    const int verification = argc == 2 && strcmp(argv[1], "--verify") == 0;
    if (argc != 1 && !verification) return 1;
    uint64_t start = now_ns();
    Host h = create();
    uint64_t setup = now_ns() - start;
    if (!h) { fprintf(stderr, "library instance creation failed\n"); return 2; }
    if (verification) {
        int ok = verify(h);
        finish(h);
        return ok ? 0 : 3;
    }
    printf("ZDAS_AOT_SETUP_NS|%" PRIu64 "\n", setup);
    for (uint32_t r = 0; r < 8; ++r) {
        start = now_ns();
        uint32_t s = scalar(h, 123456789U + r, 100000);
        uint64_t elapsed = now_ns() - start;
        if (failed(h)) return 4;
        printf("ZDAS_BENCH|scalar|%" PRIu32 "|%" PRIu64 "|%" PRIu32 "\n", r, elapsed, s);
        start = now_ns();
        uint32_t b = branch(h, 123456789U + r, 100000);
        elapsed = now_ns() - start;
        if (failed(h)) return 5;
        printf("ZDAS_BENCH|branch|%" PRIu32 "|%" PRIu64 "|%" PRIu32 "\n", r, elapsed, b);
    }
    start = now_ns();
    finish(h);
    printf("ZDAS_AOT_TEARDOWN_NS|%" PRIu64 "\n", now_ns() - start);
    return 0;
}
