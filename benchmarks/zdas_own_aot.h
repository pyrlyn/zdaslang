#ifndef ZDAS_OWN_AOT_H
#define ZDAS_OWN_AOT_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Exact V3 lowering.addLoop C ABI for the pure object feasibility probe.
 * No Context, heap, error/exception transport or runtime services. */
uint32_t zdas_bench_scalar(uint32_t seed, int32_t n);
uint32_t zdas_bench_branch(uint32_t seed, int32_t n);
#ifdef __cplusplus
}
#endif
#endif
