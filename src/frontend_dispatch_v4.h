#ifndef ZDASLANG_FRONTEND_DISPATCH_V4_H
#define ZDASLANG_FRONTEND_DISPATCH_V4_H
#include "frontend_probe_v3.h"

/* Functional Context dispatch experiment, distinct from a persistent runtime.
 * No C++ vector ABI or Context pointer crosses into Zig. Entry addresses are
 * process-local, owned by the consumer and must remain valid until the probe
 * returns (after restoring/destroying its private Context). One invocation on
 * one thread, no context clone/concurrency/unwind/aggregate support. */
enum {
    ZDAS_DISPATCH_V4 = 4,
    ZDAS_DISPATCH_PAIR = 1,
    ZDAS_DISPATCH_LOOP = 2,
    ZDAS_DISPATCH_SIGNED_PAIR = 3,
    ZDAS_DISPATCH_FLOAT_PAIR = 4,
    ZDAS_DISPATCH_DOUBLE_PAIR = 5,
    ZDAS_DISPATCH_INTEGER_PAIR = 6,
    ZDAS_DISPATCH_STRICT = 0,
    ZDAS_DISPATCH_HYBRID = 1,
    ZDAS_NATIVE_PAIR_U32 = 1,
    ZDAS_NATIVE_LOOP_I32 = 2,
    ZDAS_NATIVE_WIDE_I64 = 3,
    ZDAS_NATIVE_PAIR_I32 = 4,
    ZDAS_NATIVE_PAIR_F32 = 5,
    ZDAS_NATIVE_PAIR_F64 = 6,
    ZDAS_NATIVE_PACKED_I64 = 7 /* packed result or raise status, see bridge_v9.h */
};
typedef struct zdas_dispatch_unit_v4 {
    uint32_t abi_version;
    uint32_t struct_size;
    uint32_t signature;
    uint32_t reserved;
    uint64_t function_id;
    const zdas_function_v1 *scalar;
    const zdas_loop_v3 *loop;
} zdas_dispatch_unit_v4;
typedef struct zdas_dispatch_entry_v4 {
    uint32_t abi_version;
    uint32_t entry_abi;
    uintptr_t address;
} zdas_dispatch_entry_v4;
typedef struct zdas_dispatch_summary_v4 {
    uint32_t requested;
    uint32_t eligible;
    uint32_t fallback;
    uint32_t build_calls;
    uint32_t installed;
    uint32_t native_eval_checks;
    uint32_t native_invoke_checks;
    uint32_t fallback_checks;
    uint32_t cmres_checks;
    uint32_t caller_checks;
    uint32_t wrapper_calls;
    uint32_t restored;
    uint32_t restored_checks;
} zdas_dispatch_summary_v4;
/* Separate timing lane: no interpreter oracle in measured process. Both
 * source wrappers remain interpreted; selected kernels install and restore. */
typedef struct zdas_dispatch_times_v4 {
    uint64_t initialize_ns, frontend_ns, export_ns, simulate_ns;
    uint64_t provider_ns, install_ns, caller_ns, restore_ns, shutdown_ns;
} zdas_dispatch_times_v4;
typedef int (*zdas_dispatch_builder_v4)(void *user, const char *name,
    const zdas_dispatch_unit_v4 *unit, zdas_dispatch_entry_v4 *entry);
#ifdef __cplusplus
extern "C" {
#endif
/* Provided by the pinned static functional adapter only: stock instrumentation
 * helpers are not exported by the current prebuilt Release shared libraries. */
int zdas_frontend_dispatch_probe_v4(const char *das_root, const char *script_path,
    uint32_t signature, uint32_t policy, const char *const *names, uint32_t name_count,
    zdas_dispatch_builder_v4 build, void *user, zdas_dispatch_summary_v4 *summary,
    char *diagnostic, size_t diagnostic_size);
int zdas_frontend_dispatch_bench_v4(const char *das_root, const char *script_path,
    zdas_dispatch_builder_v4 build, void *user, zdas_dispatch_summary_v4 *summary,
    zdas_dispatch_times_v4 *times, char *diagnostic, size_t diagnostic_size);

/* Experimental trusted-source runner. Explicit named exports only, mixed
 * eligible pair/loop ABI; main remains stock interpreted. No test oracle.
 * caller_checks is 1 iff main completed successfully. Export-level
 * fallback is explicit and only permitted for a pure supported scalar ABI;
 * build failure never falls back. Native mappings outlive this call. */
int zdas_frontend_run_v4(const char *das_root, const char *script_path,
    uint32_t policy, const char *const *names, uint32_t name_count,
    zdas_dispatch_builder_v4 build, void *user, zdas_dispatch_summary_v4 *summary,
    char *diagnostic, size_t diagnostic_size);

#ifdef __cplusplus
}
#endif
#endif
