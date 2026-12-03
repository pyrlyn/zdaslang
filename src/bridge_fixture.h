#ifndef ZDASLANG_BRIDGE_FIXTURE_H
#define ZDASLANG_BRIDGE_FIXTURE_H
#include "bridge_v1.h"

/* Test producer only, not an upstream frontend adapter. */
enum { ZDAS_FIXTURE_ADD = 1, ZDAS_FIXTURE_AFFINE = 2 };
#ifdef __cplusplus
extern "C" {
#endif
int zdas_fixture_v1(uint32_t kind, zdas_function_v1 *out);
#ifdef __cplusplus
}
#endif

#endif
