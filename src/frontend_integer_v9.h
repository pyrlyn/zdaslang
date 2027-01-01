#ifndef ZDASLANG_FRONTEND_INTEGER_V9_H
#define ZDASLANG_FRONTEND_INTEGER_V9_H
#include "frontend_probe_v1.h"
#include "bridge_v10.h"
enum { ZDAS_INTEGER_CASES_V9 = 100 };
/* The probe also exports V10 records: V9 operations with nested conditionals.
 * One stock interpreter outcome: a result, or the raise kind with the source
 * position the interpreter reported (result = 0). */
typedef struct zdas_eval_pair_i32_v9 {
    int32_t a, b, result;
    uint32_t raise, line, column;
} zdas_eval_pair_i32_v9;
typedef int (*zdas_integer_consumer_v9)(void *user, const char *name,
    const zdas_function_v9 *function, const zdas_eval_pair_i32_v9 *cases, uint32_t count);
#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_integer_probe_v9(const char *root, const char *script, const char *const *names,
    uint32_t count, zdas_integer_consumer_v9 consume, void *user, char *diagnostic, size_t diagnostic_size);
#ifdef __cplusplus
}
#endif
#endif
