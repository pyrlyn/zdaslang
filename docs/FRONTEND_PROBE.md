---
title: "First actual Daslang source JIT slice"
tags:
  - zdaslang
  - research
---

# First actual Daslang source JIT slice

**Verified 2026-12-03 on arm64 macOS 27.0.1, AppleClang 21.0.0, CMake 3.31.12, Ninja 1.13.2, Zig 0.17.1, LLVM development library 22.1.8.** Upstream DaScript pin `354993026c249ba1c13dd4393b54e34681777951` (Daslang 0.6.6). Source was fetched as an isolated shallow checkout; `.gitmodules` is empty at the pin and generated Flex/Bison sources are tracked. No upstream tracked code was changed, no dependency installer or full SDK build ran.

## Reproduction

Use a fresh, disposable upstream checkout because its CMake emits static libraries into the source checkout's `lib/`. Do not point this at a working upstream repository with existing builds. Check the pin and tracked clean state.

```sh
pin=354993026c249ba1c13dd4393b54e34681777951
# Fetch source only, explicitly into a new scratch directory if not already present:
git init /new/isolated/upstream
git -C /new/isolated/upstream fetch --depth=1 --no-tags https://github.com/GaijinEntertainment/daScript.git "$pin"
git -C /new/isolated/upstream switch --detach FETCH_HEAD
scripts/frontend_probe.sh /new/isolated/upstream /path/to/llvm-config /new/output-dir
```

The script is a documented composition of the actual successful configure/build/test/run commands. It builds only `zdaslang_frontend` via `frontend/CMakeLists.txt`, with stock interpreter/compiler runtime (`libDaScript`, `libDaScript_runtime`, `libUriParser`), no upstream LLVM/tool executables or optional SDK dependency downloads; tracked parser outputs are used. Debug `-O0 -g0`, two low-priority build jobs in the actual run, make this a **functional** baseline, not a release performance comparison. Ninja completed the approximately 196-step graph. The subsequent Zig build/test used its existing isolated scratch cache and a single job; it links the C++ adapter dylib via `-Dfrontend-library-dir`. `libzdaslang_frontend.dylib` was about 78 MiB, the isolated build directory about 213 MiB, upstream including static libraries about 579 MiB. These are observations only, not runtime/AOT size claims.

## Tested data path

1. `zdas_frontend_probe_v1` initializes the upstream builtins and sets the root explicitly. `compileDaScript` parses, expands and semantically analyzes the actual source. A failed program returns a diagnostic and cannot reach the native consumer.
2. Select a unique exported function from the entry module, check its exact by-value `Type::tUInt` signature, size/alignment, result/argument identity and lack of observable effects/panic capability. Only one return in an ordinary block, scalar constants, verified parameter reads and whitelisted resolved arithmetic are supported. `ExprVar` reads must identify a real declared parameter; explicit `ExprRef2Value` can only read that parameter, and the optimized `r2v` flag is recognized. No pointer interpretation or C++ AST layout crosses to Zig.
3. The canonical operator gate checks the resolved `ExprCallFunc::func`, the actual builtin module `Module::require("$")`, policy-based/non-interop/pure flags, two U32 argument types and U32 result, and the exact `getAotBasicName()` (`Add`, `Sub`, `Mul`) plus operator name. At the pin [module_builtin.cpp](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/builtin/module_builtin.cpp) registers `addFunctionNumericWithMod<uint32_t>`; [ast_policy_types.h](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast_policy_types.h) binds these to `Sim_Add/Sub/Mul`, and [sim_policy.h](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/sim_policy.h) implements the corresponding unsigned C++ arithmetic. Reject arbitrary overloads, assignments and unknown node classes. Export of **all** requested functions must succeed before native publication. Depth/node/count limits bound the small snapshot.
4. `simulateProgram` builds the stock `Context`. Select a unique `SimFunction`, verify its C++ signature using `verifyCall<uint32_t,uint32_t,uint32_t>`, require `code` and no AOT/JIT entry/flags, and run 52 inputs per function via `evalWithCatch` with upstream `vec4f` argument slots. Stock exceptions abort the probe. All interpreter cases are collected before the native callbacks.
5. A synchronous C ABI callback borrows the function snapshot and cases; Zig copies and revalidates the records (`bridge.zig`). The actual emitted body is derived from the exported typed AST, not hardcoded fixtures or source text. ORC loads verified LLVM IR and the native function is called for every case. Zig compares both stock result and native result with an independent unsigned wrap oracle, then releases ORC resources. The test keeps the compiled scalar callable in its **own** ORC instance; it is not yet installed as `SimFunction::jitFunction` in the upstream Context.
6. Upstream program and context are destroyed before `Module::Shutdown`. The probe ABI permits only one invocation per process with trusted local fixtures, and has explicit statuses and bounded diagnostic output. Not a reusable concurrent/dynamic-module host API yet; no arbitrary untrusted pointer or macro sandboxing claim.

## Actual result

```text
zdas_add_u32: 3 analyzed nodes, 52 interpreter/native comparisons (PASS)
zdas_affine_u32: 7 analyzed nodes, 52 interpreter/native comparisons (PASS)
frontend status 0: OK
frontend status 2: incompatible return type; uint const = string const
invalid: no native consumer called (PASS)
frontend status 3: unsupported exported signature/effects
unsupported: no native consumer called (PASS)
```

The affine source's repeated argument is represented twice in its actual analyzed tree, so 7 nodes rather than the synthetic DAG's 6 is expected. Positive parity is **104 independent interpreter/native/boundary checks**. The type-invalid script returns the upstream diagnostic; the semantically valid division fixture is rejected outside this V1 (may raise); neither native callback ran. Separate process runs isolate upstream global initialization/shutdown.

Regression: `zig build test` 7/7, synthetic C producer ORC and emitted/linked AOT probe each pass the existing 104 wrap checks. No actual-source AOT yet; no optimized upstream CLI, full language suite, runtime wrapper integration, multi-module/interop/debug parity, or other platform test. No claim of superiority over stock JIT/AOT; comparable release baselines are still needed before deciding AOT investment. Next high-value slice is runtime-compatible native dispatch for a real function and strict/hybrid accounting, then measured upstream stock tiers.

Follow-on: the [[ZJIT_PROVIDER|strict optional ZJIT provider]] also uses the identical genuine snapshots and matches all 104 stock interpreter cases; the [[ZGC_CONTRACT|stock memory-lifetime oracle]] exercises both heap policies while native providers continue to refuse unsupported effects. Core scalar/adapter evidence above remains valid.

Follow-on: [[BRIDGE_V2|V2 typed conditionals]] adds six real branch functions, 312 additional comparisons per provider and fail-closed nested/effect gates; 12 ABI tests now pass. [[STOCK_BENCHMARK|Stock Release benchmark]] separately records upstream CLI tiers; this functional adapter is still Debug and not comparable to that benchmark.
