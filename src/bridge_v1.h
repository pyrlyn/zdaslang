#ifndef ZDASLANG_BRIDGE_V1_H
#define ZDASLANG_BRIDGE_V1_H

#include <stdint.h>

/* Process-local, versioned handoff. This is not a persistent file format.
 * The producer keeps the header and arrays readable until ingestion returns;
 * the Zig consumer copies them. No upstream C++ pointer crosses the boundary.
 * Pointer validity/lifetime must be guaranteed by the trusted adapter. */
enum {
    ZDAS_BRIDGE_V1 = 1,
    ZDAS_TYPE_U32 = 1,
    ZDAS_OP_PARAM = 1,
    ZDAS_OP_CONST_U32 = 2,
    ZDAS_OP_ADD_WRAP = 3,
    ZDAS_OP_SUB_WRAP = 4,
    ZDAS_OP_MUL_WRAP = 5,
    ZDAS_MAX_PARAMS_V1 = 8,
    ZDAS_MAX_NODES_V1 = 1024
};

/* Nodes are topological: binary operand IDs must precede this node.
 * PARAM: lhs = parameter index, rhs = immediate = 0.
 * CONST_U32: immediate <= UINT32_MAX, lhs = rhs = 0.
 * Binary nodes: lhs/rhs = prior node IDs, immediate = 0.
 * line/column are optional producer source coordinates (0 = unavailable).
 * V1 is intentionally restricted to pure scalar U32 by-value expressions. */
typedef struct zdas_expr_v1 {
    uint32_t op;
    uint32_t type_tag;
    uint32_t lhs;
    uint32_t rhs;
    uint32_t line;
    uint32_t column;
    uint64_t immediate;
} zdas_expr_v1;

typedef struct zdas_function_v1 {
    uint32_t abi_version;
    uint32_t struct_size;
    uint32_t result_type;
    uint32_t parameter_count;
    uint32_t node_count;
    uint32_t return_node;
    uint32_t flags;          /* must be zero in V1 */
    uint32_t reserved;       /* must be zero in V1 */
    uint64_t function_id;    /* opaque producer identity; not a symbol/cache key */
    const uint32_t *parameter_types;
    const zdas_expr_v1 *nodes;
} zdas_function_v1;

#endif
