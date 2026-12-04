#ifndef ZDASLANG_BRIDGE_V2_H
#define ZDASLANG_BRIDGE_V2_H
#include "bridge_v1.h"

/* V2 keeps V1's physical layout, but is accepted only at a version-aware
 * entrypoint. Public parameters/result remain U32. Internal BOOL is allowed
 * only as the result of a resolved comparison. The final node must be IF_U32.
 * lhs = condition root (BOOL), rhs = true root (U32), immediate = false root
 * (U32 node ID). Canonical contiguous regions: [0..lhs], [lhs+1..rhs],
 * [rhs+1..immediate], then the final IF node. Each region's data operands must
 * refer to earlier nodes within that region; no cross-region values. The
 * condition region ends in its single comparison; the branches are pure U32
 * arithmetic, not eager selects, effects, nested conditions or general CFG. */
enum {
    ZDAS_BRIDGE_V2 = 2,
    ZDAS_TYPE_BOOL = 2,
    ZDAS_OP_CMP_ULT = 6,
    ZDAS_OP_CMP_ULE = 7,
    ZDAS_OP_CMP_UGT = 8,
    ZDAS_OP_CMP_UGE = 9,
    ZDAS_OP_CMP_EQ = 10,
    ZDAS_OP_CMP_NE = 11,
    ZDAS_OP_IF_U32 = 12
};
typedef zdas_expr_v1 zdas_expr_v2;
typedef zdas_function_v1 zdas_function_v2;
#endif
