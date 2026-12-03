#ifndef ZDASLANG_BRIDGE_V6_H
#define ZDASLANG_BRIDGE_V6_H
#include "bridge_v3.h"
/* V6 is a strictly separate signed scalar I32(I32,I32) snapshot, not V3
 * signed loop index reuse. Arithmetic wraps at 32 bits per pinned Daslang.
 * CONST_I32 immediate is low32 two's-complement bit pattern; no sign-expanded
 * u64 encoding. Signed comparisons and terminal lazy IF_I32 use the same
 * disjoint region layout as V2. Unsupported division/modulo/traps/casts/effects. */
enum {
    ZDAS_BRIDGE_V6 = 6,
    ZDAS_OP_CMP_SLT = 13,
    ZDAS_OP_CMP_SLE = 14,
    ZDAS_OP_CMP_SGT = 15,
    ZDAS_OP_CMP_SGE = 16,
    ZDAS_OP_CONST_I32 = 17,
    ZDAS_OP_IF_I32 = 18
};
typedef zdas_function_v1 zdas_function_v6;
#endif
