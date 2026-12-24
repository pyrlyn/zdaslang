---
title: "Typed V2 conditional: real upstream source to LLVM and ZJIT"
tags:
  - zdaslang
  - spec
---

# Typed V2 conditional: real upstream source to LLVM and ZJIT

**Verified 2026-12-03, arm64 macOS 27.0.1, Zig 0.17.1, LLVM 22.1.8, same pinned Daslang `354993026c249ba1c13dd4393b54e34681777951` and ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`.** Functional Debug adapter only. No new upstream build, installation or tracked upstream modification; the existing adapter rebuilt one C++ translation unit and linked against the existing pinned stock interpreter library.

## Scope and wire compatibility

`src/bridge_v2.h` acknowledges V2 with the same physical record sizes as V1, but explicitly changes semantics only at a version-aware entry. `zdas_frontend_probe_v1` **still emits only V1**, `bridge.ingest` accepts only V1, and the separate `zdas_frontend_probe_v2`/`ingestVersioned` supports both. An unknown version/type/op is refused. Public arguments and return remain unsigned U32 (two arguments for this probe); internal Bool is used solely for the condition of a resolved comparison. No boolean ABI, references, arbitrary control-flow, nested conditionals, loops, calls, memory effects, division, panic or exception semantics yet.

V2 is one tail-position pure conditional with exactly three disjoint topological regions:

```text
[condition: U32 expressions -> BOOL comparison]
[true arm: U32 wrapping expression]
[false arm: U32 wrapping expression]
[IF_U32: condition root, true root, false root]
```

The final IF record's `lhs` is the predicate root, `rhs` the true root, `immediate` the false root ID; ordered and contiguous region boundaries make lazy evaluation explicit rather than treating a topological DAG as eagerly evaluated values. The consumer validates counts/size/version/flags/IDs/types, `IF_U32` only at function root, Bool compare only at end of condition region, U32-only arms, both branch region bounds and each arithmetic/compare operand within its own earlier region. Cross-region operands, misplaced roots, overlapping/orphan regions, noncanonical flags/types/operand references are rejected before lowering. Parameters may be read independently in each region. The region limit and no-memory/no-trap/effect whitelist make this bounded, not a generic serializer or persistent format.

## Exact upstream AST and lowering

The adapter only accepts analyzed by-value `uint` inputs/result and a pure function with no observable effects or `mayRaise`. In V2 it additionally accepts a tail `ExprOp3` `?:` (no resolved call target, actual U32 result and Bool condition), or a non-static `ExprIfThenElse` whose two branches contain one ordinary return apiece and no closure/cleanup/return convention change. Upstream [type inference](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_infer_type_op.cpp) recognizes `ExprOp3` only for `?:`, constrains its condition to Bool and requires matching arms; [stock simulation](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_simulate.cpp) emits `SimNode_IfThenElse`. [Block folding](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_block_folding.cpp) can convert two-return `if` into `ExprOp3`, so acceptance of source `if` syntax does not assert the optimizer retained both statement and expression AST shapes.

The comparison must be exact `ExprOp2` with Bool result, U32 by-value operands and the resolved builtin from module `$`, with matching operator, no call/interop side effects/traps. The pinned [operator policies](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast_policy_types.h) bind `< <= > >= == !=` to `Less/LessEqu/Gt/GtEqu/Equ/NotEqu` for the actual U32 type. No operator-text-only interpretation, overload magic, or source reparse. Both arms are exported through the existing pure unsigned expression whitelist; all requested exports must be admitted before the first native callback.

LLVM emits `icmp ult/ule/ugt/uge/eq/ne` on U32/i32, a true `condbr` and two return blocks; conditions alone are generated in entry. The frontend probe verifies pre-optimization IR has exactly three blocks, a two-successor conditional branch and separate return terminators, then verifies the module. No eager LLVM `select`. ZJIT's internal i64 parameters and wrap expressions remain masked/zero-extended to U32; it emits `cbr ult/ule/ugt/uge/eq/ne` on those canonical values, separate arm instructions and returns, `verifySsa` and `verifyTypeCheck` before native compilation. The branch mapping is released after execution; neither provider executes alternate-arm instructions in the emitted pre-optimization CFG, and no unsupported arm is speculatively admitted. Backend optimizations may transform total pure equivalent code. Runtime dispatch/effects would require a broader lazy/exception contract, not an inference from these pure fixtures.

## Actual source and rejection results

`fixtures/pod_branch.das` contains six real exported functions: all six predicates, one `if` statement source form, arithmetic in both arms, and a wrapped `(a + 1u) > b` condition. The Zig oracle independently calculates predicate plus branch-specific modulo-2^32 expression from source fixture semantics; the stock interpreter executes the exact original analyzed Program. Each has 52 sample/boundary pairs (including `0x7fffffff`, `0x80000000` and `UINT32_MAX`), actual runtime dispatch remains outside our provider for stock evaluation. All six comparison op kinds must be observed in handoff (coverage bitset `0x3f`).

| Function | Actual analyzed nodes | ZJIT raw code bytes | Verified cases per native provider |
|---|---:|---:|---:|
| `zdas_ult_u32` | 14 | 64 | 52 |
| `zdas_ule_u32` | 14 | 64 | 52 |
| `zdas_ugt_u32` | 16 | 72 | 52 |
| `zdas_uge_u32` | 14 | 64 | 52 |
| `zdas_eq_u32` | 14 | 64 | 52 |
| `zdas_ne_u32` | 14 | 64 | 52 |

**312 real source comparisons per provider**, plus the earlier 104 V1 cases (416 per provider total). All condition CFG gates and parity passed in the opt-in LLVM+ZJIT build and in default LLVM-only build. Raw native code byte counts are not a speed/size comparison against LLVM or the full stock backend.

- V1 entry refuses real ternary (`ExprOp3`) with no native callback.
- `pod_branch_refused.das` mixes a supported export first with valid nested conditional or guarded division (`b == 0u ? a : a/b`). Both batches return structured refusal **before any callback**, despite the eligible first function and guarded divisor. The V2 subset is not a semantics-changing optimization or fallback.
- 12/12 ABI/region tests passed (7 existing, 5 new). The standalone native-only ZJIT probe passes 147 boundary comparisons (two V1 and one synthetic V2 function); `otool -L` only `libSystem`, no LLVM. Independent LLVM ORC and emitted/linked synthetic object pass old V1 samples plus 49 V2 boundary pairs (153 checks per LLVM path including explicit V1 samples). Real source remains JIT plain C callable, not source AOT or installed `Context` dispatch.
- All previous V1, invalid type/unsupported operation and stock linear/persistent memory oracle checks pass. ZGC remains unlinked. `scripts/frontend_probe.sh` now runs all ten source modes; opt-in `ZDAS_ZJIT_PROVIDER=true` compares both providers.

## Next slice: equivalent loop work for measured baseline

The [[STOCK_BENCHMARK|stock Release scalar+branch fixture]] uses `(seed : uint; n : int)`, `var acc = seed`, `for (i in range(n))`, U32 wrap assignment and `return acc`; the branch variant updates `acc` in either arm. The current pure single-tail branch is useful but **does not compile this loop**. Do not compare current 64-byte bodies to the stock whole-loop timings or claim startup superiority.

V3 proposal: a separate typed CFG record with public I32 loop bound, U32 state and explicit integer conversions, blocks, parameters/SSA edge arguments, conditional/unconditional terminators, bounded backedges and dataflow verification. Anchor range semantics to exact resolved `RangeType<int32_t>` ([rangetype.h](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/misc/rangetype.h), constructor `from=0, to=n`) and the [stock `SimNode_ForRange` implementation](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/runtime_range.h): `[from,to)`, no iteration if `from >= to`, increment toward `to`, evaluate source once. For `range(n)`, `n <= 0` must return unchanged seed. Stop before signed induction overflow; prove index conversion `uint(i)` from nonnegative `i` and U32 accumulator wrap.

The producer must check [`ExprLet` / `ExprFor` / assignment `ExprCopy` and actual variable identities](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast_expressions.h) post-inference/optimization: exactly one local by-value U32 accumulator, one resolved signed range source and one iterator, no closure/finalizers/aliases/references/other writes, no unproved break/continue/panic/side effects. Lower loop header with carried `i` and `acc` (LLVM phi nodes, ZJIT `bra`/`cbra` block arguments), condition signed `i < n`, branch body with explicit merge/next `acc`, backedge and exit return. Reject invalid block graph/predecessor/edge type, out-of-bounds IDs, missing terminators, non-dominating values and unsupported loops. First tests use independent source oracle for `n` negative, zero, one, small and representative 100,000 with seeds across unsigned boundaries; bounded execution in tests, not iterating extreme `INT_MAX` just to claim coverage. Verify stock interpreter and both providers, then evaluate actual whole kernels in Release; separate analyzed frontend, exporter/lowering, first native callable and hot execution plus exact Context dispatch. Measure stock cached DLL cold/warm separately. Only then consider AOT with comparable runtime/ABI and representative programs. ZGC stays a separate managed semantics gate.

Follow-on: [[BRIDGE_V3|V3 structured range-loop verification]] now compiles the two exact stock benchmark kernels and passes 132 additional interpreter/native cases per provider. This remains a functional Debug proof; equivalent Release performance is pending.
