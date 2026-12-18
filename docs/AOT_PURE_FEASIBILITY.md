---
title: "Source-derived pure V3 LLVM AOT library feasibility"
tags:
  - zdaslang
  - research
---

# Source-derived pure V3 LLVM AOT library feasibility

**Verified 2026-12-03, Apple M3 Max arm64/macOS 27.0.1, Zig 0.17.1, LLVM 22.1.8, exact upstream Daslang `354993026c249ba1c13dd4393b54e34681777951`.** This is a narrow two-kernel comparison of library construction and pure computation, not full-language AOT or a replacement decision. No changes to stock source, ZJIT/ZGC, main or normal CLI defaults; one small existing Release LLVM benchmark host build, no upstream rebuild.

## Equivalent work, different ABI contracts

`benchmarks/scalar_branch_aot.das` is the exact two pure V3 kernel declarations of the prior matched loop benchmarks, removing only fio import and main/benchmark wrapper. Python asserts source equality to the original declarations. Both lanes compile this same actual analyzed source and use identical recurrence, inputs, output verification, O3 class optimization and host target (stock internal target flags/pass config may differ). No synthetic arithmetic substitution, no frontend rewrite or hand-coded native body.

- Stock actual upstream CLI `-lib -lib-export-all -no-module-cache -- --jit-opt-level=3` produces a real Mach-O library, object file and **generated C header** (used unmodified by C host). Header has the two kernel exports plus full instance create/destroy/last_error/shutdown_runtime API. Stock Context/heap/global/error handling remain real, even though these kernels are pure and no program initializes heap state. Logging confirms two generated native exports.
- Own existing snapshot-only Release adapter compiles/type-checks exact source with pinned stock compiler, extracts and validates the same V3 typed records as the native JIT. Zig invokes shared `lowering.addLoop` on actual owned records, constructs verified LLVM module, host CPU/features aggressive codegen PIC with default<O3>, verifies after passes, calls LLVMTargetMachineEmitToFile object emission, then external clang links the object into a new dynamic library. The pure direct C ABI is exactly U32(U32,I32) for each function; `nm -gU` verifies the object has only its two intended exports. The checked-in direct header describes that verified ABI; it is **not** the stock generated Context ABI and not an interchangeable implementation of it.

Common `benchmarks/aot_kernel_host.c` C11 -O3 uses actual stock generated header for stock lane, direct header for own. Both wrap the same calls with the same monotonic external timer, never log/verify inside timer; stock last_error is checked outside. Stock creates/destroys real library instance+runtime, own is a stateless direct call (dummy non-null marker, no allocation). This difference is intentional feasibility scope, **not proof of equivalent runtime packaging or lifecycle coverage**. No general exported pointers, strings, structs, exceptions, global initializers/finalizers, stock heap, Context services, full source main or AOT executable support in own lane. No ZGC, no native ZJIT AOT in this slice.

## Verified actual boundary and timing results

Three alternating fresh-build and run trials A/B, B/A, A/B, each creates distinct object/library/header/host output. Actual stock -lib and own object/link separate library build phases; C host compile/link separate for both; separate fresh boundary and timed host processes. Low priority15, upstream workers2, load6.75/5.33 at start and5.91/5.23 at end, no agent build overlap during measurement, no OS cache flush, fixed affinity/thermal state not controlled. All 66 V3 seed/bound pairs per function (including 28 nonpositive and 10×100k) checked against independent Python modulo-2^32 recurrence in each boundary process: **792** checked outputs (132 × two lanes × three builds). All 16 checksum rows per fresh timed process independently verified: **96** more. Three validator tests cover wrong/duplicate/missing verification input, object marker and phase labels. All runs pass.

| Actual measured median [min–max] | Stock -lib / generated Context API | Own pure direct LLVM AOT |
|---|---:|---:|
| Library build wall (ms) | 3085.127 [3031.728–3359.244] | 114.465 [101.508–288.230] |
| C host compile/link (ms) | 95.249 [91.313–107.352] | 87.958 [78.201–91.586] |
| Fresh timed host wall (ms) | 12.850 [12.087–16.405] | 7.833 [7.608–8.987] |
| Host library-instance setup (ms) | 3.013 [2.963–3.109] | below timer resolution |
| Host teardown (ms) | 0.868 [0.855–0.879] | below timer resolution |
| Scalar warm (µs/100k) | 106 [106–106] | 118 [114–121] |
| Branch warm (µs/100k) | 159 [159–159] | 179 [169–183] |

Warm = median of seven warm calls per process, then median of three within-process medians; clock values in this host showed 1µs quantization. Own runtime wall is lower mainly because it has no Context setup/teardown; its actual warm computation is **slower** (~11% scalar/~13% branch) on these runs. Do not claim a faster generated kernel or general AOT execution advantage. Stock wrapper/native ABI and own direct ABI differ; this is same work, not identical packaging contracts. Own library construction = fresh emitter process plus external library link for each paired trial (not median sums). Fresh emitter outlier242ms is retained; no universal cold speed claim.

Own measured phases (median [min–max], milliseconds per two functions):

| Phase | Own |
|---|---:|
| Object-producing whole process | 66.367 [50.661–242.093] |
| External shared-library link | 48.098 [46.138–50.847] |
| Full frontend snapshot API (includes init/teardown) | 15.472 [14.221–15.489] |
| Stock actual analyze phase | 4.195 [3.929–4.325] |
| Export | .036 [.036–.052] |
| Zig ingest/copy | .0019 [.0017–.0021] |
| LLVM target setup | .194 [.164–.195] |
| Lower/verifier | .072 [.066–.074] |
| O3 passes/verifier | 2.442 [2.150–2.588] |
| Emit object | 2.345 [2.132–3.433] |

Stock separate logging-only AOT attribution: actual two functions O3 in66.244ms codegen, planner.929ms, emitter load2415.369ms, IR generation1.216ms, optimize4.167ms, emit-object6.309ms, link52.786ms. Full source/module compile.546181s, simulation including emitter2.483065s. Stock large cold gap is predominantly bootstrap overhead, not proof our LLVM generated code is better. Link phases are at the same order of magnitude. No direct subtraction between separate logging and timed samples.

## Explicit artifact closure, not footprint claim

All three trial sizes identical. Actual on-disk bytes:

| Artifact | Stock | Own |
|---|---:|---:|
| Emitted object | 6,120 | 552 |
| Header (generated vs direct declaration) | 4,174 | 393 |
| Linked shared library | 34,928 | 16,848 |
| C host executable | 34,104 | 33,704 |
| Additional non-system runtime dylib required | 19,800,224 | none |
| Library+host+required non-system runtime files | 19,869,256 | 50,552 |

Stock library links `liblibDaScriptDyn_runtime.dylib` + system libc++/libSystem; runtime links system libraries. Own library links only system libSystem, no compiler/runtime/LLVM dependency; pure stateless object requires no runtime. The own emitter executable425,944 bytes, existing adapter114,632 bytes, corresponding compiler core/runtime+LLVM build dependencies are **build-time**, not shipped in own pure library. Stock CLI stub and stock compiler/emitter also required at build time. No claim of reproducible relocatable stock deployment packaging, full filesystem/RSS closure or size advantage for programs requiring runtime services. Stock's complete Context/error/lifecycle library ABI is the service being omitted, not equivalent functionality for free.

Canonical raw report SHA-256 **`ce09f190adcba14bbfba290a28785f6660dd64262d18d0b8f7674d9bb3649c90`**, includes actual artifact hashes, dependency listings, individual timings and validation counts. Raw local scratch paths/logs not committed.

## Reproduce using existing pinned Release artifacts

```sh
# Existing Release dynamic snapshot adapter from OWN_RELEASE_BENCHMARK.md;
# no static Context rebuild or stock library installation for this slice.
export ZIG_LOCAL_CACHE_DIR=/isolated/zig-cache
export ZIG_GLOBAL_CACHE_DIR=/isolated/zig-global-cache
nice -n 15 zig build benchmark-providers -j1 -Doptimize=fast -Dzjit-provider=false \
  -Dllvm-config=/existing/llvm22/bin/llvm-config \
  -Dbenchmark-adapter-dir=/existing/release-adapter/bridge-lib --prefix /isolated/aot-probe
python3 benchmarks/aot_vs_stock.py --upstream /existing/pinned-stock-root \
  --stock-build /isolated/stock-release-build \
  --emitter /isolated/aot-probe/bin/zdaslang-loop-bench-llvm \
  --adapter /existing/release-adapter/bridge-lib/libzdaslang_frontend.dylib \
  --llvm-runtime-dir /existing/llvm22/lib --out /isolated/new-report --trials 3
```

Object emission is an explicit probe-only `--emit-object <new-scratch-path>` argument to the existing LLVM benchmark executable. Normal experimental `zdaslang run` remains JIT only. The source must contain the exact supported V3 shapes (snapshot exporter rejects unsupported before output object); header is limited to these two direct pure functions. No default AOT or automatic tier threshold.

**Decision:** actual source-derived stateless library emission is feasible and attractive for a narrow pure C ABI export use case (small closure and lower uncached build/start overhead), but it delivers less functionality and slower warm kernels than this stock library baseline. It does **not** justify replacing whole stock AOT. Prioritize JIT coverage; if AOT expansion is desired, require matched Context-compatible lifecycle/ABI, representative larger libraries/executables, exact dependency closure and stock alternatives (including C++ AOT) before committing to general AOT.
