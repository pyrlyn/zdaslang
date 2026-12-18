---
title: "V8 strict experimental F64 scalar pairs"
tags:
  - zdaslang
  - spec
---

# V8 strict experimental F64 scalar pairs

V8 is a distinct ABI version for F64(F64,F64) by value, reusing the
physical V1 header/record and explicit V7 FP arithmetic and predicate
tags. New F64 type, CONST_F64 and IF_F64 are not accepted by V7 or
older decoders. An F64 constant occupies the full raw u64 immediate
in the record and a dedicated full-width constant field after ingestion;
integer, F32, and conditional region ID handling remains 32-bit.
Explicit width, operand order, flags, type and three-region validation
remain mandatory. No narrowing, conversion, unknown comparison or
integer-op acceptance.

The exact pinned upstream `354993026c249ba1c13dd4393b54e34681777951`
`include/daScript/simulate/sim_policy.h` defines `SimPolicy_Double`
as `SimPolicy_Type<double>` for add/sub/mul/comparisons. Direct upstream
LLVM comparison predicates match the V7 contract: OEQ, UNE, OLT, OLE,
OGT, OGE. The real Release core used no fastmath flags.
The analyzed source exporter now shares structural checks with V7 via
a typed C++ policy; only `Type::tDouble` by-value and exact resolved
builtin argument/result identity, `ExprConstDouble` raw bits, restricted
pure arithmetic and one terminal conditional are accepted for V8.
No division/modulo, conversion, effects/trap, arbitrary call, mixed FP
signature or nested conditional. Width-specific probe rejects the other
FP width; the explicit runner may independently select eligible F32
and F64 exports together. Unsupported F32/F64 bodies fail closed even
in hybrid mode.

LLVM uses i64-bitcast constants and explicit double FAdd/FSub/FMul, FCmp,
no fastmath, no FMA request. The exact ZJIT pin
`db52f694477ef2dad6b95afb358b19e632087ace` provides actual typed F64 native
registers/arithmetic/predicates on AArch64/x86-64; V8 uses the same
verified FP emitter with native F64 signature, not integer emulation.
Context requires new double(double,double) native entry tag, verifies
`verifyCall<double,double,double>`, uses stock cast<double> vec4f
lane conversion, does not use CMRES for scalar output, and follows the
existing mapping ownership, exact original node restore and teardown
protocol. No provider fallback.

Only the runner host family Apple AArch64/macOS is enabled for this
experimental FP dispatch. Default FP environment only; the following
matrix does not prove all NaN payload patterns, altered rounding or
FP exception environments, or host portability. No general performance
or AOT claim.

## Verified results (same pinned Release host)

- Independent Python binary64 arithmetic (separate multiply/add):
  256 input pairs from 16 raw values, 2,182 exact non-NaN output
  bits/predicates +378 NaN-class outputs. Raw stock CLI log SHA-256
  `2acebf20dde3194569374af75d58376fa6ffc59c7614509eb93f99127584c60c`.
  Cases include ±0, ±1, ±infinity, signed quiet NaN payloads,
  signaling NaN, signed min subnormal, min normal, signed max finite,
  adjacent values to ±1. Intermediate affine operations are unfused.
- Actual analyzed F64 source, ten exports ×256: 2,560/2,560 exact
  stock raw bit matches per LLVM ORC and native ZJIT, including all
  378 NaN results. Independent strict Zig oracle verifies non-NaN bits,
  predicates and NaN classification. Both backends built from the
  validated exported AST record, no synthetic substitution.
- Real interpreted main through stock Context in two batches per
  provider (4 and 6 exports, max8): 10 installs/restores, 2,560 native
  calls, complete 256-row stdout byte-identical with stock, no fallback.
  Five unsupported source cases plus cross-width V8 probe rejection
  execute zero consumer callbacks. Strict/hybrid runner 10 refusals per
  provider execute zero provider builds or main.
- Mixed F64/F32 Context fixture intentionally panics after one native
  call of each width. Both providers print the exact two raw results,
  report status4, builds/installs/restores2/2/2, native_calls2,
  main_completed0; no replay.
- New full-width negative/NaN payload constant and V7/V8 opcode
  isolation test. 21/21 bridge tests passed (unchanged managed suite
  cached); all F32 2,560 source/Context checks, signed 24 real Context
  calls per provider, and 22 old mixed runner cases pass.
- Existing static Release core/runtime reused, thin C++ adapter and
  focused Zig one-job builds only. No pinned upstream tree edits.

## Reproduce

```sh
zig build double-probe float-probe runner test -j1 -Doptimize=fast \
  -Dzjit-provider=true -Dcontext-dispatch=true \
  -Dllvm-config="$LLVM_CONFIG" -Dfrontend-library-dir="$FRONTEND_LIBRARY_DIR"
for mode in arithmetic predicates; do
  zig-out/bin/zdaslang-double-probe "$mode" "$PINNED_ROOT" fixtures/double_semantics.das
done
for mode in dp_div dp_convert dp_effect dp_float dp_mixed dp_nested; do
  zig-out/bin/zdaslang-double-probe "$mode" "$PINNED_ROOT" fixtures/double_refused.das
done
"$PINNED_ROOT/bin/daslang" -dasroot "$PINNED_ROOT" -no-module-cache \
  fixtures/double_semantics.das > stock-f64.log
PYTHONDONTWRITEBYTECODE=1 python3 scripts/double_context_probe.py \
  zig-out/bin/zdaslang "$PINNED_ROOT" fixtures/double_semantics.das \
  fixtures/double_refused.das stock-f64.log fixtures/fp_rollback.das
```
