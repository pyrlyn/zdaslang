---
title: Remaining work
tags:
  - zdaslang
  - reference
---

# Remaining work

As of 2026-12-31, ZDaslang is an active experiment. The exact function shapes of bridge records V1
to V3 and V6 to V8 run as native code and match the stock interpreter on Apple arm64, and CI on
`main` is green. There is no release and no license yet. Detail and acceptance rules stay in
[task T01](../plan/T01/task.md); this note only says what is left, by priority. Nothing blocks
`main`, so there is no P1 item.

## P2: planned scope

- [ ] **Direct calls and general control flow.** Go beyond the fixed function shapes. Done when
  calls and nested control flow are exported, lowered and match the stock interpreter through both
  providers, and everything else is still refused before native code. Source:
  [T01, P4](../plan/T01/task.md), [[Overview]].
- [ ] **Integer division, modulo, shifts and casts.** V6 refuses them because stock has its own
  error paths. Done when results and errors match the stock interpreter, including division by zero
  and `INT_MIN / -1`. Source: [[BRIDGE_V6]].
- [ ] **SSA check on the float path of the ZJIT provider.** `compileFloatPair` skips the
  `verifySsa` call that the integer and loop paths make, and names the F64 function
  `zdas_scalar_f32_pair`. Done when it is verified before code generation and the name follows the
  type. Source: [`zjit_provider.zig`](../src/zjit_provider.zig),
  [[2026-12-27-review-notes|review notes (Dec 27)]].
- [ ] **Finish the stock baseline.** Done when cached-DLL cold and warm starts, cache hit, miss and
  edit/revert are measured, the upstream self-tests ran as correctness probes, and a larger source
  workload is included. Source: [T01, P2](../plan/T01/task.md), [[STOCK_BENCHMARK]].
- [ ] **Choose a license for the new code.** An owner decision. Done when `LICENSE` exists and the
  README says how it relates to the Daslang notices. Source: [README](../README.md).

## P3: later and polish

- [ ] **Language parity.** Vectors, globals, arrays and tables, strings, closures, interop, panic
  and unwind, concurrency and hot reload. Done when each slice has an upstream test run or is on an
  explicit refusal list. Source: [T01, P5](../plan/T01/task.md).
- [ ] **ZJIT tiering and wider types.** Done when P6 lists what is left after V5 to V8 and each step
  has measured evidence. Source: [T01, P6](../plan/T01/task.md), [[ZJIT_PROVIDER]].
- [ ] **ZGC gates.** Done when roots, barriers and ownership are proven in the order of the
  contract. Source: [T01, P8](../plan/T01/task.md), [[ZGC_CONTRACT]].
- [ ] **Record the AOT decision.** The feasibility study found no reason to replace the whole stock
  AOT. Done when P7 says deferred or names its next gate. Source: [[AOT_PURE_FEASIBILITY]].
- [ ] **Review the provider pins.** Done when the zjit and zgc commits are updated with a green CI
  run or kept on purpose. Source: [`build.zig.zon`](../build.zig.zon).
- [ ] **Remove stale "pending" remarks.** The matched Release Context benchmark is done
  ([[CONTEXT_RELEASE_BENCHMARK]]), while T01 and [[BRIDGE_V3]] still call it pending. Done when both
  agree.

## In progress

- [#5](https://github.com/pyrlyn/zdaslang/pull/5): a SonarCloud job. It edits the CI workflow by
  hand, and that file is now generated from `ci/cue`, so it needs a new version or closing. Source:
  [`ci.yml`](../.github/workflows/ci.yml).
