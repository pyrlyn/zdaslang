---
title: Modules
tags:
  - zdaslang
  - module
---

# Modules

How the source tree is organized and how the parts connect. Design reasoning and the upstream
interfaces are in [[ARCHITECTURE]]; this note describes the code as it is.

## How the pieces fit

```mermaid
flowchart LR
    src[".das source"] --> up["Pinned upstream Daslang<br/>parse, infer, simulate"]
    up --> adapter["C++ adapter<br/>frontend/upstream_bridge.cpp"]
    adapter -- "versioned typed records (C ABI)" --> bridge["Zig bridge<br/>validate and copy"]
    bridge --> lower["lowering.zig<br/>LLVM IR"]
    bridge --> zjit["zjit_provider.zig<br/>ZJIT IR"]
    lower --> orc["LLVM ORC LLJIT<br/>or object file"]
    zjit --> native["ZJIT executable mapping"]
    orc -- "entry address" --> adapter
    native -- "entry address" --> adapter
    adapter --> ctx["Upstream Context<br/>install, run main, restore"]
    up -- "interpreter results" --> check["Probe comparison"]
    orc --> check
    native --> check
```

The adapter is the only code that touches upstream C++ types. It compiles a script with the
upstream compiler, selects exported functions, refuses anything outside the supported shapes and
hands each accepted function to a Zig callback as a borrowed record. Zig validates and copies
the record before using it, generates native code with the selected provider and returns an
entry address. For Context dispatch the adapter installs that address in the upstream `Context`,
runs the interpreted `main`, restores the original nodes and destroys the `Context` before Zig
releases the native mappings.

## C ABI headers (`src/*.h`)

The record formats and adapter entry points. [bridge_c.h](../src/bridge_c.h) is the umbrella
header that the build translates into the Zig module `bridge_c`.

| Header | Defines |
| --- | --- |
| [bridge_v1.h](../src/bridge_v1.h) | V1 function and expression records, see [[BRIDGE_V1]] |
| [bridge_v2.h](../src/bridge_v2.h) | V2 conditional, same physical layout as V1, see [[BRIDGE_V2]] |
| [bridge_v3.h](../src/bridge_v3.h) | V3 structured range loop, see [[BRIDGE_V3]] |
| [bridge_v6.h](../src/bridge_v6.h) | V6 signed `I32(I32,I32)`, see [[BRIDGE_V6]] |
| [bridge_v7.h](../src/bridge_v7.h) | V7 `F32(F32,F32)`, see [[BRIDGE_V7]] |
| [bridge_v8.h](../src/bridge_v8.h) | V8 `F64(F64,F64)`, see [[BRIDGE_V8]] |
| [bridge_v9.h](../src/bridge_v9.h) | V9 integer division, modulo, shifts and casts, packed native result, see [[BRIDGE_V9]] |
| [bridge_v10.h](../src/bridge_v10.h) | V10 nested conditionals over the V9 operations, see [[BRIDGE_V10]] |
| [bridge_managed_v5.h](../src/bridge_managed_v5.h) | V5 managed records, see [[MANAGED_EXECUTOR_V5]] |
| [frontend_probe_v1.h](../src/frontend_probe_v1.h), [frontend_probe_v3.h](../src/frontend_probe_v3.h) | Source probe entry points and status codes |
| [frontend_dispatch_v4.h](../src/frontend_dispatch_v4.h) | Context dispatch units, entries, summary and `zdas_frontend_run_v4`, see [[CONTEXT_DISPATCH]] |
| [frontend_signed_v6.h](../src/frontend_signed_v6.h), [frontend_float_v7.h](../src/frontend_float_v7.h), [frontend_double_v8.h](../src/frontend_double_v8.h), [frontend_integer_v9.h](../src/frontend_integer_v9.h) | Signed, floating-point and V9/V10 integer probe entry points |
| [frontend_managed_exec_v5.h](../src/frontend_managed_exec_v5.h) | Managed execution probe entry point |
| [bridge_fixture.h](../src/bridge_fixture.h) | Synthetic test producer, not an upstream adapter |
| [llvm_c.h](../src/llvm_c.h) | The LLVM-C headers translated into the Zig module `llvm_c` |

## Frontend adapter (`frontend/`)

[upstream_bridge.cpp](../frontend/upstream_bridge.cpp) implements every `zdas_frontend_*` entry
point. It is built as the shared library `zdaslang_frontend` by one of two CMake projects, both
of which check that the upstream checkout is at the pinned commit with no tracked changes:

- [frontend/CMakeLists.txt](../frontend/CMakeLists.txt) builds the upstream sources through
  `add_subdirectory` with optional upstream features disabled, and links `libDaScript`. Used by
  [scripts/frontend_probe.sh](../scripts/frontend_probe.sh) in a Debug configuration.
- [frontend/prebuilt_release/CMakeLists.txt](../frontend/prebuilt_release/CMakeLists.txt) is
  Release only and links prebuilt upstream libraries from an existing stock build: the dynamic
  libraries by default, or the static core, runtime and URI libraries with
  `-DZDAS_STATIC_CONTEXT_DISPATCH=ON`, which also enables Context dispatch. Used by
  [scripts/ci_release.sh](../scripts/ci_release.sh).

Both write the library to `bridge-lib/` under the CMake build directory; that directory is what
`-Dfrontend-library-dir` expects.

## Zig bridge and lowering (`src/`)

| File | Purpose |
| --- | --- |
| [bridge.zig](../src/bridge.zig) | Validates a raw record and copies it into an owned `Function`. Entry points `ingest`, `ingestVersioned`, `ingestSigned`, `ingestFloat`, `ingestDouble`. Holds the bridge unit tests. |
| [bridge_integer.zig](../src/bridge_integer.zig) | `ingest` for the V9 and V10 integer records and `Function.unpack` for the packed native result. |
| [bridge_loop.zig](../src/bridge_loop.zig) | `ingest` for the V3 loop record; reuses the expression validator for the loop body. |
| [bridge_managed.zig](../src/bridge_managed.zig) | Allocation-free verifier for V5 managed records (`verify`); no frontend or collector dependency. |
| [lowering.zig](../src/lowering.zig) | `addFunction`, `addInteger` and `addLoop` turn an owned snapshot into an LLVM function through LLVM-C. A conditional becomes real branches, a loop becomes header, body and exit blocks with phis. |
| [zjit_provider.zig](../src/zjit_provider.zig) | Optional ZJIT provider: `compilePair`, `compileSignedPair`, `compileFloatPair`, `compileIntegerPair`, `compileLoop`, `compileLoopWithPolicy`. Integer entries use an `i64(i64,i64)` ABI. |
| [managed_store.zig](../src/managed_store.zig), [managed_executor.zig](../src/managed_executor.zig) | Private bounded reference-counted store on ZGC and the V5 record executor. Used only by the opt-in managed probes. |
| [zgc_runtime_hooks.c](../src/zgc_runtime_hooks.c) | Runtime hooks the `gc-rc` archive expects, with leak-check counters. |
| [managed_fault_darwin.c](../src/managed_fault_darwin.c) | Test-only allocator interposer that refuses one armed allocation. |

## Executables

Built by [build.zig](../build.zig); see [[Build#Build options]] for the options that enable each.

| Binary | Root source | Purpose |
| --- | --- | --- |
| `zdaslang-probe` | [probe.zig](../src/probe.zig) | Synthetic records to LLVM ORC and an object file; needs no upstream. See [[PROBE]]. |
| `zdaslang-zjit-probe` | [zjit_probe.zig](../src/zjit_probe.zig) | Synthetic records through ZJIT; does not import LLVM. |
| `zdaslang-frontend-probe` | [frontend_probe.zig](../src/frontend_probe.zig) | Real source V1/V2 functions and stock memory lifetime modes against the interpreter. See [[FRONTEND_PROBE]]. |
| `zdaslang-loop-probe` | [loop_probe.zig](../src/loop_probe.zig) | V3 loops against the interpreter. |
| `zdaslang-signed-probe` | [signed_probe.zig](../src/signed_probe.zig) | V6 signed functions against the interpreter. |
| `zdaslang-integer-probe` | [integer_probe.zig](../src/integer_probe.zig) | V9 and V10 results, errors and error positions against the interpreter. |
| `zdaslang-float-probe`, `zdaslang-double-probe` | [float_probe.zig](../src/float_probe.zig) | V7 and V8; one source file built twice with a `double` build option. |
| `zdaslang-float-provider-probe` | [float_provider_probe.zig](../src/float_provider_probe.zig) | Hand-written F32 IR feasibility check for both providers. See [[FLOAT_SEMANTICS]]. |
| `zdaslang-dispatch-probe` | [dispatch_probe.zig](../src/dispatch_probe.zig) | Context install, invoke and restore gates. |
| `zdaslang` | [runner.zig](../src/runner.zig) | The `run` command; calls `runCli` in `dispatch_probe.zig`. See [[Usage]]. |
| `zdaslang-loop-bench-llvm`, `zdaslang-loop-bench-zjit` | [loop_bench.zig](../src/loop_bench.zig) | Release benchmark hosts for the two V3 kernels; the LLVM host can also emit an object file. |
| `zdaslang-context-bench-llvm`, `zdaslang-context-bench-zjit` | [context_bench.zig](../src/context_bench.zig) | Release timing with kernels installed in a stock Context. |
| `zdaslang-zgc-managed-probe` | [zgc_probe.zig](../src/zgc_probe.zig) | Isolated managed U32 reference-counting proof. |
| `zdaslang-managed-executor-probe` | [managed_executor_probe.zig](../src/managed_executor_probe.zig) | V5 managed source proof; macOS only. |

[managed_verify_probe.zig](../src/managed_verify_probe.zig) is not a `build.zig` target:
`scripts/ci_release.sh` builds it directly with `zig build-lib` as a dynamic library for the
Python managed source proof.

## Fixtures (`fixtures/`)

Daslang sources the probes compile. Accepted shapes and their refused counterparts come in
pairs, for example `signed_scalar.das` and `signed_refused.das`, `float_semantics.das` and
`float_refused.das`. `runner_mixed.das` is the fixture for the `zdaslang run` tests.

## Scripts (`scripts/`)

| Script | Purpose |
| --- | --- |
| [probe.sh](../scripts/probe.sh) | Synthetic toolchain probe, no upstream needed |
| [frontend_probe.sh](../scripts/frontend_probe.sh) | Debug adapter build plus the real-source probes |
| [ci_release.sh](../scripts/ci_release.sh) | The full Release gate that CI runs, see [[CI]] |
| `runner_probe.py`, `runner_build_failure.py` | Functional tests for the `zdaslang` runner and its C ABI |
| `signed_context_probe.py`, `float_context_probe.py`, `double_context_probe.py`, `integer_context_probe.py` | Context dispatch checks through the runner for V6, V7, V8, V9 and V10 |
| `float_semantics_oracle.py`, `double_semantics_oracle.py` | Independent floating-point oracles |
| `managed_source_proof.py`, `managed_execution_probe.py`, `managed_stock_limit.py`, `managed_inventory.py` | Managed V5 source proofs and diagnostics |

## Benchmarks (`benchmarks/`)

[CMakeLists.txt](../benchmarks/CMakeLists.txt) builds the stock upstream Release tool and
libraries from the pinned checkout with the upstream LLVM path enabled. The Python drivers
(`stock_tiers.py`, `own_vs_stock.py`, `context_vs_stock.py`, `aot_vs_stock.py`,
`zjit_mask_policy.py`) run and validate the comparisons described in [[STOCK_BENCHMARK]],
[[OWN_RELEASE_BENCHMARK]], [[CONTEXT_RELEASE_BENCHMARK]], [[AOT_PURE_FEASIBILITY]] and
[[ZJIT_MASK_POLICY]]. The `test_*.py` files are unit tests for the output parsers and validators
and need no upstream build. `scalar_branch*.das` are the benchmark workloads.
