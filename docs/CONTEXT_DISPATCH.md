---
title: "V4 functional upstream Context-installed native dispatch"
tags:
  - zdaslang
  - spec
---

# V4 functional upstream Context-installed native dispatch

**Verified 2026-12-03 on arm64 macOS 27.0.1, Zig 0.17.1, LLVM 22.1.8, exact Daslang pin `354993026c249ba1c13dd4393b54e34681777951` and ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`.** One existing pinned Debug static frontend adapter translation unit and small Zig incremental builds only. This is the first *actual stock Context installation* proof, not a hot production JIT registry or Release performance measurement.

## Exact runtime ABI and installation mechanism

At the pin, [`JitFunction`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/misc/arraytype.h) is `vec4f (*)(Context*, vec4f* arguments, void* cmres)`. [`SimFunction`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/simulate.h) has mutually exclusive AOT/native JIT entry mirrors and the interpreter node. The stock [`das_instrument_jit` / `das_remove_jit`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/builtin/jit_runtime.cpp) create/restore a real `SimNode_Jit`, save the old node and AOT state, set/clear `jitFunction`, set/clear `jit`, and preserve other flags. `SimNode_Jit::eval` invokes the vector ABI with `Context.abiArg` and `abiCMRES`, setting `Context.result`. The stock C++ [`das_invoke_function`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/aot.h) tests the entry mirrors and otherwise calls normal `Context.callOrFastcall`. This implementation uses those stock helpers, not a guessed private SimNode layout or a fabricated native-dispatch flag.

`frontend_dispatch_v4.h` is a synchronous process-local probe contract. The adapter owns a private upstream `Program`, `Context` and SimFunctions. A callback borrows one validated V1/V2 scalar or V3 loop record, copies/decodes it in Zig, and returns a typed native entry address. No C++ AST/Context/vec4f pointer crosses into Zig. The C++ thunk is compiled with the same host compiler/profile as stock, one thunk for each of at most eight thread-local private slots:

- Check exact context and installed slot, convert vector arguments with upstream `cast<uint32_t>` or `cast<int32_t>`, then invoke explicit LLVM C ABI `U32(U32,U32)` / `U32(U32,I32)`, or the ZJIT provider's explicit `I64(I64,I64)` with proper zero/sign extension and canonical U32 result check.
- Return `cast<uint32_t>::from(result)`, leaving `CMRES` storage untouched. A non-null `cmres` can belong to an outer aggregate call, so it is not incorrectly rejected for a plain scalar. The actual SimFunction gate rejects `cmres`, `wide`, unsafe, builtin/pinvoke, existing AOT/JIT, malformed types or missing code. No aggregate result, mutable pointer, exception/unwind, closure, external call or arbitrary reference ABI is supported. Stock wrapper error paths use Context's error mechanism; no C++ exception/longjmp is intentionally passed across Zig.
- All requested exports and actual stock SimFunction signatures are checked before publication. Strict rejection has no provider callback/install; explicit hybrid permits an unsupported pure U32-pair fixture to remain genuinely interpreted. Provider build/ABI failure aborts the batch even in hybrid; there is no automatic provider fallback. Build all eligible native mappings before changing any function.
- The stock instrumented node and native-entry mirror remain live only within the private Context. Zig owns the ORC instances or ZJIT executable mappings until the synchronous C++ call returns. A C++ guard calls stock remove on every installed node before Context destruction (including early exit), verifies exact saved node/flags and null JIT/AOT entry, clears the slots. Then Zig releases native mappings; the actual ordinary stock interpreter runs again after restore before code release. Tested build-failure injection is before publication, not an injected failure inside stock installation.

Single process/invocation/thread/context only. No concurrent calls, cloned/shared SimFunction array, escaped Func, hot reload, cross-thread publication or cache lifetime support; the guard must not be reused for a general multi-context host yet. Stock interpreter semantics for unselected functions/effects remain upstream; only the narrow pure native subset is installed. Native code can execute only while mapping remains owned. JIT dispatch is functional, not an optimizing in-context codegen/ABI replacement for the whole language.

## Verified actual results

`fixtures/runtime_dispatch_scalar.das` contains real V1 add/affine, V2 branch, unsupported pure XOR and a source caller with no-inline functions. The C++ adapter captures stock `Context.evalWithCatch` boundary results before installation, then invokes the exact real Context functions through both the ordinary interpreter call rail and stock C++ invoke fastpath. It also calls the original interpreted caller, verifies native wrapper call counts, and separately tests a non-null 32-byte CMRES sentinel unchanged. Each installed native slot is later restored to its original interpreted code, and all ordinary stock calls match again.

Each provider (LLVM **and** ZJIT) observed:

```text
dispatch .../hybrid status 0: OK
requested=4 eligible=3 fallback=1 builds=3 installed=3 eval=156 invoke=156
fallback_checks=104 cmres=3 caller=52 wrapper_calls=471 restored=3 restored_checks=208
```

The 156+156 native checks are 52 cases ×3 selected functions on each stock rail. XOR stays on original node/flags and has no native mirror (52 eval +52 stock invoke calls). Interpreted caller results match 52 original stock values; exact 471 wrapper calls = 3 × (52 eval+52 invoke+1 CMRES sentinel+52 ordinary interpreted-caller invocations). All three non-null CMRES sentinels retain every byte. All four functions match 52 original values after restore (208 checks). The default LLVM-only build also passed the hybrid gate.

Strict unsupported and intentional second-provider failure (both providers):

```text
strict-refusal: status 3, eligible=3, builds=0, installed=0, wrapper_calls=0
build-failure: status 5, eligible=3, builds=2, installed=0, wrapper_calls=0
```

The latter creates one actual native mapping before intentional second failure; no publication occurs, the private Context is destroyed before Zig releases owned code. No hidden interpreter fallback for failed native compilation.

For V3 the **same exact** existing `benchmarks/scalar_branch.das` stock Program (not recreated wrapper code) has both loops installed, while `main` and its benchmark driver remain interpreted. Each provider:

```text
ZDAS_TIER|true|true
... 16 actual stock benchmark output rows ...
requested=2 eligible=2 fallback=0 builds=2 installed=2 eval=132 invoke=132
fallback_checks=0 cmres=2 caller=16 wrapper_calls=282 restored=2 restored_checks=132
```

Both stock markers are independently checked along with all 16 original 100k-loop checksums (`benchmarks/validate_dispatch.py` using the existing modulo oracle). Exact 282 wrapper calls = 2 × (66 stock eval+66 C++ invoke+1 CMRES sentinel+8 actual interpreted benchmark driver calls); 66 boundaries per kernel include negative, zero and 100,000 iterations, all compare to stock results from before installation. Two CMRES sentinels unchanged, 132 stock results after restoration. The actual fixture prints timers, but these are **Debug functional runs and not comparative performance results**.

All 16 existing ABI tests pass; V2/V3 plain native interpreter parity, stock linear memory oracle and standalone native ZJIT regression passed after adding Context installation. Formatting/shell checks pass; pinned upstream tracked source unchanged. `scripts/frontend_probe.sh` runs the new dispatch modes (requires Python 3 for independent stock caller checksum check); enable `ZDAS_ZJIT_PROVIDER=true` to run both providers.

## Release boundary and next step

At this pin the existing static runtime archive contains `das_instrument_jit`, `das_remove_jit`, `das_has_jit_fastpath`; `nm -gU` on the two existing Release dynamic libraries shows these C++ helpers are **not exported**. To avoid inventing or bypassing a hidden private runtime layout, the first Context probe builds only with `ZDAS_ENABLE_CONTEXT_DISPATCH` in the pinned static functional adapter. The previously measured prebuilt Release snapshot-only adapter excludes this macro and does not depend on these helpers. The new Zig executable is opt-in `-Dcontext-dispatch=true` against the static adapter, not default for shared Release adapter. Need an approved, pinned public integration seam or equivalent proven stock built-in address resolution/ownership before shipping dynamic Release instrumentation; no upstream source change in this slice.

The [[OWN_RELEASE_BENCHMARK|earlier own-vs-stock Release benchmark]] measured plain native C-callable kernels and remains labeled as such. Next: make this exact Context dispatch/ownership contract usable in a matching Release host, then measure Context-integrated throughput and setup; profile ZJIT U32 width/mask cost in a separate task after correctness. Expand ABI/effects, coverage, explicit capability negotiation and per-context/concurrent lifetime with more stock tests. No AOT superiority, ZGC integration or complete runtime claim.

### Follow-up actual Release link gate (2026-12-03): blocked, no benchmark

Audited the **existing** pinned stock Release artifacts after the mask/constant experiments. The Release static runtime archive `lib/liblibDaScript_runtime.a` (~34 MiB) contains exported/global static definitions of all four required functions:

```text
das::das_remove_jit(das::Func)
das::das_instrument_jit(void*, das::Func, das::LineInfo const&, das::Context&)
das::das_has_jit_fastpath(das::Func)
das::SimFunction::getLineInfo() const
```

However the static compiler core `lib/liblibDaScript.a` **was not built** in this isolated Release checkout; Ninja declares the target but the artifact is absent. The runtime archive alone lacks the compiler frontend functions (`compileDaScript`, `simulateProgram`). Existing static compiler/runtime artifacts in the other isolated checkout were built Debug/-O0 and cannot be reused for a matched Release Context timing. The actual Release shared compiler `liblibDaScriptDyn.dylib` exports compileDaScript/simulateProgram and depends on `liblibDaScriptDyn_runtime.dylib`; neither dylib exports the four Context helpers. Mixing the static runtime archive with the shared core would bring duplicate runtime state/ABI identity into the same process, which is unverified and not an acceptable shortcut for this lifetime proof.

Confirmed with the actual thin Release adapter, forcing only `ZDAS_ENABLE_CONTEXT_DISPATCH=1` in a new isolated CMake build directory and linking the existing shared pair. One adapter C++ translation unit compiled successfully at Release -O3; linker exited 1 on arm64 with **all four undefined symbols** above. No upstream source or library rebuild, no additional flags to suppress undefined symbols, no private hidden-symbol lookup, no mixed static/dynamic runtime linking. Reproduce the deliberately expected-failing link against already-built pinned stock artifacts:

```sh
cmake -S frontend/prebuilt_release -B /isolated/negative-release-context -G Ninja \
  -DZDAS_UPSTREAM_DIR=/existing/pinned-stock-release-root \
  -DZDAS_RELEASE_BUILD_DIR=/existing/stock-release-cmake \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CXX_FLAGS=-DZDAS_ENABLE_CONTEXT_DISPATCH=1
cmake --build /isolated/negative-release-context --target zdaslang_frontend --parallel 1
# Expected at this pin/artifact state: linker undefined-symbol failure, not a runnable probe.
```

**Release Context performance benchmark remains pending.** This is an artifact/symbol availability blocker, not a correctness failure in the previously verified Debug Context installation or the successful standalone Release native loops. Next requires a complete compatible static Release compiler + runtime build (separately authorized bounded build) or an audited public integration ABI for instrumentation and source-line metadata; then actual installation/restoration, exact stock marker/checksum verification, and fresh matched runtime timing with identical call rail and distinct frontend/emitter/provider/setup scopes. No inferred Context-level performance or AOT superiority.

**Subsequent verified resolution:** the separately authorized bounded static Release core build completed and the complete matching static adapter now links. See [[CONTEXT_RELEASE_BENCHMARK|actual matched Release Context benchmark]] for exact new functional install/restore evidence, stock/own same interpreted wrapper route, cold/warm measurements and limitations. The negative dynamic link probe remains accurate for the dynamic pair; no hidden-symbol workaround was used.
