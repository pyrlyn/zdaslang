#ifndef ZDASLANG_BRIDGE_V3_H
#define ZDASLANG_BRIDGE_V3_H
#include "bridge_v2.h"

/* Versioned structured CFG: one signed [0,n) range loop, seed U32, n I32,
 * result U32. The header defines carried I32 induction and U32 accumulator
 * block parameters; entry initializes (0,seed), header tests i < n signed,
 * body updates acc, latch advances i, and exit returns current acc. A pure
 * conditional body has separate true/false regions and U32 join argument.
 * The body is a nested V1/V2 record whose *virtual* U32 parameters are
 * (current acc, uint(current i)), not the public ABI or arbitrary conversions.
 * The producer must prove exact analyzed variable identity/range/cast/write.
 * The consumer validates all tags, block count, body region/operands, flags.
 * No arbitrary CFG, signed arithmetic, alias, memory, call or trap semantics. */
enum {
    ZDAS_BRIDGE_V3 = 3,
    ZDAS_TYPE_I32 = 3,
    ZDAS_LOOP_RANGE_I32_ACC_U32 = 1,
    ZDAS_LOOP_SCALAR_BLOCKS = 4,
    ZDAS_LOOP_BRANCH_BLOCKS = 7
};
typedef struct zdas_loop_v3 {
    uint32_t abi_version;
    uint32_t struct_size;
    uint32_t loop_kind;
    uint32_t result_type;
    uint32_t seed_type;
    uint32_t bound_type;
    uint32_t index_type;
    uint32_t accumulator_type;
    uint32_t block_count;
    uint32_t flags;
    uint64_t function_id;
    zdas_function_v1 body;
} zdas_loop_v3;
#endif
