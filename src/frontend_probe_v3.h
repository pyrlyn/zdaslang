#ifndef ZDASLANG_FRONTEND_PROBE_V3_H
#define ZDASLANG_FRONTEND_PROBE_V3_H
#include "bridge_v3.h"
#include "frontend_probe_v1.h"

enum { ZDAS_FRONTEND_LOOP_CASES_V3 = 66 };
typedef struct zdas_loop_eval_v3 {
    uint32_t seed;
    int32_t n;
    uint32_t result;
} zdas_loop_eval_v3;
typedef int (*zdas_loop_consumer_v3)(void *user, const char *name,
    const zdas_loop_v3 *loop, const zdas_loop_eval_v3 *cases, uint32_t case_count);
/* Snapshot-only preparation: no interpreter simulation or timed oracle.
 * Callbacks borrow the records and must copy; one invocation per process. */
typedef int (*zdas_loop_prepare_consumer_v3)(void *user, const char *name, const zdas_loop_v3 *loop);
typedef struct zdas_loop_prepare_times_v3 {
    uint64_t initialize_ns;
    uint64_t frontend_ns;
    uint64_t export_ns;
    uint64_t callback_ns;
    uint64_t shutdown_ns;
} zdas_loop_prepare_times_v3;
#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_loop_probe_v3(const char *das_root, const char *script_path,
    const char *const *names, uint32_t name_count,
    zdas_loop_consumer_v3 consume, void *user, char *diagnostic, size_t diagnostic_size);
int zdas_frontend_loop_prepare_v3(const char *das_root, const char *script_path,
    const char *const *names, uint32_t name_count, zdas_loop_prepare_consumer_v3 consume,
    void *user, zdas_loop_prepare_times_v3 *times, char *diagnostic, size_t diagnostic_size);
/* Monotonic time for host kernel/setup timing, independent of wall clock. */
uint64_t zdas_loop_now_ns_v3(void);
#ifdef __cplusplus
}
#endif
#endif
