---
title: "V6 real signed I32 scalar and lazy branch JIT"
tags:
  - zdaslang
  - spec
---

# V6 real signed I32 scalar and lazy branch JIT

Verified 2026-12-03 on the exact pinned Daslang source `354993026c249ba1c13dd4393b54e34681777951`, existing static Release core/runtime, arm64 macOS/Zig0.17.1/LLVM22.1.8, pinned ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`. No upstream changes, no broad benchmark or AOT expansion.

## Exact arithmetic semantics before lowering

The pinned upstream definition is not ambiguous for the targeted build. [CMakeCommon.txt lines156–174](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/CMakeCommon.txt#L156-L174) explicitly documents signed arithmetic as two's-complement wrapping and applies `-fwrapv` to GCC/Clang/AppleClang including clang-cl. The existing stock Release compiler and runtime Ninja commands contain this flag. [SimPolicy GroupByAdd/Ordered/Type](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/sim_policy.h#L19-L55) use actual C++ signed arithmetic/comparisons under that build flag; [module_builtin](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/builtin/module_builtin.cpp#L131) registers int32_t numeric policy, not unsigned overloads. Pinned [stock LLVM emitter](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/modules/dasLLVM/daslib/llvm_jit.das#L3258-L3266) maps int comparison to signed predicates, ordinary [LLVMBuildAdd/Sub/Mul](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/modules/dasLLVM/daslib/llvm_jit.das#L3533-L3575) do not assert nsw. These support wrapping add/sub/mul and signed order; actual stock interpreter overflow boundaries verified below. Do not infer behavior across all architectures from local run.

Division and modulo explicitly have separate zero/INTMIN÷-1 trap/overflow handling in [SimPolicy_IntBin](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/sim_policy.h#L111-L131). They are **not supported**, even under wrapping arithmetic, and neither shifts, arbitrary casts, external/native calls, exceptions, general CFG, nested branches nor effects. No invented overflow trap semantics.

> [!note]
> This is still the V6 contract. [[BRIDGE_V9]] adds division, modulo, shifts and I32/U32 casts as a separate record.

## Versioned pure typed snapshot

Separate `bridge_v6.h` physical header layout compatible with V1 but **version6 and I32(I32,I32)** only. Existing V1/V2 entrypoints and V3 mixed signed-bound U32 accumulator decoder remain unchanged in acceptance; V6 explicitly called via `ingestSigned` and `zdas_frontend_signed_probe_v6`, old decoders reject it. V6 requires two by-value I32 parameters and I32 result, terminal root; constant uses explicit low32 two's-complement bits (negative -3 = 0xfffffffd, not sign-expanded u64). Typed node graph checks operands, strict signed tags, wrapping add/sub/mul, signed lt/le/gt/ge plus shared equality/ne with exact types, lazy terminal IF_I32 three independent topological regions. No U32 operand/tag mixing, cross-region values, bool public ABI or noncanonical immediate.

`SignedExported` matches actual pinned resolved policy builtin module/function/name/AOT identity/signature, no effects or mayRaise, exact argument identity/by-value read, signed constants and arithmetic; terminal plain return or two pure branches (ternary/if). Before native callbacks all selected export shapes and real stock U32-compatible C ABI replaced with exact I32 signatures are verified; actual interpreter oracle collects signed pairs separately. No fixture name used to accept arbitrary source shapes.

- LLVM LLVM i32 type for I32, ordinary add/sub/mul without nsw/nuw, signed ICmp predicates and actual conditional blocks; direct C-callable i32(i32,i32) result, IR verifier.
- ZJIT typed scalar i64 IR has explicit I32 sign canonicalization: low32 sign-extended by shl32/sar32 after inputs and each arithmetic result, negative immediate sign-extends from i32, signed i64 predicates on canonical values, explicit i64(i64,i64) call signature and canonical signed return range. Strict no LLVM fallback. No optimized mask/hoist or speed claim for this signed slice.
- Actual V4 stock Context runner now accepts explicit signed pair per selected export, in addition to old pair and mixed loop signatures. Typed builder must supply I32 C native entry or wide i64 entry; C++ thunk reads signed args with stock cast<int32_t>, sign-extends to ZJIT and verifies canonical signed return, returns via stock cast<int32_t>, same context/CMRES guard and restore-before-release. No C++ vectors/pointers cross into Zig, no arbitrary ABI relaxation. Existing exact runner restrictions remain (trusted synchronous source, no Context clones/concurrency/escaped handles). No signed managed object or AOT path.

## Actual verified fixtures

`fixtures/signed_scalar.das`: eight genuine exports signed_add, signed_affine (negative constant -3, add/sub/mul), signed_lt/le/gt/ge/eq/ne with true/false arithmetic. signed_gt compares **wrapped (a+1)** against b, testing a sign-changing overflow before observation; signed_ge has explicit if/else. Each actual stock function gets 3 specific pairs + 7×7 boundary grid of INT_MIN, INT_MIN+1, -1, 0, 1, INT_MAX-1, INT_MAX; independent Zig wrapping oracle, direct LLVM ORC and native ZJIT all match **416 real signed results per provider** (52×8), including signed over/underflow in add/sub/mul, sign-order/equality. Actual LLVM conditional CFG has3 blocks; scalar1. Optional LLVM-only host separately passes all416 actual cases. No division test executed.

`fixtures/signed_refused.das`: each selection includes valid signed_ok then one unsupported: div, mod, shift, cast, effectful print, nested conditional. All six compile-valid cases return status3 before *any* consumer callback; effect/trap fixture never executed. Synthetic V6 bridge tests verify version isolation, signed vs unsigned comparison rejection, cross-region references, low32 negative constant and sign-extended immediate refusal, U32 mixing and nonterminal root. Integrated suite 18 bridge +4 managed tests =22/22 passed.

Actual source `main` uses stock noinline parameterized interpreted driver and three signed boundary input pairs, prints eight native markers and main interpreted marker and all signed values. CLI test independent Python modulo/signed oracle passed for **both** providers: installs8/restores8, 24 real native wrapper calls and 24 independently checked signed results per provider. No replay/hidden fallback; same V4 lifetime gates. This is actual stock interpreter call route, not asserted complete signed runtime ABI coverage (no by-reference/aggregate/CMRES signed fixture).

Regression rebuilt small existing probes and re-ran 416 old V1/V2 +396 old V3/cap checks =812 existing real comparisons each provider, 147 native-only synthetic, 22 prior unsigned/mixed runner tests and prior actual Context loop gates (2 installs/restores,132 native eval+132 invoke,16 checksums,282 wrapper,132 post-restore checks both). All passed. No timing comparisons.

```sh
# Existing pinned static Release adapter from CONTEXT_RELEASE_BENCHMARK.md.
zig build signed-probe runner test -j1 -Doptimize=fast -Dzjit-provider=true \
  -Dcontext-dispatch=true -Dllvm-config=/existing/llvm22/bin/llvm-config \
  -Dfrontend-library-dir=/isolated/static-context-adapter/bridge-lib --prefix /isolated/signed
/isolated/signed/bin/zdaslang-signed-probe valid /existing/pinned-root fixtures/signed_scalar.das
for mode in signed_div signed_mod signed_shift signed_cast signed_effect signed_nested; do
  /isolated/signed/bin/zdaslang-signed-probe "$mode" /existing/pinned-root fixtures/signed_refused.das
done
PYTHONDONTWRITEBYTECODE=1 python3 scripts/signed_context_probe.py /isolated/signed/bin/zdaslang /existing/pinned-root fixtures/signed_scalar.das
```

The general runner source restrictions and explicit policy remain; V6 improves narrow JIT arithmetic coverage, no default AOT or managed ZGC execution.
