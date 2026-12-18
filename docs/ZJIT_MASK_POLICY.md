---
title: "V3 ZJIT low-32 observation-only masking"
tags:
  - zdaslang
  - research
---

# V3 ZJIT low-32 observation-only masking

Verified 2026-12-03 on Apple M3 Max/arm64 macOS 27.0.1, Zig 0.17.1, installed LLVM 22.1.8 (disassembler only in native lane), pinned ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`, pinned Daslang `354993026c249ba1c13dd4393b54e34681777951`. No upstream changes, install or full upstream build.

## Semantics and implementation

Pinned ZJIT [core IR](https://github.com/pyrlyn/zjit/blob/db52f694477ef2dad6b95afb358b19e632087ace/src/core/ir.zig) supports scalar integer i64 (not i32); `ir.arith` implements add/sub/mul with explicit wrapping +%, -%, *%. [AArch64 codegen](https://github.com/pyrlyn/zjit/blob/db52f694477ef2dad6b95afb358b19e632087ace/src/aarch64/compiler.zig) selects full-register native arithmetic. Reduction modulo 2^32 is a ring homomorphism from modulo 2^64: low32(add/sub/mul of wide residues) equals the respective U32 wrapping result. High bits can differ without observing them until an unsigned/equality comparison or public U32 result.

The change **only** applies to already-validated Bridge V3 [0,n) signed-bound, U32 accumulator loops. Pair V1/V2 lowering still masks arithmetic as before. The V3 provider tracks canonical values while building the body: its carried accumulator may be a wide residue, the verified nonnegative induction variable (signed i32 bound sign-extended into the actual i64 ABI) and U32 constants are canonical. It emits i64 modular add/sub/mul without intermediate low32 masks, canonicalizes both potentially dirty operands before every unsigned/equality comparison, keeps signed loop index comparisons unchanged, and canonicalizes the exit result even for n<=0. No division, shifts, traps, memory, external calls, arbitrary integer-width conversions or general CFG are added. Native i64(i64,i64) ABI and noncanonical return checks are unchanged. The strict native compiler still verifies SSA/types and never falls back to LLVM or interpreter. Keep `compileLoopWithPolicy(.every_op)` as the explicit baseline; default `compileLoop` uses `.observation_only`.

The new fixture `fixtures/loop_mask_boundary.das` uses large U32 constants, underflow and multiply overflow across both computed operands of a branch comparison, not just the direct carried accumulator. Its independent Zig oracle uses actual U32 wrapping arithmetic. Functional tests on actual upstream AST and stock interpreter passed:

- Existing V1 104 and V2 312 (all six unsigned/equality predicates), existing V3 132 = 548; plus 132 new V3 computed-mask-boundary checks = **680 real parity checks each provider**. All 264 V3 cases compared both old and new ZJIT policies to stock and LLVM plus independent oracle; for each function 28 nonpositive and 10 100k-iteration cases.
- Existing 147 native-only synthetic boundary comparisons, five V3 semantic refusals before callback and actual stock Context installed loop integration (both native markers, 16 independent benchmark checksums, 132 eval + 132 invoke, 282 wrapper calls, restore checks); all passed.
- Debug functional hosts are not used for timings.

## Actual machine code

A separate dump invocation reads only each owned initialized code prefix, then LLVM's installed llvm-mc disassembles those bytes outside timing. Baseline same code sizes as earlier verified Release comparison.

| Exact original workload body | Every-op bytes | Observation-only bytes | Low32 AND count old→new |
|---|---:|---:|---:|
| Scalar | 84 | 68 | 4→1 |
| Branch | 144 | 120 | 7→2 |

Old scalar entry masks seed and executes three `and x*, x*, #0xffffffff` in each loop. New scalar loop body has **none**; sole low32 AND is exit result. Old branch body has three per selected path, with entry seed mask; new branch contains one low32 AND before the carried-acc unsigned comparison and one at exit. This is actual emitted AArch64 disassembly, not estimated IR instruction count. Code still uses 64-bit registers (no native i32 IR support), rematerializes large constants inside loops, and retains explicit moves/backedge branches. No constant-hoisting or register allocator claim. Byte count is native body only, not on-disk binary or total memory.

## Matched Release A/B results

Same ReleaseFast ZDaslang executable, same prebuilt Release adapter/core/runtime and exact `benchmarks/scalar_branch.das`, two native functions, no stock emitter or LLVM fallback. Same native i64 ABI, seed123456789+r for 8 batches, 100,000 iterations per whole kernel call; independent Python validates all 16 checksums each process. Three alternating fresh-process trials (A/B, B/A, A/B), nice15, 2 upstream worker threads. Dump runs separate from timed trials. Host load 5.73/4.99 at start/end; no proof of fixed affinity, thermal controls or idle CPU. OS cache not flushed. 96 independently checked timed rows (+32 separate diagnostic dump rows). Median of within-process seven warm samples across three trials, ranges across trial medians. This is a two-kernel matched policy comparison, **not** a general compiler or AOT benchmark.

| Metric | Every-op median [min–max] | Observation-only median [min–max] |
|---|---:|---:|
| Scalar warm (µs/100k) | 222.958 [205.458–233.291] | 131.500 [131.417–146.667] |
| Branch warm (µs/100k) | 422.375 [390.791–432.916] | 330.125 [329.709–362.208] |
| Provider-ready both functions (µs) | 68.917 [58.875–69.333] | 56.958 [55.709–69.209] |
| Fresh process wall (ms) | 32.463 [32.016–33.709] | 31.249 [31.069–31.303] |

Observed scalar warm time dropped **41.0%** (1.70× throughput), branch **21.8%** (1.28× throughput). Ranges for warm kernels do not overlap across these three trials; this does not establish universal speedup. Provider-ready spread overlaps, no general cold improvement claim. Previous stock/LLVM O3 warm measurements were a separate run and not included in this A/B; general tier superiority remains unproved. Native-only host binary 629,240 bytes, `otool -L` shows libSystem and shared frontend adapter only (no libLLVM); linked adapter/core/runtime still required. No stock heap or managed allocation changes.

Raw paired report SHA-256 `19abeff0233ccdf3c5912151887710ccedfe94119f9aa734cdb4e449961db3de`. Logs and disassembly retained in local isolated scratch; no absolute paths committed.

```sh
# Reuse pinned stock Release adapter built exactly as OWN_RELEASE_BENCHMARK.md.
export ZIG_LOCAL_CACHE_DIR=/isolated/zig-cache
export ZIG_GLOBAL_CACHE_DIR=/isolated/zig-global-cache
nice -n 15 zig build benchmark-providers -j1 -Doptimize=fast -Dzjit-provider=true \
  -Dllvm-config=/existing/llvm22/bin/llvm-config \
  -Dbenchmark-adapter-dir=/existing/release-adapter/bridge-lib --prefix /isolated/new-host
python3 benchmarks/zjit_mask_policy.py --upstream /existing/pinned-release-upstream \
  --binary /isolated/new-host/bin/zdaslang-loop-bench-zjit \
  --adapter /existing/release-adapter/bridge-lib/libzdaslang_frontend.dylib \
  --llvm-mc /existing/llvm22/bin/llvm-mc --out /isolated/new-report --trials 3
```

Keep V3 mask deferral because the arithmetic argument, actual machine-code evidence, all parity gates and matched sample improvements agree. Next candidate: inspect pinned ZJIT constant rematerialization and loop register allocation, compare explicit U32-native width support only if first-party provider policy permits; no changes to other repositories or broader effects from this slice.
