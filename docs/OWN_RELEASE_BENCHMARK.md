---
title: "First own-vs-stock Release comparison (V3 exact loop subset)"
tags:
  - zdaslang
  - research
---

# First own-vs-stock Release comparison (V3 exact loop subset)

**Verified 2026-12-03, Apple M3 Max, 64 GiB RAM, macOS 27.0.1, Apple clang 21.0.0, Zig 0.17.1, LLVM 22.1.8, upstream Daslang 0.6.6 at `354993026c249ba1c13dd4393b54e34681777951`, ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`.** All runs at low priority and two bounded upstream worker threads, three alternating fresh-process trials. Host one-/five-minute load about 5.6/6.6 at start and 5.0/6.4 at end; no proof of idle CPU, fixed affinity, thermal state or cold file cache. No full upstream rebuild, install, system change or cache flush.

## Reproduction and matched scope

The stock [[STOCK_BENCHMARK|Release build]] already produced `bin/daslang`, `liblibDaScriptDyn` and `liblibDaScriptDyn_runtime`. The new thin C++ adapter compiles only `upstream_bridge.cpp` with `-O3` / no RTTI, matching the pinned stock ABI/profile, and links those actual prebuilt Release dylibs. It verifies the pin and stock build config; it does not download/build upstream. It exposes a separate snapshot-only prepare API, reusing the tested V3 exporter. It compiles the exact source once, validates all requested exports, calls the borrowed-record callbacks (Zig copies/validates V3), then destroys the upstream Program/Context-independent resources and shuts down Module. **No interpreter oracle runs in the timed process**; the [[BRIDGE_V3|actual interpreter proof]] is separate and the Python driver validates all native/stock output independently outside the process.

```sh
ROOT=/absolute/pinned/upstream-with-stock-release-libs
STOCK_BUILD=/absolute/stock-release-build
ADAPTER=/absolute/new/thin-release-adapter
OUT=/absolute/new/own-provider-binaries
LLVM=/existing/llvm22
cmake -S frontend/prebuilt_release -B "$ADAPTER" -G Ninja \
  -DZDAS_UPSTREAM_DIR="$ROOT" -DZDAS_RELEASE_BUILD_DIR="$STOCK_BUILD" \
  -DCMAKE_BUILD_TYPE=Release
nice -n 15 cmake --build "$ADAPTER" --target zdaslang_frontend --parallel 1
# Use disposable Zig caches; the exact already-approved ZJIT dependency is lazy.
export ZIG_LOCAL_CACHE_DIR="$OUT/zig-cache" ZIG_GLOBAL_CACHE_DIR="$OUT/zig-global-cache"
nice -n 15 zig build benchmark-providers -j1 -Doptimize=fast -Dzjit-provider=true \
  -Dllvm-config="$LLVM/bin/llvm-config" -Dbenchmark-adapter-dir="$ADAPTER/bridge-lib" \
  --prefix "$OUT/install"
python3 benchmarks/own_vs_stock.py --upstream "$ROOT" --stock-build "$STOCK_BUILD" \
  --adapter-dir "$ADAPTER/bridge-lib" --own-bin-dir "$OUT/install/bin" \
  --llvm-runtime-dir "$LLVM/lib" --out /absolute/new/report-dir --trials 3
```

The two distinct `.fast` (ReleaseFast) Zig executables avoid loading LLVM in the ZJIT lane. The LLVM path uses the actual host CPU and features, `LLVMCodeGenLevelAggressive`, `default<O3>` with loop/SLP vectorization and unrolling, lower both source-derived functions into one verified LLVM module, then transfer to ORC and look up both symbols. This matches stock JIT's LLVM O3 class, not every internal IR attribute/pass configuration; the kernels have no direct calls. ZJIT uses its pinned default native architecture codegen and SSA/type validation, not an asserted LLVM-equivalent O3 optimizer. It compiles two functions and maps them locally. No fallback in either path.

Same exact `benchmarks/scalar_branch.das`, same seeds `123456789+r` for r=0...7, 100,000 loop iterations each, scalar then branch in each batch. Each kernel call lies between monotonic timestamps, no logging/printing or validation in the timer. Stock JIT executes the original in-language benchmark wrapper/timer and must report both actual `is_jit_function=true`; own hosts use the external C-callable function/timer and must report both code addresses available. These are comparable whole-kernel call scopes, not an identical Daslang `Context` calling convention. First sample and seven warm samples retained. The stock process also compiles `main`/`run_benchmark` (four functions) and initializes its normal CLI/module/emitter stack; the own snapshot-only adapter compiles the source's frontend but lowers **only the two kernels**, running the equivalent timed driver in native host code. The process-level comparison is time to complete the same two-kernel workload, not an equal whole-language/backend-support benchmark. Native execution of arbitrary stock source or Context-integrated dispatch is not yet implemented.

The independent Python oracle validates all sixteen checksum rows for every process; malformed/duplicate/missing rows, dispatch marker, missing/duplicate phase labels and unexpected dynamic dependencies fail the report. Six own-output parser tests and seven stock parser tests pass. Three trials rotate stock/own LLVM/own ZJIT process order; stock `-dry-run` and compile-only separately measured after each trio, module and DLL caches disabled. Raw logs, times, hashes and linkage retained locally. Nine successful native/JIT run processes ×16 = **144 independently checked results**. Report JSON SHA-256 `366b19a8fd03d8dd1cc225fe19afe4d4c7850d1802ea013f715871ca57bc1153` (absolute scratch paths not committed).

## Observed results (median of 3, min–max)

**Fresh process wall time (ms, to complete all 16 kernels/output):**

| Lane | Median | Range |
|---|---:|---:|
| Stock LLVM JIT, `-jit-no-cache`, O3 | 2777.3 | 2725.8–2984.6 |
| ZDaslang Zig + LLVM O3/ORC | 55.1 | 51.6–56.3 |
| ZDaslang native ZJIT | 33.1 | 31.6–35.1 |
| Stock no-cache JIT `-dry-run` (prepare only) | 2723.6 | 2702.2–3001.6 |
| Stock `-compile-only` | 44.6 | 39.5–49.2 |

The observed workload process time is ~50× lower for own LLVM and ~84× lower for own ZJIT on this fixture. **Not a general compiler/JIT speedup:** stock prepares its full benchmark wrapper and emitter/CLI; own extracts two eligible kernel bodies and provides its own external driver, without stock context dispatch. No disk cache flush, stock cached DLL startup not measured here. The previous stock attribution ([[STOCK_BENCHMARK|baseline]]) found the emitter bootstrap/load dominates (~2.31 s, vs 22 ms actual four-function codegen), consistent with bypassing that bootstrap being the latency opportunity. This cannot substitute for a future same Context ABI and whole-language comparable support.

**Warm kernel execution (µs per call / 100,000 loop steps; medians across within-process medians):**

| Lane | Scalar median [range] | Branch median [range] |
|---|---:|---:|
| Stock LLVM O3 JIT | 115.9 [106.1–122.7] | 175.2 [158.8–182.2] |
| Own LLVM O3 ORC | 113.4 [110.5–115.9] | 172.5 [169.3–173.7] |
| Own native ZJIT | 224.0 [211.8–224.7] | 421.4 [410.3–445.6] |

First calls after provider preparation (µs median, scalar/branch): stock 113.8/178.7, own LLVM 117.9/163.4, own ZJIT 220.6/431.0. Those are not cold compilation latencies. Stock and our LLVM warm results overlap substantially; no significant warm-speed advantage established. Current ZJIT is ~1.93× slower for the scalar and ~2.41× slower for the branch warm kernel on this fixture, despite its extremely short preparation. Do not call ZJIT fastest overall; consider it a possible latency-oriented tier and LLVM the current throughput path, with profiling and a larger representative benchmark before automatic tier choice.

**Measured own preparation phases (ms median [min–max], inside process):**

| Scope | Own LLVM | Own ZJIT |
|---|---:|---:|
| Frontend API total (includes teardown) | 20.620 [19.455–23.300] | 20.144 [19.213–20.531] |
| Module initialization | 8.714 [7.687–9.289] | 7.559 [7.486–8.335] |
| Actual stock frontend compile/analyze | 9.967 [9.869–11.554] | 9.834 [9.816–10.585] |
| AST export/packing | 0.028 [0.026–0.051] | 0.027 [0.026–0.034] |
| Zig validation/copy callback | 0.004 [0.004–0.004] | 0.002 [0.002–0.002] |
| Module shutdown | 1.899 [1.858–2.388] | 1.955 [1.854–2.344] |
| Native provider ready (both functions) | 5.061 [4.821–5.530] | 0.065 [0.059–0.081] |
| LLVM target/JIT/module setup | 0.424 [0.378–0.448] | — |
| LLVM IR lowering/verification | 0.051 [0.045–0.053] | — |
| LLVM O3 pass pipeline/verification | 2.253 [2.122–2.323] | — |
| LLVM ORC install/lookup | 2.332 [2.275–2.708] | — |

ZJIT ready includes IR generation, validation, native codegen and mapping; no inferred internal split. Frontend total also includes Program/ModuleGroup destruction; process wall includes library load, driver, execution and output/teardown; medians of subphases need not sum. Stock compiler/API scopes are different; don't subtract process medians to infer missing phases.

**Artifact bytes and dependencies:**

| File | Bytes |
|---|---:|
| Own LLVM host executable | 424,888 |
| Own ZJIT host executable | 628,520 |
| Thin optimized frontend adapter | 114,632 |
| Shared upstream compiler core, required by both | 44,561,688 |
| Shared upstream runtime, required by both | 19,800,224 |
| Installed LLVM shared library required by own LLVM | 152,982,464 |
| Stock CLI stub / main shared library | 36,600 / 142,984 |
| Stock copied LLVM.dll | 152,982,464 |

`otool -L` shows own LLVM host needs installed LLVM and the shared adapter; own ZJIT host needs only `libSystem` and shared adapter. Adapter/core/runtime linkage together does not include LLVM. The source-only frontend path has no stock emitter load. LLVM has other package dependencies; stock CLI also loads runtime/module assets. The listed files/hashes/linkage are not entire standalone deployment footprint or RSS, and the own hosts are not standalone native executables; no AOT size advantage is claimed. Raw ZJIT machine code 84/144 bytes for the two kernels, not process/file size.

## Decision

JIT latency is the first demonstrated meaningful opportunity. Keep the own LLVM path as the current warm-throughput baseline and explore ZJIT as a low-latency tier; investigate actual U32 native width/mask and register allocation costs before claiming warm gains, and install the exact upstream `Context` dispatch for representative benchmarks next. Expand effects, general CFG, coverage and compatibility with explicit strict/hybrid accounting. Measure cached stock DLL cold/warm and larger programs/ABI before generalizing. A new AOT remains conditional; this result is not an AOT comparison. ZGC remains separate and unlinked.

Follow-on [[CONTEXT_DISPATCH|V4 functional Context dispatcher]] verifies the actual upstream Context installation and restoration for both providers in the static Debug adapter. It does not change this earlier Release plain-host comparison or establish same-Context Release timing; prebuilt dynamic stock instrumentation symbols remain unavailable.
