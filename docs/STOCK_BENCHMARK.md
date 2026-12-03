# Stock upstream baseline before choosing AOT

The pinned upstream already has an interpreter, LLVM JIT with DLL/object/AST caching, uncached in-memory JIT, direct LLVM native executable/library AOT, and a C++ AOT generator. We must measure those stock paths before deciding whether to replace any AOT backend. Our current Bridge V1 can compile pure, two-argument U32 expression DAGs only; the benchmark's loops and branches **are outside that native subset**. Do not time a fallback, or compare raw tiny native expression bytes against a full standalone program.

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

The wrapper enables LLVM and tree-sitter (the pinned `utils/CMakeLists.txt` references `tree_sitter_daslang` even with tests disabled), turns off unrelated optional SDKs/examples, uses Release `-O3 -DNDEBUG`, sets worker limit 2, and disallows FetchContent downloads. Dynamic CLI links the normal upstream tool/runtime; generated C++ standalone hosts link the upstream static runtime, matching the zero-parse C++ integration contract. `-exe` requests static linking; `-lib` emits a normal shared C library. These are explicit differing linkage policies, not a fair ship-size ranking until dependencies are accounted for. Optional `--llvm-runtime-dir` scopes the installed LLVM package dependency path to benchmark subprocesses only. On this Mac, upstream copied `LLVM.dll` without its Conda `libxml2.16.dylib` dependency; a direct loader test failed normally and succeeded with process-local `DYLD_FALLBACK_LIBRARY_PATH` pointing at the existing LLVM lib directory. No loader/system setting modification.

## Workload and gate

`benchmarks/scalar_branch.das` uses two real no-inline U32 kernels, each 100,000 dependent steps:

- arithmetic recurrence (add/multiply/wrap), and
- data-dependent unsigned comparison/branch, with different recurrence in each arm.

Eight distinct seeds are used per process, with one labeled first call (not process startup) and seven warm calls. The internal timer encloses a whole kernel, no printing; every result is checked against independent Python modulo-2^32 recurrence, all sixteen rows required exactly once. The `main` emits actual runtime `is_jit_function` markers for both workers: interpreter requires `false|false`; timed JIT processes and the attribution run require `true|true`, so interpreted fallback fails the harness. AOT lanes run emitted native executable or generated C++/C hosts, fail on missing artifact, nonzero exit, wrong output or missing case. The `-lib` host includes the actual generated C header before compiling (not a guessed FFI signature).

Separate report scopes:

1. **Compile-only:** fresh process invocation, AST cache disabled. Raw `-log-compile-time` logs capture actual upstream parse, infer, optimize/macro phase detail independently of timing runs; inspect rather than subtracting unrelated wall times.
2. **Prepare/first use:** `-dry-run` interpreter and no-cache JIT wall time (including startup and simulation); separate JIT attribution logs include upstream plan/IR/optimization/emit/install timings. Whole-process executable durations and first kernel timings are separately retained. `-jit-no-cache` is an in-memory baseline, not stock default cached DLL warm-start; later add explicit cache-hit, miss and edit/revert scenarios with proven cache provenance.
3. **Warm execution:** one process, seven samples per kernel plus first call, median stored; same workload, independent correctness for every sample. C `-lib` host measures outside the C ABI (includes its context call), other tiers use the same timer inside Daslang. Keep these boundaries labeled rather than interpreting call overhead as backend speed.
4. **AOT build:** each trial fresh output path, upstream direct `-exe` and `-lib` at LLVM O3; C `-lib` host compile/link separate; stock `-ctx` C++ generation, CMake configure and fresh C++ host/generated translation-unit compile+link separately measured. Prebuilt stock tool/runtime build excluded, analogous to already installed compiler overhead.
5. **Output size:** each executable/shared library/generated header/source/host gets file bytes and SHA-256; linked dependencies and upstream runtime library bytes recorded separately. File size is not deployment footprint, debug sections, RSS, or machine code size; collect self-contained dependency packages separately before making relative claims.

The harness preserves raw logs/artifacts and incremental JSON for each successful/failed command. It uses a new scratch output directory, no global caches are flushed; rotating process order reduces but does not eliminate thermal or shared-machine noise. Timings without complete correctness/dispatch gate are **not** results. Release stock cold-start vs cached DLL or `-lib` vs static executable must be labeled, not conflated. One smoke trial validates the harness; at least three paired trials plus spread (preferably 10+ on idle hardware) for useful performance decisions. Repeat on native Linux/macOS x86-64/arm64 as available before portability claims.

## Evidence as of 2026-12-03

- A fresh exact pinned checkout configured successfully offline against installed LLVM 22.1.8, Release, unrelated SDKs disabled, stock CLI enabled. The first configure with tree-sitter disabled exposed the pinned CMake utility dependency; the wrapper enables tree-sitter and reconfiguration succeeded. No SDK installed or downloaded. The generated Ninja DAG is 241 stock dynamic CLI commands (344 including separate static runtime); actual build time not yet measured.
- Existing pinned **Debug -O0 -g0** interpreter ran the actual new workload, marker `false|false`, 16 of 16 independent checksum checks passed. Validator rejects corrupt, duplicate, missing rows and partially JIT-dispatched markers. **No Debug timing is included in the release report.**
- Actual stock Release executions, C++ generated-host and native C ABI build/link still await completion of the bounded release build and experimental verification. No speed/size baseline or AOT superiority claim yet.

Next: after stock result and correctness gates are green, extend our typed IR from wrapped U32 expression DAGs to verified comparisons and control flow with proper CFG/SSA and effects, independently test against the same stock interpreter, then implement loop semantics. Only compare equivalent supported workload plus context boundary. ZGC remains a separate explicit managed-object compatibility investigation ([contract](ZGC_CONTRACT.md)), not part of these pure scalar timing lanes. Use full upstream broad benchmarks (notably `benchmarks/core/jit_aot`) later, after support grows.
