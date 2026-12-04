#include "bridge_fixture.h"
#include <stddef.h>

static const uint32_t u32_pair[] = {ZDAS_TYPE_U32, ZDAS_TYPE_U32};
#define EXPR(op, a, b, v) {op, ZDAS_TYPE_U32, a, b, 1, 1, v}

static const zdas_expr_v1 add_nodes[] = {
    EXPR(ZDAS_OP_PARAM, 0, 0, 0),
    EXPR(ZDAS_OP_PARAM, 1, 0, 0),
    EXPR(ZDAS_OP_ADD_WRAP, 0, 1, 0),
};

/* Pure synthetic record, equivalent to (a + b) * 3 - b (mod 2^32). */
static const zdas_expr_v1 affine_nodes[] = {
    EXPR(ZDAS_OP_PARAM, 0, 0, 0),
    EXPR(ZDAS_OP_PARAM, 1, 0, 0),
    EXPR(ZDAS_OP_ADD_WRAP, 0, 1, 0),
    EXPR(ZDAS_OP_CONST_U32, 0, 0, 3),
    EXPR(ZDAS_OP_MUL_WRAP, 2, 3, 0),
    EXPR(ZDAS_OP_SUB_WRAP, 4, 1, 0),
};

int zdas_fixture_v1(uint32_t kind, zdas_function_v1 *out) {
    if (!out) return 1;
    const zdas_expr_v1 *nodes = NULL;
    uint32_t count = 0;
    switch (kind) {
        case ZDAS_FIXTURE_ADD:
            nodes = add_nodes;
            count = (uint32_t)(sizeof(add_nodes) / sizeof(add_nodes[0]));
            break;
        case ZDAS_FIXTURE_AFFINE:
            nodes = affine_nodes;
            count = (uint32_t)(sizeof(affine_nodes) / sizeof(affine_nodes[0]));
            break;
        default: return 1;
    }
    *out = (zdas_function_v1){
        .abi_version = ZDAS_BRIDGE_V1,
        .struct_size = (uint32_t)sizeof(zdas_function_v1),
        .result_type = ZDAS_TYPE_U32,
        .parameter_count = 2,
        .node_count = count,
        .return_node = count - 1,
        .function_id = kind,
        .parameter_types = u32_pair,
        .nodes = nodes,
    };
    return 0;
}
