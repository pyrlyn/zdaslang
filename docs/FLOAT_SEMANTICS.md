---
title: "F32 feasibility: strict native arithmetic and predicates"
tags:
  - zdaslang
  - research
---

# F32 feasibility: strict native arithmetic and predicates

Historical prerequisite (subsequently followed by [[BRIDGE_V7|actual V7 source + Context coverage]]): **provider-only** results below, not V7 source lowering or runner coverage.
The checked-in `float_semantics.das` is genuine Daslang source interpreted
by the pinned Release frontend/runtime, and the two providers independently
compile hand-authored typed IR with the same operation shapes. Neither native
provider receives analyzed AST yet. At the time of this probe the main runner refused float
exports. No AOT changes.

## Pinned contracts and boundaries

Upstream `354993026c249ba1c13dd4393b54e34681777951`:
`include/daScript/simulate/sim_policy.h` implements scalar float addition,
subtraction, multiplication and comparisons through
`SimPolicy_GroupByAdd`, `SimPolicy_Type`, `SimPolicy_CoreType` and
`SimPolicy_Ordered` using C++ scalar operations. Its direct LLVM backend
`modules/dasLLVM/daslib/llvm_jit.das:get_float_compare_op` maps
`== != < <= > >=` to OEQ, UNE, OLT, OLE, OGT, OGE respectively.
The existing pinned Release core compile commands used `-O3` with no
`-ffast-math` or explicit FP contraction flag. This describes the actual
tested build, not all upstream configurations; `CMakeCommon.txt` has an
optional DAS_FAST_MATH path.

The pinned ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`
supports typed F32 parameters, return and arithmetic on AArch64/x86-64,
raw-bit F32 constants and ordered comparisons except unordered NE. Its
`docs/FLOAT_LOWERING.md` and `src/core/ir.zig` define those contracts.
Its optimizer explicitly notes that NaN payloads may differ between
hardware and its reference interpreter. The existing ZDaslang provider's
integer-only finish gate has **not** been removed. Instead an isolated
probe validates typed IR and uses the pinned host compiler directly.
LLVM IR uses ordinary FAdd/FSub/FMul, explicit predicates and lazy CFG,
no fast-math flags, no FMA request. ZJIT uses typed operations, explicit
FCmp then an integer branch, returning an F32 constant from each arm.
Both invoke the actual C ABI `float(float,float)`, never integer
reinterpretation of the calling convention. No selection by fallback.

## Verification and reproduction

macOS AArch64 / Release stock (LLVM development 22.1.8), Zig 0.17.1.
16×16 pairs include positive/negative zero, ±1, ±infinity, distinct signed
quiet NaNs, a signaling NaN, signed minimum subnormals, minimum normal,
signed maximum finite numbers, and values adjacent to ±1. Raw bits enter
stock via its existing math_bits helpers outside the noinline pure kernels.
The ten functions cover add, sub, mul, separately rounded multiply-add,
and six conditional predicates (true -> exactly 1.0, false -> exactly 2.0).

The independent Python oracle explicitly packs each arithmetic result to
binary32; Python's f64 intermediates can represent a product of two finite
binary32 operands exactly. This is a default round-to-nearest probe, not
a proof over arbitrary rounding modes or FP exception flags. It checks
NaN class separately from payload; the direct stock-provider comparison
also reports exact raw payload matches and differences, without requiring
portable reproducibility of unspecified NaN payload choices.

Observed:
- Stock interpreter: 256 pairs, 2,182 exact non-NaN bits or predicates,
  378 NaN-class checks; all pass independent oracle.
- LLVM ORC hand-authored typed IR: 2,560/2,560 exact raw results/predicates
  match stock, including all 378 NaN results on this tested host.
- Native ZJIT hand-authored typed IR: 2,560/2,560 exact raw
  results/predicates match stock, likewise zero NaN payload mismatches.
- No provider or stock failures. No speed claims. No x86-64 run.

```sh
# PINNED_ROOT = exact previously-built upstream checkout, not an installed SDK.
"$PINNED_ROOT/bin/daslang" -dasroot "$PINNED_ROOT" -no-module-cache \
  fixtures/float_semantics.das > stock-f32.log
zig build float-provider-probe -j1 -Doptimize=fast -Dzjit-provider=true \
  -Dllvm-config="$LLVM_CONFIG"
zig-out/bin/zdaslang-float-provider-probe 2> providers-f32.log
python3 scripts/float_semantics_oracle.py stock-f32.log providers-f32.log
```

## Next gated implementation

1. Introduce standalone versioned F32 snapshot with a real analyzed
   `Type::tFloat` by-value signature and exact builtin declaration identity.
   Constants use the 32-bit source float representation, not decimal conversion
   or signed/unsigned integer op reuse. Validate all node operands, region
   ownership and terminal return, with new explicit FAdd/FSub/FMul and six
   FP predicate opcodes; old integer decoders must continue to reject it.
2. Exact AST exporter for pure argument/constant/arithmetic and a terminal
   if/ternary. Refuse division, conversion, effects, unsupported fusion,
   arbitrary calls, loops and F64 until individually validated.
3. Lower validated records with the same explicit float instructions and
   repeat this matrix against actual interpreter through both providers,
   including raw bits and a case distinguishing contraction. Inspect actual
   emitted code, and keep optimization-induced contraction/payload changes out.
4. Add explicit new native dispatch signature to the existing stock Context
   installation protocol only after verifying `cast<float>::to/from` layout
   and `verifyCall<float,float,float>`, preserving vec4f/CMRES, handler
   ownership, lease, exact restore and no hidden fallback. Run actual
   interpreted caller and negative strict/hybrid tests. No float runner
   advertising before this gate.
5. Clarify guarantees for NaN payloads and FP environment before wider
   portability claims, because raw bit observations are possible from
   stock Daslang. The present default-environment AArch64 observations
   prove neither all payload combinations nor arbitrary C fenv settings.
