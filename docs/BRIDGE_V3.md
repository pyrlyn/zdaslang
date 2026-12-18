---
title: "V3 structured range-loop handoff: verified real stock kernels"
tags:
  - zdaslang
  - spec
---

# V3 structured range-loop handoff: verified real stock kernels

This source implementation is deliberately scoped to the two exact real kernels in [`benchmarks/scalar_branch.das`](../benchmarks/scalar_branch.das), extending the tested [[BRIDGE_V2|V2 conditional]]. **Verified 2026-12-03 on arm64 macOS 27.0.1, Zig 0.17.1, LLVM 22.1.8, unchanged upstream pin `354993026c249ba1c13dd4393b54e34681777951` and ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`.** Host load initially paused builds; once recovered, the existing Debug frontend adapter rebuilt one translation unit and relinked, followed by bounded one-job Zig tests. No full upstream/Release rebuild or timing experiment was undertaken; no performance evidence is inferred.

## Actual analyzed source evidence

The pinned stock compiler's real analyzed `scalar_loop` and `branch_loop` have no declared observable effects/`mayRaise`. A narrow AST inspection of the exact source, using the existing pinned Debug build, observed: function `ExprBlock` of three statements; `ExprLet` exactly one U32 local initialized from the seed argument identity (`uint const&` read in by-value initializer); `ExprFor` one I32 iterator and exact resolved builtin `range(n)` / `mk_range`, one signed I32 argument with no call/interop/effects/trap; `ExprCopy` to exact `acc` local identity (not arbitrary writes); `uint(i)` exact resolved builtin `uint` / `uint32_t` applied to iterator identity; wrapping builtin Add/Sub/Mul and constants; branch `ExprIfThenElse` with one assignment on either arm; final plain accumulator return. That inspection identifies the exact analyzed shape; actual native verification is reported below.

## Contract

The separate `zdas_loop_v3` record and ingestion entry are a structured typed CFG, not an arbitrary CFG serialization. Exact public signature `U32(U32 seed, I32 n)`, result U32, carried state `(I32 i, U32 acc)`, signed half-open `[0,n)` range, no alias/heap/call/trap effects. The loop kind and block count are explicit. `n <= 0` exits with unchanged seed; `i` begins 0, advances only on backedge while `i < n`, so index is nonnegative and never overflows signed I32 before exit. The body record is the existing V1/V2 expression format, with virtual U32 parameters `(current acc, uint(current i))`. The signed *bound* must not be exported as a virtual unsigned operand; only the proven index conversion is admitted. This body still uses source-derived op/data records, not a hardcoded benchmark recurrence.

Canonical graph (4 blocks scalar, 7 branch):

- entry `(0, seed)` to header; header has typed index/acc loop parameters, signed `i < n` condition; false to exit return acc.
- scalar body computes next acc then increments index and branches to header with carried values; branch body executes condition, separate pure arms then joins at latch with next accumulator; increment/backedge from latch.
- LLVM uses header phi nodes and conditional-arm join phi; ZJIT uses SSA block args and signed/unsigned condition codes with explicit widening/masking; both actual provider CFG/module verification and parity now pass.

The adapter restricts resolved variable identities, local seed init/assignment, return and signed `range(n)`, exact builtin `uint(i)`, pure arithmetic and optional simple two-assignment condition. Unknown overloads, different bounds, alternate signed conversion, other locals/writes, captures/finalizers, nested effects/calls are refused before any native callback. V1/V2 versioning remains unchanged. The V3 consumer validates version/header/flags/kind/public types, mixed-signature bound/index tags, body identity/typed virtual U32 signature, body V1/V2 region validation and exact block count. General CFG, arbitrary I32 arithmetic and arbitrary loops remain unimplemented.

## Actual functional verification

The exact existing `benchmarks/scalar_branch.das` source was compiled by the pinned upstream Debug frontend, not regenerated or replaced with a synthetic loop. The selected `SimFunction` is verified `U32(U32,I32)` and has no stock AOT/JIT entry or flags; 66 cases per function are executed via stock `Context.evalWithCatch`. Zig ingests the owned source-derived V3 body and verifies both generated control-flow and results against the independent unsigned recurrence oracle. Each function has seven boundary seeds × eight signed bounds (`INT32_MIN`, -7, -1, 0, 1, 2, 7, 31), plus eight benchmark seeds and two boundary seeds at 100,000 iterations. These are finite test inputs, not exhaustive positive I32 coverage.

```text
scalar_loop: ZJIT 84 bytes, 66 interpreter/independent-oracle checks (PASS)
scalar_loop: V3 7 body nodes, 4 CFG blocks, 66 stock/LLVM checks (28 nonpositive, 10 100k) (PASS)
branch_loop: ZJIT 144 bytes, 66 interpreter/independent-oracle checks (PASS)
branch_loop: V3 18 body nodes, 7 CFG blocks, 66 stock/LLVM checks (28 nonpositive, 10 100k) (PASS)
V3 frontend status 0: OK
```

**132 additional actual-source checks per provider** (now 548 per provider across V1/V2/V3), including all sixteen stock benchmark 100k seed/kernel combinations, without interpreted/native fallback. LLVM validates exact block count, header signed `icmp slt`, both two-predecessor phis (entry/latch), header body/exit edges, latch backedge, exit return, branch merge phi and module verification before ORC. ZJIT validates typed SSA/block args, canonical masked U32 arithmetic, sign-extended public I32 `n`, uses native architecture compiler only and releases its mapping. Raw code sizes are not a full-program speed/size comparison. Default LLVM-only build also passes both real V3 functions and all 132 cases.

All five valid-but-unsupported source batches put an eligible loop first, then a rejected function, proving the up-front export gate prevents **any** callback:

```text
unsigned_bound: unsupported V3 signature/effects
nonzero_range: V3 range is not exact signed [0,n) constructor
arbitrary_signed_cast: uint conversion is not of proved signed induction variable
other_local: V3 requires let, for, return
effect_loop: unsupported V3 signature/effects
```

Each returns `ZDAS_FRONTEND_EXPORT_REFUSED`, no native callback. `zig build test` passes 16/16 ABI/region tests. Previous V1/V2 genuine-source checks and refusals, stock linear/persistent memory oracle (allocator unchanged), standalone native-only ZJIT 147 synthetic cases, LLVM ORC/linked object V1/V2 cases all pass. Formatting and shell syntax pass. `scripts/frontend_probe.sh` exercises V3 valid and rejection as well as all previous modes. Test with prebuilt adapter using `zdaslang-loop-probe valid <pinned-root> benchmarks/scalar_branch.das`; V3 refusal modes are listed in the script. The source worktrees remain tracked-clean relative to upstream. This slice did not test source-level AOT entry, actual Context-installed JIT dispatch, arbitrary I32 semantics, full language compatibility or cross-platform execution.

## Next gate: fair equivalent Release measurement

The two stock benchmark kernels are now eligible for this narrow V3 plain C-callable JIT, but our current functional adapter is Debug and cannot be timed against the stock Release baseline. With host capacity/authorization, prefer building one small optimized adapter against the already-built pinned Release libraries rather than compiling a new SDK. Match identical source/hardware/cache/optimization policy; check every sample independently. Distinguish process startup+frontend/emitter prepare, our source export/provider setup/first callable, hot kernel work and external ABI boundary; Context-installed dispatch remains future. Measure stock cached-DLL startup separately. No comparable Release measurements have been run in this slice, no claim of native/JIT/AOT superiority. Keep AOT conditional and ZGC gated separately.

Follow-on: [[OWN_RELEASE_BENCHMARK|first matched own-vs-stock Release benchmark]] measures both exact V3 loops through separate optimized own hosts and stock JIT, with independently checked samples and explicit Context/workload scope. The functional Debug verification above remains separate.

Follow-on [[CONTEXT_DISPATCH|V4 actual Context dispatcher]] installs both exact V3 kernels into the stock interpreter and runs the original interpreted benchmark driver, with per-provider dispatch/CMRES/lifetime verification. Release Context timings still pending.
