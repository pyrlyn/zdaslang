// The generated header is the authority for this native library C ABI.
#define _POSIX_C_SOURCE 200809L
#include "zdas_bench.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) abort();
    return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}

int main(void) {
    zdas_bench_ctx *ctx = zdas_bench_create();
    if (!ctx) {
        fprintf(stderr, "native lib create failed: %s\n", zdas_bench_last_error(NULL));
        return 2;
    }
    for (uint32_t r = 0; r < 8; ++r) {
        uint64_t start = now_ns();
        uint32_t scalar = zdas_bench_scalar_loop(ctx, 123456789U + r, 100000);
        uint64_t elapsed = now_ns() - start;
        if (zdas_bench_last_error(ctx)) return 3;
        printf("ZDAS_BENCH|scalar|%" PRIu32 "|%" PRIu64 "|%" PRIu32 "\n", r, elapsed, scalar);
        start = now_ns();
        uint32_t branch = zdas_bench_branch_loop(ctx, 123456789U + r, 100000);
        elapsed = now_ns() - start;
        if (zdas_bench_last_error(ctx)) return 4;
        printf("ZDAS_BENCH|branch|%" PRIu32 "|%" PRIu64 "|%" PRIu32 "\n", r, elapsed, branch);
    }
    zdas_bench_destroy(ctx);
    zdas_bench_shutdown_runtime();
    return 0;
}
