---
title: "Experimental explicit selected-export JIT runner"
tags:
  - zdaslang
  - guide
---

# Experimental explicit selected-export JIT runner

Verified on the pinned isolated **static Release adapter** from [[CONTEXT_RELEASE_BENCHMARK|Context Release benchmark]], arm64 macOS, Zig0.17.1 and LLVM22.1.8. This is a product-facing narrow integration prototype, not full-language JIT, sandbox, stable embedding API or automatic tier selection.

## Command

```sh
# Existing static Release core/runtime/URI and adapter required; see Context doc.
zig build runner -j1 -Doptimize=fast -Dcontext-dispatch=true -Dzjit-provider=true \
  -Dfrontend-library-dir=/isolated/static-context-adapter/bridge-lib \
  -Dllvm-config=/existing/llvm22/bin/llvm-config --prefix /isolated/runner

/isolated/runner/bin/zdaslang run --jit=zjit --mode=strict \
  --das-root=/existing/exact/pinned/daslang-root \
  --export=sum_pair --export=choose_pair --export=roll_loop fixtures/runner_mixed.das
```

Required explicit provider (`llvm` or `zjit`), pinned upstream root matching the adapter's source/stdlib revision, trusted local script path, one to eight distinct ASCII export identifiers. `--mode` defaults to strict; no automatic provider/tier detection. `main()` must be a unique exported ordinary void function, is always interpreted and cannot be selected. No main arguments, interactive REPL, installation, package discovery, arbitrary module root verification, cache or AOT command. Build verifies the pinned adapter; caller must supply the same pinned runtime source root, not arbitrary incompatible stdlib. User source stdout goes through stock runtime; explicit runner selection, status and diagnostics go to stderr.

- **strict:** all selected AST shapes must be accepted before building or installing any native entry or executing main. If one selected export is unsupported, fail with export and source location. No partial/native-to-interpreter fallback on provider failure.
- **hybrid:** deliberately keep unsupported *pure* by-value U32 pair, I32 pair or U32/I32 loop signature on the original stock interpreter node; report each explicit decision. Unsupported effectful or mayRaise functions, unknown/missing/ambiguous exports, unsupported signature, or main selection are still refused. No arbitrary effectful fallback. Unsupported F32/F64 bodies are refused even in hybrid mode until float fallback semantics are separately validated. Hybrid may report zero native entries, which is an explicitly requested all-interpreter result rather than a JIT success.
- Mixed supported V1 arithmetic (U32(U32,U32)), V2 pure lazy conditional (unsigned/equality comparisons), V3 exact verified [0,n) signed bound U32 recurrence and [[BRIDGE_V6|V6 signed I32 pairs/conditional]] and [[BRIDGE_V7|V7 strict F32]] and [[BRIDGE_V8|V8 strict F64]] pairs on tested Apple AArch64 can be selected together. Per-export signature derives from the actual analyzed function rather than a guessed CLI type. Unselected functions remain handled normally by stock interpreter/runtime; no claim the runner lowers them. Native supported shapes have no managed heap/memory effects, general CFG/calls/traps/aggregate or EH.

Actual output (for the above fixture):
```text
ZDAS_RUN_EXPORT|sum_pair|native|eligible
ZDAS_RUN_EXPORT|choose_pair|native|eligible
ZDAS_RUN_EXPORT|roll_loop|native|eligible
RUN_TIER|true|true|true|false|false|false
RUN_VALUE|0xa|0x14|0x295|0x4|0xd
ZDAS_RUN|zjit|status=0|requested=3|eligible=3|fallback=0|builds=3|installed=3|restored=3|native_calls=3|main_completed=1
ZDAS_RUN_DIAGNOSTIC|OK
```

The first export rows are **selection decisions** (eligible for native or explicit interpreter fallback), not proof of installation; final summary reports actual builds/install/restores/native wrapper calls. An export can be installed but unused or constant-folded in the interpreted source (native_calls may be zero; no speed claim based solely on tier marker). Test fixture uses actual interpreted noinline parameterized driver to ensure selected native calls occur. Nonzero process return on compile/selection/provider/runtime error includes underlying status in summary and precise diagnostic; parser option errors reject before frontend invocation.

## API, lifetime and limits

`zdas_frontend_run_v4` is a separate opt-in adapter C ABI, reusing the same V4 builder records, summary, typed native entry validation, vec4f/CMRES thunk and exact stock restore guard. It is not the fixture-specific functional oracle nor benchmark entry. AST preflight all selected declarations, resolve and verify actual SimFunction ABI/flags, prepare **all** eligible mappings before publishing any, install native node+mirror using the real stock helpers. No raw AST/Context pointer crosses into Zig. Use exact selected unsigned pair, signed pair or mixed signed loop ABI; ZJIT uses i64 zero/sign extension and canonical result checks for integers. F32/F64 use distinct float(float,float) and double(double,double) C ABIs for both providers, with corresponding stock cast<float>/cast<double> vector lane conversion and no CMRES manipulation. `main` runs once through actual stock Context evalWithCatch. On completion or a caught stock source exception, verify unchanged fallback nodes, restore original native-installed interpreter nodes/flags, clear private slots, destroy Context/module lifetime, then release native mappings in Zig. Do not re-run main after effects; no retry with different provider. Summary `caller_checks` here is 1 iff main completed (not parity case count). LLVM runner currently uses existing functional ORC profile and optional LLVM link even if ZJIT selected; the separately measured native-only optimized Context benchmark is a different executable. No new performance measurement.

**Only trusted synchronous source** in one private Context/thread, no cloning, jobque/concurrent invocation of installed exports, escaping function handles, external JIT mutation/patching, hot reload, aggregate/reference ABI or longjmp across Zig frames. Reject explicit source options multiple_contexts/threadlock_context/solid_context; these checks are not general whole-program analysis of unselected interpreted main/imports. Compiler imports/macros/init and normal stock interpreted code run according to upstream behavior; the CLI is not a sandbox or input-security boundary. Strict source-shape refusal is before simulation and main; later actual ABI refusal occurs after stock initialization but before native build and main. Do not infer that arbitrary stock initialization has no effects. For broader programs, complete capability/ownership/embedding design first. The ordinary runner never enables, links or executes the separate optional [[MANAGED_EXECUTOR_V5|V5 managed executor]]; no stock heap swap.

## Verified functional tests

```sh
python3 scripts/runner_probe.py /isolated/runner/bin/zdaslang /existing/pinned-root fixtures/runner_mixed.das
python3 scripts/runner_build_failure.py /isolated/static-context-adapter/bridge-lib/libzdaslang_frontend.dylib /existing/pinned-root fixtures/runner_mixed.das
```

22 actual trusted source command invocations (11 per provider) passed:

- mixed strict selected pair/conditional/loop verifies 3 real native calls, installs3/restores3, original main/driver interpreted and independent checksum values (add, chosen branch, loop recurrence, XOR, offset loop);
- mixed hybrid adds unsupported XOR and nonzero-range loop: eligible3/fallback2, explicit reasons, both stay interpreted, actual 3 native calls and exact outputs; all-fallback hybrid reports eligible0/installs0/native_calls0 and all source values correct;
- unsupported pair/loop strict, effectful/absent/main hybrid, explicit multiple_contexts and invalid return type all fail with zero builds/installed/main calls; duplicate CLI name rejected;
- source panic **after** real managed-independent/native scalar calls returns status4, native_calls3, installs3/restores3, main_completed0, single source output (no replay). No actual allocator failure or managed execution.
- Separate direct C ABI tests strict and hybrid intentionally fail second provider callback after a first valid typed function entry: builders2, installs0, native calls0, main not executed, diagnostic says no fallback. Callback address valid but never invoked; actual Zig mapping lifetime failure also covered by previous functional V4 builder test.
- Existing Release Context benchmark fixture's old functional integration route rerun after the adapter update: both providers still install/restore2, eval132/invoke132, CMRES2, 282 wrapper calls and 132 restored checks, 16 independent checksum rows. No timing change inferred.

No full upstream rebuild, no main branch changes, no changes to separate ZJIT/ZGC libraries. This is an explicit reproducible starting CLI, not the complete compiler.
