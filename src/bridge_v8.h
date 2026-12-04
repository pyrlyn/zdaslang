#ifndef ZDASLANG_BRIDGE_V8_H
#define ZDASLANG_BRIDGE_V8_H
#include "bridge_v7.h"
/* F64(F64,F64), full raw binary64 constants; V7 FP arithmetic and predicate
 * opcodes, distinct F64 type/constant/conditional and strict version gate. */
enum {
    ZDAS_BRIDGE_V8 = 8, ZDAS_TYPE_F64 = 5,
    ZDAS_OP_CONST_F64 = 30, ZDAS_OP_IF_F64 = 31
};
typedef zdas_function_v1 zdas_function_v8;
#endif
