---
title: ZDaslang documentation
tags:
  - zdaslang
  - moc
---

# ZDaslang documentation

Map of the documentation vault. ZDaslang is an experimental Zig and LLVM JIT/AOT backend for
Daslang; start with [[Overview]].

Root files: [README](../README.md), [task T01](../plan/T01/task.md), [AGENTS](../AGENTS.md).

## Start here

- [[Overview]]: what the project is and what works today
- [[ARCHITECTURE|Architecture and baseline]]: pinned upstream interfaces, the frontend/runtime
  boundary, calling ABI, optional providers, licensing
- [[Modules]]: source layout, build targets and how the pieces connect
- [[Build]]: toolchain, build options, tests and CI
- [[Usage]]: the probe scripts and the `zdaslang run` command
- [[remaining-work|Remaining work]]: what is left, by priority

## Guides

- [[CI|Experimental foundation CI]]
- [[EXPERIMENTAL_RUNNER|Selected-export JIT runner]]

## Bridge record versions

- [[BRIDGE_V1]]: typed scalar U32 handoff
- [[BRIDGE_V2]]: conditional
- [[BRIDGE_V3]]: structured range loop
- [[CONTEXT_DISPATCH]]: V4 Context-installed native dispatch
- [[MANAGED_EXECUTOR_V5]]: V5 isolated managed POD executor
- [[MANAGED_SOURCE_GATE]]: managed source gate
- [[BRIDGE_V6]]: signed I32 scalar and branch
- [[BRIDGE_V7]]: F32 scalar pairs
- [[BRIDGE_V8]]: F64 scalar pairs
- [[BRIDGE_V9]]: I32 division, modulo, shifts and I32/U32 casts
- [[BRIDGE_V10]]: nested conditionals and early returns

## Providers and memory

- [[ZJIT_PROVIDER]]: optional native ZJIT scalar provider
- [[ZJIT_MASK_POLICY]]: low-32 masking in V3 loops
- [[ZJIT_CONSTANT_HOIST]]: constant preheader reuse experiment
- [[ZGC_CONTRACT]]: ZGC candidate contract
- [[FLOAT_SEMANTICS]]: F32 feasibility

## Verification evidence and benchmarks

- [[PROBE]]: local toolchain check
- [[FRONTEND_PROBE]]: first real-source JIT slice
- [[STOCK_BENCHMARK]]: stock upstream baseline
- [[OWN_RELEASE_BENCHMARK]]: first own-vs-stock Release comparison
- [[CONTEXT_RELEASE_BENCHMARK]]: matched Release Context comparison
- [[AOT_PURE_FEASIBILITY]]: source-derived pure LLVM AOT library feasibility
