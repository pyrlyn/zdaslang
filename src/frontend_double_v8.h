#ifndef ZDASLANG_FRONTEND_DOUBLE_V8_H
#define ZDASLANG_FRONTEND_DOUBLE_V8_H
#include "frontend_probe_v1.h"
#include "bridge_v8.h"
enum { ZDAS_DOUBLE_CASES_V8 = 256 };
typedef struct zdas_eval_pair_f64_v8 { uint64_t a_bits, b_bits, result_bits; } zdas_eval_pair_f64_v8;
typedef int (*zdas_double_consumer_v8)(void*,const char*,const zdas_function_v8*,const zdas_eval_pair_f64_v8*,uint32_t);
#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_double_probe_v8(const char*,const char*,const char*const*,uint32_t,
    zdas_double_consumer_v8,void*,char*,size_t);
#ifdef __cplusplus
}
#endif
#endif
