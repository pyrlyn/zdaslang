#ifndef ZDASLANG_BRIDGE_V9_H
#define ZDASLANG_BRIDGE_V9_H
#include "bridge_v8.h"
/* I32(I32,I32) like V6, plus the integer operations with their own stock rules:
 * division and modulo that may raise, masked shifts and I32/U32 casts. The record
 * keeps V1's physical layout. Body values are I32 or U32; DIV, MOD, SHL and SHR
 * follow the type of their node, so an I32 SHR is arithmetic and a U32 SHR logical.
 * CAST changes I32 to U32 or back with the same 32 bits: lhs = operand, rhs = 0.
 * Constants are low32 bits. Regions and the terminal IF_I32 are those of V6.
 *
 * Nodes are in stock evaluation order (left operand, right operand, operation),
 * so the first node that raises is the one the interpreter reports.
 *
 * The native entry is uint64_t(int64_t,int64_t) with sign-extended arguments:
 *   success: high32 = 0, low32 = result bits
 *   raise:   high32 = node << ZDAS_RAISE_NODE_SHIFT | kind, low32 = 0 */
enum {
    ZDAS_BRIDGE_V9 = 9,
    ZDAS_OP_DIV = 32,
    ZDAS_OP_MOD = 33,
    ZDAS_OP_SHL = 34,
    ZDAS_OP_SHR = 35,
    ZDAS_OP_CAST = 36
};
enum {
    ZDAS_RAISE_NONE = 0,
    ZDAS_RAISE_DIV_ZERO = 1,     /* "division by zero" */
    ZDAS_RAISE_DIV_OVERFLOW = 2, /* "division overflow": INT32_MIN / -1 */
    ZDAS_RAISE_MOD_ZERO = 3,     /* "division by zero in modulo" */
    ZDAS_RAISE_NODE_SHIFT = 2
};
typedef zdas_function_v1 zdas_function_v9;
#endif
