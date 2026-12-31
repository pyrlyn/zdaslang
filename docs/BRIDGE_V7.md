---
title: "V7 experimental F32 scalar pairs"
tags:
  - zdaslang
  - spec
---

# V7 experimental F32 scalar pairs

V7 reuses the bounded physical V1 header/record layouts, but only
`ingestFloat` accepts ABI 7. F32(F32,F32) by value is a new type, not
integer reinterpretation. Parameter and constant semantics are typed F32;
constants preserve low 32 binary32 bits; add/sub/mul use distinct floating
opcodes. Six predicates are explicit OEQ, UNE, OLT, OLE, OGT, OGE; their
internal Boolean result drives a terminal lazy conditional with the V2
three disjoint-region structure. All node operands precede uses, types,
canonical flags/constant widths, regions, return and signature are validated
before emission. Old integer decoders reject V7; no unordered comparison
other than stock != is exposed.

The pinned analyzed adapter accepts exact resolved builtin identity
($ module, policy-based, no effects/traps, correct F32 argument/result
declarations, exact AOT names) and reads only proved by-value argument
identity or typed float constants. No re-parsing. V7 itself rejects F64 (subsequently supported separately in [[BRIDGE_V8|V8]]); no division,
modulo, conversion, effects, arbitrary calls, nested conditional or
unsupported shape. All selected exports preflight before callbacks.
Unsupported F32 shapes refuse in strict **and** hybrid runner mode.
Other integer hybrid policy remains unchanged.

LLVM uses native i32-bitcast float constants, FAdd/FSub/FMul and FCmp
without fast-math; both conditional arms have distinct blocks. ZJIT uses
the pinned typed float IR, validation and native code generation, never
integer emulation or LLVM fallback. No optimizer fast-math or FMA request.
The integer and the float path end in the same ZJIT finish step: the SSA
check, the type check, then a gate that accepts integer-only IR on the
integer paths and refuses it on the float path. The V4
Context runner receives a distinct F32 signature and requires a native
float(float,float) ABI, verifying the stock actual
`verifyCall<float,float,float>`. The C++ thunk uses stock `cast<float>`
vec4f lane conversions, preserves CMRES, and uses the exact existing
install/restore ownership lifecycle before releasing provider mappings.

The runner gate restricts F32 dispatch to the tested macOS/AArch64 host
family. The tested build is pinned Release core with no fast-math flags
and default FP environment. No portability guarantee for NaN payloads
or altered rounding/FP exception environments; no claim of all float
operations or arbitrary source coverage. See [[FLOAT_SEMANTICS|F32 feasibility]]
for the separate earlier hand-authored IR baseline.

## Verified on Apple AArch64

- Real analyzed source `fixtures/float_semantics.das`: 10 exports ×
  256 raw-bit pairs, 2,560 exact stock interpreter matches **per provider**.
  Independent Zig strict scalar oracle verifies non-NaN bits, predicates
  and NaN class; the native results additionally must match actual stock
  bits exactly, even for NaN payloads in this fixture. Separate Python
  oracle independently checks stock 2,182 non-NaN/predicate results and
  378 NaN classifications.
- Actual interpreted `main` dispatch through stock Context, each provider
  independently in 4-export and 6-export batches (8-slot limit): installs
  and restores 4+6, 1,024+1,536 real native calls, both entire 256-row
  outputs byte-for-byte the stock CLI output, zero fallback.
- Five actual compile-valid refused exports: division, conversion,
  effects, F64 (V7-specific exporter), nested conditional. The source probe refuses before
  consuming any export even if one eligible export precedes it. Current
  runner uses the unsupported mixed F32/F64 signature in place of pure
  F64 (now supported by V8); strict/hybrid still each refuse before
  provider build/install or main, 10 refusal executions per provider.
- Version/tag isolation, raw negative-zero constant, out-of-range immediate,
  misplaced root, integer predicate and cross-region malformed records
  have explicit tests. All 20 bridge tests passed; managed suite remained
  cached in the same build. Old mixed-runner 22 cases and signed runner
  checks (24 actual signed native calls per provider) passed.
- No full upstream rebuild; thin prebuilt static Release adapter only,
  one-job Zig target builds. No performance measurement, AOT changes or
  broad coverage claim.

## Reproduce

With the exact existing static Release frontend adapter
(`frontend/prebuilt_release -DZDAS_STATIC_CONTEXT_DISPATCH=ON`), installed
LLVM 22 and pinned ZJIT enabled:

```sh
zig build float-probe runner test -j1 -Doptimize=fast -Dzjit-provider=true \
  -Dcontext-dispatch=true -Dllvm-config="$LLVM_CONFIG" \
  -Dfrontend-library-dir="$FRONTEND_LIBRARY_DIR"
for mode in arithmetic predicates; do
  zig-out/bin/zdaslang-float-probe "$mode" "$PINNED_ROOT" fixtures/float_semantics.das
done
for mode in fp_div fp_convert fp_effect fp_double fp_nested; do
  zig-out/bin/zdaslang-float-probe "$mode" "$PINNED_ROOT" fixtures/float_refused.das
done
"$PINNED_ROOT/bin/daslang" -dasroot "$PINNED_ROOT" -no-module-cache \
  fixtures/float_semantics.das > stock-f32.log
PYTHONDONTWRITEBYTECODE=1 python3 scripts/float_context_probe.py \
  zig-out/bin/zdaslang "$PINNED_ROOT" fixtures/float_semantics.das \
  fixtures/float_refused.das stock-f32.log
```
