#ifndef ZDAS_FRONTEND_MANAGED_EXEC_V5_H
#define ZDAS_FRONTEND_MANAGED_EXEC_V5_H
#include "frontend_probe_v1.h"
#include "bridge_managed_v5.h"
/* Separate explicit diagnostic execution lane; not general JIT Context
 * dispatch. No heap/object pointers cross this boundary. Callback must
 * copy and verify raw snapshot before any allocation, clean up and return
 * normally with value/status; never throw/longjmp through its frame.
 * fault 1 requests only the test-process first allocation failure. */
enum {
    ZDAS_MANAGED_EXEC_OK=0, ZDAS_MANAGED_EXEC_REFUSED=1,
    ZDAS_MANAGED_EXEC_OOM=2, ZDAS_MANAGED_EXEC_INTERNAL=4
};
typedef uint32_t (*zdas_managed_exec_consumer_v5)(void*,const zdas_managed_v5*,uint64_t,
    uint32_t,uint32_t,uint32_t,uint32_t*);
typedef struct zdas_managed_exec_summary_v5 {
    uint32_t stock_cases, managed_cases, stock_oom, managed_oom;
    uint32_t returned_before_throw, retry_cases;
    uint64_t stock_allocations, stock_frees, stock_requested, stock_deleted;
} zdas_managed_exec_summary_v5;
#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_managed_execute_probe_v5(const char*,const char*,uint32_t,
    zdas_managed_exec_consumer_v5,void*,zdas_managed_exec_summary_v5*,char*,size_t);
#ifdef __cplusplus
}
#endif
#endif
