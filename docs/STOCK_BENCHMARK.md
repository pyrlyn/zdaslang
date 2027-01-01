---
title: "Stock upstream baseline before choosing AOT"
tags:
  - zdaslang
  - research
---

# Stock upstream baseline before choosing AOT

The pinned upstream already has an interpreter, LLVM JIT with DLL/object/AST caching, uncached in-memory JIT, direct LLVM native executable/library AOT, and a C++ AOT generator. We must measure those stock paths before deciding whether to replace any AOT backend. Our current Bridge V1 compiles pure, two-argument U32 expression DAGs; [[BRIDGE_V2|V2]] supports one pure tail conditional. [[BRIDGE_V3|V3]] adds a narrowly structured loop for the exact stock benchmark kernels and mixed I32/U32 public signature; its functional Debug proof is not yet a comparable Release benchmark. Do not time a fallback, or compare raw tiny native expression bytes against a full standalone program.

## Reproduce on macOS/Linux

Use a *disposable tracked-clean checkout* at [`354993026c249ba1c13dd4393b54e34681777951`](https://github.com/GaijinEntertainment/daScript/tree/354993026c249ba1c13dd4393b54e34681777951). Upstream CMake writes binaries, libraries and generated data under its source root. Use an already-installed LLVM 22.1.x development package (upstream requests 22.1.5); no CMake downloads or new dependencies. Record the actual LLVM, clang, host, CPU, power/thermal state, and competing workload. Run sequentially with an idle machine when collecting decision-quality measurements.

```sh
ROOT=/absolute/disposable/pinned/upstream
BUILD=/absolute/new/stock-release-build
cmake -S benchmarks -B "$BUILD" -G Ninja \
  -DZDAS_UPSTREAM_DIR="$ROOT" -DCMAKE_BUILD_TYPE=Release \
  -DLLVM_DIR=/existing/llvm22/lib/cmake/llvm \
  -DCMAKE_INSTALL_PREFIX="$BUILD/not-installed"
# Build official stock CLI and static runtime, NOT everything in the upstream repository.
nice -n 15 cmake --build "$BUILD" --target daslang libDaScript_runtime --parallel 2
python3 benchmarks/stock_tiers.py --upstream "$ROOT" --build "$BUILD" \
  --out /absolute/new/benchmark-output --trials 3 \
  --llvm-runtime-dir /existing/llvm22/lib
```

The wrapper enables LLVM and tree-sitter (the pinned `utils/CMakeLists.txt` references `tree_sitter_daslang` even with tests disabled), turns off unrelated optional SDKs/examples, uses pinned stock Release `-O3` / assertions off, sets worker limit 2, and disallows FetchContent downloads. Dynamic CLI links the normal upstream tool/runtime; generated C++ standalone hosts link the upstream static runtime, matching the zero-parse C++ integration contract. `-exe` requests static linking; `-lib` emits a normal shared C library. These are explicit differing linkage policies, not a fair ship-size ranking until dependencies are accounted for. Optional `--llvm-runtime-dir` scopes the installed LLVM package dependency path to benchmark subprocesses only. On this Mac, upstream copied `LLVM.dll` without its Conda `libxml2.16.dylib` dependency; a direct loader test failed normally and succeeded with process-local `DYLD_FALLBACK_LIBRARY_PATH` pointing at the existing LLVM lib directory. No loader/system setting modification.

## Workload and gate

`benchmarks/scalar_branch.das` uses two real no-inline U32 kernels, each 100,000 dependent steps:

- arithmetic recurrence (add/multiply/wrap), and
- data-dependent unsigned comparison/branch, with different recurrence in each arm.

Eight distinct seeds are used per process, with one labeled first call (not process startup) and seven warm calls. The internal timer encloses a whole kernel, no printing; every result is checked against independent Python modulo-2^32 recurrence, all sixteen rows required exactly once. The `main` emits actual runtime `is_jit_function` markers for both workers: interpreter requires `false|false`; timed JIT processes and the attribution run require `true|true`, so interpreted fallback fails the harness. AOT lanes run emitted native executable or generated C++/C hosts, fail on missing artifact, nonzero exit, wrong output or missing case. The `-lib` host includes the actual generated C header before compiling (not a guessed FFI signature).

Separate report scopes:

1. **Compile-only:** fresh process invocation, AST cache disabled. Raw `-log-compile-time` logs capture actual upstream parse, infer, optimize/macro phase detail independently of timing runs; inspect rather than subtracting unrelated wall times.
2. **Prepare/first use:** `-dry-run` interpreter and no-cache JIT wall time (including startup and simulation); separate JIT attribution logs include upstream plan/IR/optimization/emit/install timings. In this pin inner emitter timings additionally require `options log_compile_time = true` on the separate logging-only copy and `DAS_LOG_LEVEL=info`; timed source remains unchanged. Whole-process executable durations and first kernel timings are separately retained. `-jit-no-cache` is an in-memory baseline, not stock default cached DLL warm-start; [[#Cached starts, edits and a larger workload]] covers those.
3. **Warm execution:** one process, seven samples per kernel plus first call, median stored; same workload, independent correctness for every sample. C `-lib` host measures outside the C ABI (includes its context call), other tiers use the same timer inside Daslang. Keep these boundaries labeled rather than interpreting call overhead as backend speed.
4. **AOT build:** each trial fresh output path, upstream direct `-exe` and `-lib` at LLVM O3; C `-lib` host compile/link separate; stock `-ctx` C++ generation, CMake configure and fresh C++ host/generated translation-unit compile+link separately measured. Prebuilt stock tool/runtime build excluded, analogous to already installed compiler overhead.
5. **Output size:** each executable/shared library/generated header/source/host gets file bytes and SHA-256; linked dependencies and upstream runtime library bytes recorded separately. File size is not deployment footprint, debug sections, RSS, or machine code size; collect self-contained dependency packages separately before making relative claims.

The harness preserves raw logs/artifacts and incremental JSON for each successful/failed command. It uses a new scratch output directory, no global caches are flushed; rotating process order reduces but does not eliminate thermal or shared-machine noise. Timings without complete correctness/dispatch gate are **not** results. Release stock cold-start vs cached DLL or `-lib` vs static executable must be labeled, not conflated. One smoke trial validates the harness; at least three paired trials plus spread (preferably 10+ on idle hardware) for useful performance decisions. Repeat on native Linux/macOS x86-64/arm64 as available before portability claims.

## Cached starts, edits and a larger workload

`stock_tiers.py` runs the JIT without its DLL cache. `stock_cache.py` takes the same build and measures the default path, in which the JIT writes a DLL named by its content to `.cache/daslang/` under the working directory. **It has no results yet:** they need a quiet machine with the Release build and LLVM 22.1.x.

```sh
python3 benchmarks/stock_cache.py --upstream "$ROOT" --build "$BUILD" \
  --out /absolute/new/cache-output --trials 3 \
  --llvm-runtime-dir /existing/llvm22/lib
```

Each sequence has a new directory, so it starts with an empty cache and touches no other one. All runs of a sequence use the same source path, because upstream derives the cache folder from it.

| Step | Source | DLL cache must |
|---|---|---|
| `cold` | original | miss |
| `warm` | original | hit |
| `edit` | one constant changed | miss |
| `edit-warm` | the same edit | hit |
| `revert` | original again | hit the first DLL |

- **Provenance.** The harness compares the DLL files before and after each run. A miss is exactly one new file with all others kept. A hit is no change in name, content or modification time. Anything else stops the run. One untimed `proof-*` sequence per workload also turns on upstream's info log and requires that it names the same event and the same DLL.
- **Object cache.** After an edit upstream links unchanged modules from a per-module object cache, which is on by default. The proof rows record how many partitions came from it.
- **Stale code.** The edit changes the checksums, so code from the wrong DLL fails the independent Python oracle.
- **Cache policies.** `dll` turns the AST module cache off and isolates the DLL cache. `dll-ast` uses both, as the stock tool does without flags. The harness does not prove AST cache hits.
- **Workloads.** `kernels` is `scalar_branch.das`. `large` is generated by `large_workload.py`: 8 modules with 264 functions in about 3,400 lines (integer recurrences, branches, arrays and a struct), each result checked by its oracle. The edit changes one constant in one module.
- **Uncached lanes.** Every trial also runs both workloads in the in-memory JIT and in the interpreter.
- **Self-tests.** After the timed runs, upstream's `tests/language` and `tests/jit_tests` run as correctness probes, interpreted and with `-jit`. `report.json` lists the exit code, the counts and the names of failed tests. A failure there is a result and does not stop the harness. Choose other paths with `--self-test`.
- **Machine.** `report.json` holds the CPU, the number of logical CPUs and the load average before and after the timed runs. Discard a report whose load shows competing work.

The OS page cache is not flushed, so `cold` means an empty Daslang cache and not a cold disk.

## Verified stock Release results, 2026-12-03

Apple M3 Max, 64 GiB RAM, 16 logical CPU, macOS 27.0.1 (26A434), Apple clang 21.0.0, installed LLVM 22.1.8, pinned upstream Daslang 0.6.6. Official stock CLI and static runtime build completed in 261.487 s with two low-priority jobs, without network fetch/install. The first configure with tree-sitter disabled exposed the pinned CMake utility dependency; enabling it fixed the graph. Initial generated C++ host link failed because the benchmark wrapper lacked stock `-fno-rtti`. The host now uses the same Release no-RTTI/default runtime profile and successfully links, with no changes to upstream. Source checkouts remained tracked-clean.

Seven validator regression tests pass. The functional Debug smoke passed sixteen stock interpreter checksums (no Debug timings counted). A fresh Release smoke then passed all five tiers. The following **three** fresh paired Release trials completed successfully with all 240 independent checksum checks (5 tiers × 3 trials × 16 cases), plus 16 in the logging-only JIT attribution run. All interpreter tier markers were `false|false`; all uncached JIT tier markers were `true|true`. The source, fixture, compiler/runtime hashes, raw logs, stage samples, generated artifacts and linkage were retained in the isolated output directory. Report JSON SHA-256 `82f943003255f4b52648b3f424fae4b1aec372741dc79bc04ab382e31bbe9c8f` (local paths included, not committed). The machine was not proven idle throughout; jobs were coordinated with the other project workloads and run at low priority. No OS cache flush or system setting changes. These are descriptive baseline observations, not decision-grade performance superiority.

### Process wall time (ms, median of 3; min–max)

| Scope | Median | Range |
|---|---:|---:|
| Compile-only, module cache disabled | 43.5 | 38.5–47.1 |
| Interpreter prepare (`-dry-run`) | 41.0 | 39.8–43.4 |
| Interpreter full process | 55.7 | 53.9–61.0 |
| Uncached LLVM JIT prepare (`-dry-run`) | 2625.7 | 2615.6–2763.9 |
| Uncached LLVM JIT full process | 2689.2 | 2683.6–2728.9 |
| Static LLVM `-exe` full process | 226.3 | 218.1–441.2 |
| C++ standalone AOT full process | 296.9 | 242.7–301.1 |
| Native `-lib` C host full process | 382.6 | 371.4–441.2 |

Full processes include executable/library load, initialization, the same 16 kernels, print/teardown; not a pure startup timer. The newly linked artifacts' first launches have substantial variation. Do not subtract independently timed compile/prepare values to infer stage cost. Separate upstream instrumentation below attributes actual phases directly.

### Warm kernel execution (µs / 100,000 steps)

Each row is the median of the three within-process seven-sample medians. Ranges are their min–max, not statistical confidence intervals.

| Stock tier | Scalar median [range] | Branch median [range] |
|---|---:|---:|
| Interpreter | 419.8 [378.6–429.8] | 915.2 [784.1–989.5] |
| LLVM JIT, in-memory O3 | 118.8 [116.1–121.0] | 171.9 [170.1–175.8] |
| LLVM `-exe` static O3 | 133.3 [133.1–212.7] | 208.2 [180.1–318.8] |
| C++ standalone AOT | 169.2 [118.5–174.3] | 257.5 [177.3–257.6] |
| LLVM `-lib` via generated C ABI | 125.0 [108.0–137.0] | 183.0 [168.0–205.0] |

The `-lib` row times the call from C, including context/C ABI dispatch; other rows time inside the same Daslang script. The warm LLVM JIT scalar/branch loops already execute quickly, while the JIT full-process startup is expensive. The later V3 provider supports these exact structured loops functionally but has not been measured under comparable Release conditions and is excluded from the table. Median first kernel timings are retained separately (interpreter 383.7/883.8 µs, JIT 111.6/167.0 µs, static exe 129.3/190.9 µs, C++ AOT 169.6/274.7 µs, C lib 162/242 µs); the first call is *after* each tier has prepared code/context.

### Frontend and JIT attribution (separate instrumented runs)

Plain compile-only upstream aggregate: 9.941 ms (parse 2.503, infer 1.902, optimize 2.166, remaining module resolution and other activity). This excludes process startup and module scan. Direct JIT with a logging-only source copy: total frontend compile 559.483 ms, JIT plan 1.114 ms, emitter load **2313.251 ms**, then actual four-function LLVM O3 codegen **22.250 ms** (IR generation 1.029, optimization 5.577, install 13.654, IR/module preparation and remaining phases; no object emit/link on the in-memory path). The upstream aggregate simulate time was 2337.216 ms; total process 2954.266 ms in that instrumented run. These are overlapping reported scopes, not additive wall-time components. The phase logging was actually observed, not obtained by differencing process timers.

This suggests a concrete JIT target: remove/reduce the Daslang emitter bootstrap/load for already-analyzed eligible functions through our Zig provider while reusing the frontend. The current in-memory ZJIT and LLVM implementations on tiny expression DAGs demonstrate correctness but have not yet measured an equivalent source/context workload. Avoid spending time on a broad speculative rewrite of mature LLVM optimizations before measuring the simpler integration opportunity.

### AOT build stages and outputs

| Stage | Wall median (ms) | Min–max (ms) |
|---|---:|---:|
| LLVM static `-exe` frontend+codegen+link | 2950.8 | 2841.9–3139.0 |
| LLVM shared `-lib` frontend+codegen+link | 2834.6 | 2783.4–2886.5 |
| Generated-header C host compile+link | 64.3 | 62.5–84.3 |
| C++ standalone `-ctx` source/header emission | 1167.7 | 1144.4–1168.0 |
| C++ host CMake configure | 1336.2 | 1299.5–1348.3 |
| Fresh C++ host/generated source compile+link | 1352.3 | 1337.2–1407.8 |

Exact file bytes, constant across the three trials:

| Artifact | Bytes |
|---|---:|
| LLVM static executable | 18,795,696 |
| LLVM executable intermediate object | 21,488 |
| LLVM shared C library | 52,064 |
| C-library generated header | 4,391 |
| C-library intermediate object | 27,504 |
| C-library host executable | 34,080 |
| Required upstream dynamic runtime for shared C library | 19,800,224 |
| C++ standalone generated source | 23,837 |
| C++ standalone generated header | 5,430 |
| C++ standalone static executable | 6,809,960 |

`otool -L` shows the two static executables require only OS-provided `libSystem` and `libc++`; the tiny shared C library additionally requires the upstream dynamic runtime and its host needs that library. Thus the shared C library's 52 KiB is not a standalone package size. The stock LLVM and C++ executable sizes reflect different link/dead-strip and runtime setup, not just machine code quality. Stock C++ AOT already yields a compact self-contained output on this fixture. A better **new** AOT remains unproven; keep it conditional on a comparable workload, linkage and correctness contract. Prioritize JIT integration/coverage and latency, noting stock cached-DLL startup still needs separate measurement.

Next: the verified [[BRIDGE_V3|V3 structured CFG/SSA loop]] passes stock interpreter parity; measure equivalent loops with a matching Release adapter and labeled host/context timing boundaries when capacity permits. Only compare equivalent supported workload plus context boundary. ZGC remains a separate explicit managed-object compatibility investigation ([[ZGC_CONTRACT|contract]]), not part of these pure scalar timing lanes. Use full upstream broad benchmarks (notably `benchmarks/core/jit_aot`) later, after support grows.

Follow-on: [[OWN_RELEASE_BENCHMARK|first own-vs-stock V3 Release comparison]] now measures the exact kernels through our own LLVM and native ZJIT hosts; this separate report preserves the different external host/stock Context boundary and no AOT claim.
