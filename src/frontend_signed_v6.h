#ifndef ZDASLANG_FRONTEND_SIGNED_V6_H
#define ZDASLANG_FRONTEND_SIGNED_V6_H
#include "frontend_probe_v1.h"
#include "bridge_v6.h"
typedef struct zdas_eval_pair_i32_v6 { int32_t a, b, result; } zdas_eval_pair_i32_v6;
typedef int (*zdas_signed_consumer_v6)(void *user, const char *name,
    const zdas_function_v6 *function, const zdas_eval_pair_i32_v6 *cases, uint32_t count);
#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_signed_probe_v6(const char *root, const char *script, const char *const *names,
    uint32_t count, zdas_signed_consumer_v6 consume, void *user, char *diagnostic, size_t diagnostic_size);
#ifdef __cplusplus
}
#endif
#endif
