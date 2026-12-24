---
title: "Actual matched Release Context-installed JIT comparison"
tags:
  - zdaslang
  - research
---

# Actual matched Release Context-installed JIT comparison

**Verified 2026-12-03 on Apple M3 Max arm64/macOS 27.0.1, Zig 0.17.1, installed LLVM 22.1.8, exact Daslang `354993026c249ba1c13dd4393b54e34681777951` and ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`.** This supersedes only the Release Context availability blocker in [[CONTEXT_DISPATCH]]; previous functional Debug and external plain-host measurements remain distinct.

## Bounded static Release build and real integration

The exact prior isolated Release build had 85 compiler-core C++ object targets absent; the runtime/URI archives already existed. Authorized one `libDaScript` target build at nice15/jobs2 with own scratch growth cap3GiB, time cap5min, disk reserve25GiB and load1/5min<20 (poll own subprocess and terminate only its process group if cap violated). It completed successfully in 97.4s, own scratch growth156.9MiB, free30.3GiB, load1/5min always<8. No installs/downloads, upstream tracked source unchanged. Result static compiler core84,622,512 bytes; existing static runtime35,721,808 bytes. The thin adapter with `ZDAS_STATIC_CONTEXT_DISPATCH=ON` compiled one Release -O3 TU, linked those matching static archives+URI and Threads, no duplicate dynamic stock runtime or private symbol lookup. The same option refuses if complete prebuilt archives absent rather than building upstream. Its default dynamic snapshot-only mode stays intact.

Actual adapter dylib has no dynamic stock runtime/core or LLVM dependency, only libc++ and libSystem. The two ReleaseFast Zig timing executables share this adapter; LLVM host links LLVM22; ZJIT host only libSystem+adapter, no LLVM branch/fallback. Full static core/runtime archive bytes are build inputs, not additional separate runtime deployment files.

### Separate functional Release gates

Both Release adapter + ReleaseFast functional probe providers pass the previously documented V4 gates:
- hybrid: requested4 eligible3 fallback1, builds3 installs3, eval156 invoke156 fallback104 CMRES3 caller52 wrapper471 restores3 restored checks208;
- strict unsupported status3 with zero builds/installs, deliberate second-builder failure status5 with zero installs and one mapping owned then released;
- exact new Context benchmark fixture: two native kernels installed, eval132/invoke132, CMRES2, two stock markers and 16 independent checksum rows, wrapper282, restores2 and 132 ordinary interpreter results after restore. Actual stock caller remains interpreted. All before Zig releases code. No concurrency/general ABI support.

These separate functional processes use existing LLVM functional ORC profile for parity. The distinct timed LLVM lane uses the host CPU/features with LLVM codegen aggressive/default<O3>; SSA/IR verification before and after optimization, separate ORC instance each function. ZJIT uses the existing measured observation-only masks (not the opt-in hoist). No interpreter oracle in timed processes; that avoids counting 132 pre/post interpreted calls or priming the hot kernels as startup work.

## Truly matched interpreted caller route

New fixture `benchmarks/scalar_branch_context.das` has **identical two kernel bodies, seeds, 100k iterations, eight batches, stock in-language timers, source call sites and output checksums** as earlier `scalar_branch.das`. Its only functional changes are stock `[no_jit]` annotations on both `main` and `run_benchmark` and an explicit marker for their actual runtime tier. The pinned [no_jit builtin](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/builtin/module_builtin_runtime.cpp) lets the stock direct JIT compile **exactly two** functions while the same in-language main/driver stay interpreted in both stock and own lanes. Every run requires:

```text
ZDAS_TIER|true|true
ZDAS_CALLER_TIER|false|false
```

No source wrappers are reimplemented externally. Own timed V4 entry prepares the exact analyzed strict two kernels, creates actual stock SimFunction objects, confirms interpreted caller/driver, builds both entries before publication, installs via real stock helpers, runs exactly stock main in Context, checks eight calls per native wrapper, verifies exact node/flags restore for both and destroys Context before returning/disposing native mappings. Own marker `ZDAS_CONTEXT_TIER|llvm|2|2|16` or zjit variant requires install2/restore2/wrapper16. The same interpreted caller/Context rail is much closer to stock than earlier external C-call benchmark; native entry bodies still differ (own C++ adapter thunk and scalar i64/U32 ABI vs stock generated native vec4f ABI), and static adapter vs stock dynamic CLI/library bootstrap are not identical executables. Those are real measured integration overheads/differences, not erased by claiming totally identical implementations.

Three alternating fresh-process trials rotate stock, own LLVM and own ZJIT order at nice15, stock -no-module-cache/-jit-no-cache/--jit-opt-level=3. Per-process loader env, no OS cache flush. Load 4.92/5.71 at start and 5.46/5.78 at end, no other agent compile during trials; no fixed affinity, thermal control or proof of entirely idle host. 144 independent timed checksum rows across 9 successful runs, plus 16 in separate stock logging-only attribution; two validator tests passed wrong-tier, duplicate/wrong-phase, partial-restore negatives. Stock dry-run (prepare without main) and compile-only (frontend/CLI) separately measured each trial. Own C++ phase timings separately measure frontend/export/simulate/provider/installation/main/restore/Module shutdown, actual source timers measure kernels. No in-process stock attribution logging in timing runs.

## Observed results (median of 3, min–max)

| Scope | Stock no-cache JIT | Own LLVM O3 Context | Own native ZJIT Context |
|---|---:|---:|---:|
| Fresh process wall (ms) | 2489.854 [2340.529–2651.058] | 62.612 [57.456–62.830] | 37.841 [33.471–37.860] |
| Scalar warm (µs per100k) | 116.584 [113.584–119.250] | 121.084 [113.625–127.375] | 140.000 [123.375–153.750] |
| Branch warm (µs per100k) | 170.167 [166.334–180.000] | 182.250 [166.750–193.000] | 352.708 [321.625–407.625] |

Warm is median of seven warm samples per process then median of three within-process medians. Own LLVM and stock warm ranges overlap; no proven warm advantage. ZJIT warm is slower on this fixture (~1.20× scalar and ~2.07× branch time). Own fresh-process workload time is much lower (~40× LLVM/~66× ZJIT versus this **uncached** stock JIT CLI), but this is two supported kernels with interpreted wrappers, not whole compiler/language superiority, stock cache-hit performance, or model of general startup. Stock -dry-run median2543.356ms [2376.880–2745.289], compile-only42.830ms [41.377–46.321].

**Own measured phases, median [min–max], per process for both functions (ms unless indicated):**

| Phase | LLVM O3 | ZJIT |
|---|---:|---:|
| Module init | 8.232 [7.635–8.535] | 8.540 [7.223–8.578] |
| Analyze actual frontend | 10.376 [9.510–10.460] | 10.615 [9.356–11.480] |
| Export | 0.038 [0.030–0.040] | 0.031 [0.031–0.044] |
| Stock simulation/ABI checks | 0.493 [0.441–0.648] | 0.451 [0.435–0.542] |
| Provider callback (ingest + lower/compile/map) | 7.004 [5.905–7.590] | 0.058 [0.055–0.069] |
| Install actual Context entries (µs) | 1.416 [0.917–2.208] | 0.750 [0.500–0.792] |
| All source main/driver/kernel calls and in-language output | 2.512 [2.288–2.600] | 3.996 [3.619–4.533] |
| Restore (µs) | 0.292 [0.208–0.417] | 0.125 [0.125–0.208] |
| Module shutdown | 1.614 [1.599–2.163] | 1.391 [1.365–1.694] |

Whole process includes loader, setup/Context teardown, output, release and uninstrumented gaps; do not sum medians or infer missing phase by subtraction across separate processes. Stock logging-only source copy with `options log_compile_time = true`, `DAS_LOG_LEVEL=info` confirmed **exactly two functions O3** at 7.572ms codegen (plan0.924ms; emitter load1802.828ms; hash1.179ms, init0.379ms, declare0.069ms, irgen0.452ms, optimize2.724ms, install2.760ms). Reported full source compile0.546156s including module/bootstrap attribution; simulation1.811856s including emitter. This is a separate logging run, not a subtraction from the three timing samples. The large cold opportunity still comes predominantly from avoiding stock script emitter bootstrap, not proven faster LLVM machine code generation.

Artifact actual bytes: own LLVM host425,176, ZJIT host628,600, static-linked adapter57,676,504 (includes necessary compiler/runtime). For comparison stock CLI stub36,600, dynamic compiler44,561,688/runtime19,800,224; stock main/shared LLVM/module assets also required, no total footprint or AOT size comparison. Installed LLVM dylib additional dependency only on own LLVM and stock JIT; no LLVM link in ZJIT native lane/adapter.

## Reproduce (existing pinned stock Release artifacts)

```sh
# One separately authorized bounded static compiler build; no downloads.
nice -n 15 cmake --build /isolated/stock-release-build --target libDaScript --parallel 2
cmake -S frontend/prebuilt_release -B /isolated/static-context-adapter -G Ninja \
  -DZDAS_UPSTREAM_DIR=/existing/pinned-stock-release-root \
  -DZDAS_RELEASE_BUILD_DIR=/isolated/stock-release-build -DCMAKE_BUILD_TYPE=Release \
  -DZDAS_STATIC_CONTEXT_DISPATCH=ON
nice -n 15 cmake --build /isolated/static-context-adapter --target zdaslang_frontend --parallel 1
export ZIG_LOCAL_CACHE_DIR=/isolated/zig-cache
export ZIG_GLOBAL_CACHE_DIR=/isolated/zig-global-cache
nice -n 15 zig build benchmark-context -j1 -Doptimize=fast -Dzjit-provider=true \
  -Dllvm-config=/existing/llvm22/bin/llvm-config \
  -Dcontext-benchmark-adapter-dir=/isolated/static-context-adapter/bridge-lib \
  --prefix /isolated/context-hosts
python3 benchmarks/context_vs_stock.py --upstream /existing/pinned-stock-release-root \
  --stock-build /isolated/stock-release-build --adapter /isolated/static-context-adapter/bridge-lib/libzdaslang_frontend.dylib \
  --bin-dir /isolated/context-hosts/bin --llvm-runtime-dir /existing/llvm22/lib \
  --out /isolated/new-report --trials 3
```

Functional Release gate: `zig build -j1 -Doptimize=fast -Dzjit-provider=true -Dcontext-dispatch=true -Dfrontend-library-dir=/isolated/static-context-adapter/bridge-lib -Dllvm-config=/existing/llvm22/bin/llvm-config --prefix /isolated/context-functional`, then run `zdaslang-dispatch-probe llvm|zjit loop <pinned-root> benchmarks/scalar_branch_context.das` and scalar hybrid/strict-refusal/build-failure as in CONTEXT_DISPATCH.md. The timed comparison uses the separate host as above.

Canonical complete raw report SHA-256 **`db353c0f0fc7c5663b4af8b5b85475f05efdc3bd86dd6af4c4733fe42f1d6810`**, retained local scratch report JSON and raw logs; no absolute local paths committed. Report exact process medians ns 2489853917 stock, 62611959 own LLVM, 37840958 own ZJIT. These are the actual matched Context run, not earlier external host timing or smoke samples.

**Decision:** keep JIT latency tier hypothesis grounded in matched Context evidence; LLVM remains near stock throughput and ZJIT faster to prepare but slower warm in this workload. Next coverage/tier decisions require representative larger source workloads and stock cache-hit/miss checks with equivalent support; no general JIT speed claim, no source ZGC execution, no AOT superiority.
