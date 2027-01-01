#ifndef ZDASLANG_BRIDGE_V10_H
#define ZDASLANG_BRIDGE_V10_H
#include "bridge_v9.h"
/* V9 with conditionals anywhere a value is allowed: in an arm, in an operand, in a
 * condition and as a chain of early returns. Types, operations, the physical layout,
 * the native entry and the packed raise status are those of V9.
 *
 * IF_I32 and IF_U32 are values of their node type: lhs = comparison, rhs = true value,
 * immediate = false value. Only the chosen arm runs.
 *
 * The record is one expression tree in canonical postorder: every node is used once,
 * the last operand of a node is the node before it, and each earlier operand ends where
 * the next one starts. The regions of every conditional follow from that order, which is
 * also the stock evaluation order. Direct calls are not part of this version. */
enum { ZDAS_BRIDGE_V10 = 10 };
typedef zdas_function_v1 zdas_function_v10;
#endif
