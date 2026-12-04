#ifndef ZDASLANG_BRIDGE_V7_H
#define ZDASLANG_BRIDGE_V7_H
#include "bridge_v6.h"
/* F32(F32,F32), low32 raw binary32 constants, separate FP opcodes,
 * ordered compares except unordered not-equal. V2 lazy region layout. */
enum {
    ZDAS_BRIDGE_V7 = 7,
    ZDAS_TYPE_F32 = 4,
    ZDAS_OP_CONST_F32 = 19,
    ZDAS_OP_FADD = 20, ZDAS_OP_FSUB = 21, ZDAS_OP_FMUL = 22,
    ZDAS_OP_FCMP_OEQ = 23, ZDAS_OP_FCMP_UNE = 24,
    ZDAS_OP_FCMP_OLT = 25, ZDAS_OP_FCMP_OLE = 26,
    ZDAS_OP_FCMP_OGT = 27, ZDAS_OP_FCMP_OGE = 28,
    ZDAS_OP_IF_F32 = 29
};
typedef zdas_function_v1 zdas_function_v7;
#endif
