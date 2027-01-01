> [!WARNING]
> **In development.** This project has no stable release yet.

<h1><picture><source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg"><img src="assets/logo.svg" width="32" height="32" align="absmiddle" alt=""></picture> ZDaslang</h1>

An independent experimental compiler backend for [Daslang (formerly daScript)](https://github.com/GaijinEntertainment/daScript), written in Zig. Reuse the upstream parser, type inference, macro expansion, semantic analysis and runtime; do not create a second language.

The first goal is a measurable alternative JIT backend, with shared typed lowering and LLVM code generation. Native AOT is a conditional second goal: upstream already supports both C++ AOT and direct LLVM binary/object emission, so ZDaslang must demonstrate a real advantage before committing to replacing either. Evaluate [ZJIT](https://github.com/pyrlyn/zjit) as an optional fast baseline tier and [ZGC](https://github.com/pyrlyn/zgc) as a separately gated runtime experiment, not as mandatory replacements.

**Status:** bounded experimental real-source JIT, not a complete Daslang compiler. The pinned upstream compiler analyzes two V1 U32 functions, six [V2 conditional functions](docs/BRIDGE_V2.md), and two [V3 real benchmark range-loop functions](docs/BRIDGE_V3.md); Zig consumes their typed records and compares LLVM ORC native results with the upstream interpreter. The optional strict [ZJIT provider](docs/ZJIT_PROVIDER.md) passes the documented stock-interpreter comparisons (including wrap/compare boundary loops) without hidden native fallback. The [V4 Context installation experiment](docs/CONTEXT_DISPATCH.md) now verifies actual stock runtime dispatch, explicit hybrid fallback and restore-before-release for both providers; matching static Release integration is verified, general concurrent runtime remains pending. [T01](plan/T01/task.md) specifies the stages, evidence and parity gates. [Architecture and baseline](docs/ARCHITECTURE.md) records the pinned upstream interfaces and how to compare all existing execution modes.

The [Apple ARM64 Release CI](docs/CI.md) rebuilds the disposable exact upstream, exercises real source and Context/native differential gates for both providers, the separately enabled managed V5 proof and a pure source AOT smoke. It does not imply general language support, general AOT replacement, portable NaN payloads or full GC support. See [workflow runs](https://github.com/pyrlyn/zdaslang/actions/workflows/ci.yml) for actual run status.

## Toolchain probe

Zig 0.17.1 and an installed LLVM 22 shared development library are required. No daScript source is built by the probe:

```sh
scripts/probe.sh /path/to/llvm-config /new/empty/output-directory
```

[Local verification](docs/PROBE.md): ORC JIT and linked AOT object both returned the expected results on arm64 macOS (Zig 0.17.1 / LLVM 22.1.8). The probe now consumes compiled C-origin [versioned typed records](docs/BRIDGE_V1.md) for two synthetic `u32` functions, validates/copies them, lowers using Zig/LLVM-C, verifies and executes with ORC LLJIT, emits an object from the same lowering, then compiles and executes a C harness against the object. The script also tests a synthetic V2 conditional and runs the focused ABI/validation tests. It does **not** establish integration, language parity, performance, or AOT superiority.

## Pinned frontend probe

[First real source verification](docs/FRONTEND_PROBE.md) plus [V2 conditional](docs/BRIDGE_V2.md) and [V3 range-loop](docs/BRIDGE_V3.md): 548 interpreter/native comparisons per provider, type-invalid and unsupported-source refusal before native emission. Build the dedicated adapter against a fresh disposable upstream checkout at the exact pin:

```sh
scripts/frontend_probe.sh /isolated/pinned/upstream /path/to/llvm-config /new/output-directory
```

This uses stock parser/inference/interpreter (not upstream LLVM), a small C++ adapter, and the Zig LLVM consumer. It is a functional probe, not an optimized baseline or generalized embedding API. No real-source AOT or performance advantage is claimed.

Enable the pinned optional ZJIT comparator with `ZDAS_ZJIT_PROVIDER=true scripts/frontend_probe.sh ...`. It uses the same validated typed records and checks its result against the interpreter; a native failure cannot hide behind LLVM. Default remains LLVM-only. The [ZGC contract](docs/ZGC_CONTRACT.md) records stock linear/persistent lifetime tests and an opt-in standalone managed POD `gc-rc` proof (actual alloc/free counts balanced, no stock heap change). It is not linked into normal JIT/Context executables. The separate [V5 managed record executor](docs/MANAGED_EXECUTOR_V5.md) additionally proves one exact analyzed POD shape and controlled allocation failure through the merged fallible RC API, without replacing the stock heap.

## Attribution

ZDaslang is not affiliated with or endorsed by Gaijin Entertainment. Daslang is developed by Gaijin; its upstream code is BSD-3-Clause. Any later redistribution of upstream code must retain copyright, conditions and disclaimer; dependencies' own notices and licenses also apply. The licensing of new ZDaslang code remains an owner decision; this bootstrap does not relicense or vendor upstream code.

Stock Release baseline plan and reproducible harness: [docs/STOCK_BENCHMARK.md](docs/STOCK_BENCHMARK.md). Three real stock Release trials passed interpreter, uncached LLVM JIT, direct LLVM executable/library and C++ standalone AOT checksums. Stock JIT emitter bootstrap is the first measured latency target. The [first own-vs-stock Release comparison](docs/OWN_RELEASE_BENCHMARK.md) verifies three paired runs on the exact two V3 kernels: much lower workload preparation/launch time, comparable LLVM warm-kernel performance, native ZJIT slower warm with extremely fast setup. The [actual matched Release Context comparison](docs/CONTEXT_RELEASE_BENCHMARK.md) confirms lower uncached workload start time with both stock callers interpreted; no general warm-speed or AOT superiority claim.

Actual stock Context checks: both native providers pass scalar/V2 hybrid install, native invoke, interpreted caller, unchanged CMRES sentinel and restore gates; both installed V3 benchmark loops pass the original interpreted `main` checksums. See [Context dispatch](docs/CONTEXT_DISPATCH.md). No Debug timing comparison.

Optional ZGC managed lifetime proof: `zig build test-zgc-managed -j1 -Dzgc-managed-probe=true -Dllvm-config=/path/to/llvm-config` uses the exact pinned RC collector with leakcheck and validates 52 stock-equivalent checksums plus ownership refusals/cleanup. No raw stock pointers or allocator swap.

## Experimental run command

The [selected-export runner](docs/EXPERIMENTAL_RUNNER.md) builds against the pinned static Release adapter and provides an explicit narrow command:

```sh
zdaslang run --jit=zjit --mode=strict --das-root=/exact/pinned/daslang --export=sum_pair --export=choose_pair --export=roll_loop fixtures/runner_mixed.das
```

Use either LLVM or ZJIT; explicit strict/hybrid selection, actual stock interpreted main, restore-before-release. Trusted synchronous source and narrow pure exported scalar/branch/loop shapes only, no automatic tier selection, complete language support or managed ZGC execution.

Narrow [source-derived pure AOT feasibility](docs/AOT_PURE_FEASIBILITY.md) now also emits and links actual V3 LLVM objects for two stateless C-callable kernels, compares a stock generated-header -lib host, and verifies boundary/runtime outputs. The own direct ABI omits stock Context lifecycle, so smaller closure and faster uncached library construction are not general AOT superiority; warm kernels were slower. AOT remains conditional and probe-only.

[Signed V6 scalar/branch](docs/BRIDGE_V6.md) now verifies I32(I32,I32) wrapping arithmetic and signed/equality comparisons on 416 actual stock boundary cases per provider, plus real Context runner sign ABI. Effects remain refused; no performance claim.

[Integer V9](docs/BRIDGE_V9.md) adds `/ % << >>` and casts between `int` and `uint` to that signature. Results, error texts and error positions match the stock interpreter, including division by zero and `INT_MIN / -1`. [V10](docs/BRIDGE_V10.md) also takes nested conditionals and early returns.

[Float V7 scalar/branch](docs/BRIDGE_V7.md) adds experimental F32(F32,F32) on tested Apple AArch64 with no fastmath: exact raw-bit stock interpreter parity on ten real analyzed exports ×256 inputs for each provider, and actual Context installs/restores. Division, arbitrary conversion/effects and unsupported predicates remain refused.

[Float V8 binary64 scalar/branch](docs/BRIDGE_V8.md) adds F64(F64,F64) under the same strict Apple AArch64 gate and real typed source/Context checks. Each provider matches 2,560 additional raw binary64 stock results; mixed F64/F32 caught panic restores both installed mappings. No wider FP environment or performance claims.

Optional [V5 managed executor](docs/MANAGED_EXECUTOR_V5.md) uses the merged ZGC fallible plain-RC pin and explicit Darwin test-only malloc refusal. Verified exact source POD behavior and cleanup, not a normal JIT feature or a general memory/GC replacement.
