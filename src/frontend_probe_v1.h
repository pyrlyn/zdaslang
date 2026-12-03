#ifndef ZDASLANG_FRONTEND_PROBE_V1_H
#define ZDASLANG_FRONTEND_PROBE_V1_H

#include "bridge_v2.h"
#include <stddef.h>

/* First pinned-frontend experiment only. One invocation per process, no
 * concurrency, trusted local fixtures. The callback borrows the snapshot and
 * interpreter cases during the call; it must copy anything it retains. */
enum {
    ZDAS_FRONTEND_OK = 0,
    ZDAS_FRONTEND_BAD_ARGUMENT = 1,
    ZDAS_FRONTEND_COMPILE_FAILED = 2,
    ZDAS_FRONTEND_EXPORT_REFUSED = 3,
    ZDAS_FRONTEND_INTERPRETER_FAILED = 4,
    ZDAS_FRONTEND_CONSUMER_FAILED = 5,
    ZDAS_FRONTEND_HOST_ERROR = 6,
    ZDAS_FRONTEND_CASES_V1 = 52
};
typedef struct zdas_eval_pair_v1 {
    uint32_t a;
    uint32_t b;
    uint32_t result;
} zdas_eval_pair_v1;

typedef int (*zdas_frontend_consumer_v1)(void *user, const char *name,
    const zdas_function_v1 *function, const zdas_eval_pair_v1 *cases, uint32_t case_count);

#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_probe_v1(const char *das_root, const char *script_path,
    const char *const *names, uint32_t name_count,
    zdas_frontend_consumer_v1 consume, void *user, char *diagnostic, size_t diagnostic_size);
/* Explicitly version-aware producer: may emit V1 pure DAG or canonical V2
 * conditional records. Old V1 entrypoint never emits a V2 record. */
int zdas_frontend_probe_v2(const char *das_root, const char *script_path,
    const char *const *names, uint32_t name_count,
    zdas_frontend_consumer_v1 consume, void *user, char *diagnostic, size_t diagnostic_size);
/* Stock interpreter lifetime oracle only: does not invoke a native consumer. */
int zdas_frontend_memory_probe_v1(const char *das_root, const char *script_path,
    uint32_t persistent_heap, char *diagnostic, size_t diagnostic_size);
#ifdef __cplusplus
}
#endif

#endif
