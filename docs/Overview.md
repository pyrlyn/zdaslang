---
title: Overview
tags:
  - zdaslang
  - overview
---

# Overview

ZDaslang is an experimental compiler backend for
[Daslang (formerly daScript)](https://github.com/GaijinEntertainment/daScript), written in Zig.
It does not define a second language: parsing, type inference, macro expansion, semantic analysis
and the runtime stay upstream. ZDaslang takes functions the upstream compiler has already
analyzed, lowers a narrow subset of them to native code, and checks every result against the
upstream interpreter.

The project is not affiliated with or endorsed by Gaijin Entertainment. Upstream source is not
vendored; every build that needs it uses a disposable checkout at the pinned commit
`354993026c249ba1c13dd4393b54e34681777951`. See [[ARCHITECTURE#License and provenance]].

## Goals

The [README](../README.md) states them in this order:

1. A measurable alternative JIT backend with shared typed lowering and LLVM code generation.
2. Native AOT, only if it shows a real advantage: upstream already has C++ AOT and direct LLVM
   executable/library emission.
3. [ZJIT](https://github.com/pyrlyn/zjit) as an optional fast baseline tier and
   [ZGC](https://github.com/pyrlyn/zgc) as a separately gated runtime experiment. Neither is a
   mandatory replacement.

Stages, evidence and parity gates are tracked in [task T01](../plan/T01/task.md).

## What works today

The supported surface is a set of exact function shapes, each introduced by a versioned record
format and verified on arm64 macOS (V9 and V10 so far on Linux x86-64):

| Shape | Signature | Note |
| --- | --- | --- |
| Wrapping arithmetic expression | `U32(U32,U32)` | [[BRIDGE_V1]], [[FRONTEND_PROBE]] |
| One lazy tail conditional with unsigned or equality comparison | `U32(U32,U32)` | [[BRIDGE_V2]] |
| One signed `[0,n)` range loop with a U32 accumulator | `U32(U32,I32)` | [[BRIDGE_V3]] |
| Signed wrapping arithmetic and conditional | `I32(I32,I32)` | [[BRIDGE_V6]] |
| Float arithmetic and conditional, no fast-math, Apple AArch64 only | `F32(F32,F32)` | [[BRIDGE_V7]] |
| Double arithmetic and conditional, Apple AArch64 only | `F64(F64,F64)` | [[BRIDGE_V8]] |
| Integer division, modulo, shifts and I32/U32 casts, with the stock errors | `I32(I32,I32)` | [[BRIDGE_V9]] |
| The same operations with nested conditionals and early returns | `I32(I32,I32)` | [[BRIDGE_V10]] |

Around these shapes the repository has:

- two native providers fed by the same validated records: LLVM ORC LLJIT (default) and the
  optional strict [[ZJIT_PROVIDER|ZJIT provider]];
- installation of native entries into a real upstream `Context`, with strict and hybrid modes
  and restore before release ([[CONTEXT_DISPATCH]]);
- an explicit command, `zdaslang run`, that installs selected exports and runs the script's
  interpreted `main` ([[EXPERIMENTAL_RUNNER]]);
- an opt-in, isolated managed POD proof on ZGC reference counting that never replaces the stock
  heap ([[ZGC_CONTRACT]], [[MANAGED_EXECUTOR_V5]]);
- a pure-kernel LLVM object emission smoke test compared with the stock `-lib` output
  ([[AOT_PURE_FEASIBILITY]]);
- benchmark harnesses and recorded results ([[STOCK_BENCHMARK]], [[OWN_RELEASE_BENCHMARK]],
  [[CONTEXT_RELEASE_BENCHMARK]]).

> [!warning]
> This is a bounded experiment, not a Daslang compiler. Anything outside the shapes above is
> refused before native code is emitted. Floating-point division, casts other than I32/U32, calls,
> effects, local variables, aggregates, loops other than V3, concurrency and managed-heap execution in the normal
> runner are not supported. The documents make no general performance or AOT superiority claim.

## Not done

[Task T01](../plan/T01/task.md) lists the language JIT slice (P4), optional ZJIT (P6) and
optional ZGC (P8) stages as partial; general CFG, ABI coverage and concurrent runtime integration
are recorded there as pending. AOT remains conditional and probe-only.

## Related Pyrlyn projects

Both are lazy Zig package dependencies pinned by commit and hash in
[build.zig.zon](../build.zig.zon); a default build fetches neither.

| Project | Used for | Enabled by |
| --- | --- | --- |
| [pyrlyn/zjit](https://github.com/pyrlyn/zjit) | Optional native code provider (module `pyrlyn_jit`) | `-Dzjit-provider=true` |
| [pyrlyn/zgc](https://github.com/pyrlyn/zgc) | Isolated managed POD proofs (`gc-rc` collector) | `-Dzgc-managed-probe=true` |
