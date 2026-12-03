#ifndef ZDASLANG_FRONTEND_FLOAT_V7_H
#define ZDASLANG_FRONTEND_FLOAT_V7_H
#include "frontend_probe_v1.h"
#include "bridge_v7.h"
enum { ZDAS_FLOAT_CASES_V7 = 256 };
typedef struct zdas_eval_pair_f32_v7 { uint32_t a_bits, b_bits, result_bits; } zdas_eval_pair_f32_v7;
typedef int (*zdas_float_consumer_v7)(void*, const char*, const zdas_function_v7*, const zdas_eval_pair_f32_v7*, uint32_t);
#ifdef __cplusplus
extern "C" {
#endif
int zdas_frontend_float_probe_v7(const char*,const char*,const char*const*,uint32_t,
    zdas_float_consumer_v7,void*,char*,size_t);
#ifdef __cplusplus
}
#endif
#endif
