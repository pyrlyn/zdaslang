---
title: "V3 constant preheader reuse experiment (not enabled by default)"
tags:
  - zdaslang
  - research
---

# V3 constant preheader reuse experiment (not enabled by default)

Verified 2026-12-03 on arm64 Apple M3 Max/macOS 27.0.1, Zig 0.17.1, exact pinned ZJIT `db52f694477ef2dad6b95afb358b19e632087ace` and upstream Daslang `354993026c249ba1c13dd4393b54e34681777951`. No changes to either upstream or to ZGC; no full upstream builds.

## Implementation and actual machine instructions

Prior [[ZJIT_MASK_POLICY|mask optimization]] removed repeated low32 masks but actual disassembly had repeated literal materialization in the loop body. Pinned [AArch64 compiler source](https://github.com/pyrlyn/zjit/blob/db52f694477ef2dad6b95afb358b19e632087ace/src/aarch64/compiler.zig) explicitly recognizes a function-wide constant when its sole definition is a const in block0 before uses there (pass0 at roughly lines1460–1507). Its emission visits blocks and emits movImm at the const definition when register uses are necessary; known operands may instead become immediate forms, and fully folded constants take no register. The register getter reads assigned register or spill slot. Moving a pure literal definition to the entry enables reuse without changing the dependency or inventing i32 operations. No additional block parameters or manual machine encoding are needed.

Candidate explicit policy `.observation_hoisted` in ZDaslang's V3-only provider (AArch64 only) preflights distinct U32 literals, reuses existing entry zero/one/mask, deduplicates and emits up to four additional unique preheader constants before the branch to header. Every literal is pure and the entry dominates use; branch laziness still applies to all operations, and no effects or unsupported nodes are hoisted. On more than four unique extra constants, keep observation-only local placement before emitting any extra constants (same provider, not LLVM fallback). Bounded cap is a conservative register-pressure experiment, not an optimized architecture heuristic. The default stays `.observation_only`; this experiment is not selected by normal compilation or runtime dispatch.

Actual own Release AArch64 disassembly shows:

- Scalar observation-only: two literal mov/movk pairs inside each loop iteration (4 instructions). Hoisted: pairs are in entry, loop uses their preserved registers, no repeated literal materialization. 68 bytes both layouts; 1 low32 AND at exit unchanged.
- Branch observation-only: threshold mov each iteration and either two mov/movk pairs on true path or one pair on false path. Hoisted: all seven individual materialization instructions in entry; hot path removes 5/3 instructions depending on branch. 120 bytes both layouts; low32 AND before comparison and at exit unchanged. The preheader layout uses additional live integer registers and materializes both path's constants up front, including for a nonpositive bound; no stack spill on these two functions. Reduced **dynamic** instructions, not smaller total machine body.

The unchanged 680 real interpreter/independent-oracle cases passed (416 pair cases + 264 V3 original and mask-boundary cases, V3 compares all three policies against actual stock and LLVM). Also new `fixtures/loop_constant_cap.das` 132 cases (66 each; includes 28 nonpositive and 10×100k per function): the five-distinct-extra-literal scalar exceeds cap, actual bytes from candidate and observation-only code are exactly identical (104 bytes), branch still checks all policies. Since branch repeats an existing workload, these are extra checks, not 132 additional distinct functions. Existing 147 synthetic native-only tests pass. No new language features, no AOT changes.

## Matched Release A/B: no stable warm-time gain

Same prior prebuilt stock Release frontend adapter and same own native-only ReleaseFast executable, exact same original two-kernel benchmark, i64 ABI, seeds and 100k iteration work. Three fresh-process alternating trials A/B, B/A, A/B at nice15, no compiler workloads from siblings during the timed runs, host load 7.50/5.88 at start/end. No fixed affinity/thermal control/OS cache flush. Every one of 96 timed checksum rows independently validated; separate dump runs validated 32 more rows, disassembly not part of timed scope.

| Metric | Observation-only median [min–max] | Observation-hoisted median [min–max] |
|---|---:|---:|
| Scalar warm (µs/100k) | 142.125 [142.000–165.917] | 142.708 [139.834–143.167] |
| Branch warm (µs/100k) | 363.083 [360.208–437.750] | 364.416 [364.208–373.000] |
| Provider-ready both functions (µs) | 61.042 [58.958–65.375] | 68.250 [63.875–69.041] |
| Fresh process wall (ms) | 35.858 [34.271–36.705] | 37.801 [36.389–70.433] |

Warm medians practically unchanged (candidate ~0.4% slower both), ranges overlap across three trials. Fresh wall noisy with one 70ms candidate process; no firm regression/gain claim. Instruction reduction demonstrable, but those independent materializations may overlap execution on this CPU and the loop's dependency/branch path can dominate; no hardware counter evidence for that interpretation. Provider-ready tends upward in this small test. Native-only host remains without LLVM linkage, binary629,240 bytes, identical 68/120 code bytes. Raw report SHA-256 `f488f25db4696e0991d32cb485fd17361f4552751bcfcac5717dea533998305b`. Retain logs and code disassembly in isolated scratch, not absolute paths in repo.

Reproduce as [[ZJIT_MASK_POLICY|mask policy benchmark]] but pass `--experiment hoist` to `benchmarks/zjit_mask_policy.py` with fresh output directory; it switches lanes from every-op/observation-only to observation-only/observation-hoisted. The same executable's explicit modes ensure equivalent preparation and timing scope.

**Decision:** do not enable preheader literal reuse by default. Retain bounded opt-in diagnostic policy/fixture and measured negative result; codegen alone does not justify more complexity or a ZJIT repo patch. Current default V3 low32 observation-only optimization remains the measured gain. Future throughput work can inspect control-flow layout/edge copies or native scalar width support, but must be separately scoped and benchmarked; no broad performance or AOT claim.
