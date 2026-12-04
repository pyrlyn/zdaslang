#ifndef ZDASLANG_BRIDGE_MANAGED_V5_H
#define ZDASLANG_BRIDGE_MANAGED_V5_H
#include <stdint.h>
#include <stddef.h>

/* Opt-in proof ABI. Pointer-free fixed-size target-local records; exact
 * separate analyzed-source gate, not the normal Context JIT/heap.
 * Inputs scalar 0,1 are U32, all scalar definitions are single assignment.
 * Owner/alias/scalar namespaces are distinct; owner & alias slots never reuse.
 * No arbitrary calls, branches, pointer escapes/assignment or global GC replacement. */
enum {
    ZDAS_MANAGED_V5 = 5,
    ZDAS_MANAGED_U32_PAIR = 1,
    ZDAS_MANAGED_POD_U32 = 1,
    ZDAS_MANAGED_MAX_RECORDS = 32,
    ZDAS_MANAGED_ALLOC = 1,       /* dst owner, lhs scalar */
    ZDAS_MANAGED_BORROW = 2,      /* dst alias, lhs owner */
    ZDAS_MANAGED_LOAD_OWNER = 3,  /* dst scalar, lhs owner */
    ZDAS_MANAGED_LOAD_ALIAS = 4,  /* dst scalar, lhs alias */
    ZDAS_MANAGED_CONST_U32 = 5,   /* dst scalar, lhs immediate */
    ZDAS_MANAGED_ADD_WRAP = 6,    /* dst scalar, lhs/rhs scalar */
    ZDAS_MANAGED_STORE = 7,       /* dst owner, lhs scalar */
    ZDAS_MANAGED_END_BORROW = 8,  /* dst alias */
    ZDAS_MANAGED_DROP = 9,        /* dst owner */
    ZDAS_MANAGED_ASSERT_NULL = 10,/* dst owner, already dropped */
    ZDAS_MANAGED_RETURN = 11      /* lhs scalar, all lifetimes ended */
};
typedef struct zdas_managed_record_v5 {
    uint32_t opcode, dst, lhs, rhs;
} zdas_managed_record_v5;
typedef struct zdas_managed_v5 {
    uint32_t abi_version, struct_size, signature, object_kind;
    uint32_t count, flags;
    uint64_t function_id;
    zdas_managed_record_v5 records[ZDAS_MANAGED_MAX_RECORDS];
} zdas_managed_v5;
#if defined(__cplusplus)
#define ZDAS_V5_ASSERT static_assert
#else
#define ZDAS_V5_ASSERT _Static_assert
#endif
ZDAS_V5_ASSERT(sizeof(zdas_managed_record_v5) == 16, "V5 record ABI");
ZDAS_V5_ASSERT(offsetof(zdas_managed_v5, function_id) == 24, "V5 identity ABI");
ZDAS_V5_ASSERT(offsetof(zdas_managed_v5, records) == 32, "V5 records ABI");
ZDAS_V5_ASSERT(sizeof(zdas_managed_v5) == 544, "V5 header ABI");
#undef ZDAS_V5_ASSERT
#endif
