#!/bin/sh
# Reproducible functional gates only; never use a working upstream checkout.
# Dependencies are already installed. The caller supplies the exact pinned root.
set -eu
if [ "$#" -ne 3 ]; then
    echo "usage: $0 /disposable/pinned/upstream /path/to/llvm-config /new/output-directory" >&2
    exit 2
fi
upstream=$(cd "$1" && pwd)
llvm_config=$2
out=$3
pin=354993026c249ba1c13dd4393b54e34681777951
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || { echo 'Apple ARM64 only' >&2; exit 2; }
[ "$(zig version)" = 0.17.1 ] && [ "$("$llvm_config" --version)" = 22.1.8 ] || { echo 'exact Zig/LLVM versions required' >&2; exit 2; }
[ "$(git -C "$upstream" rev-parse HEAD)" = "$pin" ] && git -C "$upstream" diff --quiet HEAD -- || { echo 'tracked-clean exact upstream required' >&2; exit 2; }
[ ! -e "$out" ] || { echo 'output directory must not exist' >&2; exit 2; }
mkdir "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/.."
root=$(pwd)
llvm_libdir=$("$llvm_config" --libdir)
llvm_shared=$("$llvm_config" --link-shared --libnames)
case "$llvm_shared" in
    libLLVM*.dylib) ;;
    *) echo "unexpected shared library: $llvm_shared" >&2; exit 2;;
esac
[ "$llvm_shared" = "$(printf %s "$llvm_shared" | tr -d '[:space:]')" ] && [ -f "$llvm_libdir/$llvm_shared" ] || { echo 'single existing shared LLVM library required' >&2; exit 2; }
llvm_name=${llvm_shared#lib}
llvm_name=${llvm_name%.dylib}
# Scope loader path to the disposable proof processes, not the user's system.
export DYLD_FALLBACK_LIBRARY_PATH="$llvm_libdir:$upstream/lib"
export ZIG_LOCAL_CACHE_DIR="$out/zig-cache"
export ZIG_GLOBAL_CACHE_DIR="$out/zig-global-cache"
export PYTHONDONTWRITEBYTECODE=1
# No stock frontend or optional ZJIT/ZGC dependency is needed for the synthetic rail.
zig build test -j1 -Dllvm-config="$llvm_config" -Dllvm-library-name="$llvm_name"
zig build -j1 -Doptimize=fast -Dllvm-config="$llvm_config" -Dllvm-library-name="$llvm_name" --prefix "$out/synthetic"
"$out/synthetic/bin/zdaslang-probe" "$out/probe.o"
zig cc "$out/probe.o" src/probe_host.c -o "$out/probe-host"
"$out/probe-host"
echo 'PASS: synthetic LLVM ORC and linked C AOT probe'
# Match documented stock Release compile/runtime profile. Only build these targets.
cmake -S benchmarks -B "$out/stock-build" -G Ninja \
    -DZDAS_UPSTREAM_DIR="$upstream" -DCMAKE_BUILD_TYPE=Release \
    -DLLVM_DIR="$("$llvm_config" --cmakedir)" -DCMAKE_INSTALL_PREFIX="$out/not-installed"
cmake --build "$out/stock-build" --target daslang libDaScript_runtime libDaScript --parallel 2
cmake -S frontend/prebuilt_release -B "$out/frontend" -G Ninja \
    -DZDAS_UPSTREAM_DIR="$upstream" -DZDAS_RELEASE_BUILD_DIR="$out/stock-build" \
    -DCMAKE_BUILD_TYPE=Release -DZDAS_STATIC_CONTEXT_DISPATCH=ON
cmake --build "$out/frontend" --target zdaslang_frontend --parallel 1
front="$out/frontend/bridge-lib"
adapter="$front/libzdaslang_frontend.dylib"
stock="$upstream/bin/daslang"
test -f "$adapter" && test -x "$stock"
zig build test -j1 -Doptimize=fast -Dllvm-config="$llvm_config" -Dllvm-library-name="$llvm_name"
zig build -j1 -Doptimize=fast -Dzjit-provider=true -Dcontext-dispatch=true \
    -Dllvm-config="$llvm_config" -Dllvm-library-name="$llvm_name" -Dfrontend-library-dir="$front" --prefix "$out/install"
bin="$out/install/bin"
"$bin/zdaslang-zjit-probe"
for mode in valid invalid unsupported memory-linear memory-persistent memory-refusal branch branch-v1-refusal nested-refusal effect-refusal; do
    case "$mode" in
        valid) fixture=pod_uint.das;;
        invalid) fixture=pod_uint_invalid.das;;
        unsupported) fixture=pod_uint_unsupported.das;;
        memory-*) fixture=memory_lifetime.das;;
        branch|branch-v1-refusal) fixture=pod_branch.das;;
        nested-refusal|effect-refusal) fixture=pod_branch_refused.das;;
    esac
    "$bin/zdaslang-frontend-probe" "$mode" "$upstream" "$root/fixtures/$fixture"
done
"$bin/zdaslang-loop-probe" valid "$upstream" "$root/benchmarks/scalar_branch.das"
"$bin/zdaslang-loop-probe" mask-boundary "$upstream" "$root/fixtures/loop_mask_boundary.das"
"$bin/zdaslang-loop-probe" constant-cap "$upstream" "$root/fixtures/loop_constant_cap.das"
for mode in unsigned_bound nonzero_range arbitrary_signed_cast other_local effect_loop; do
    "$bin/zdaslang-loop-probe" "$mode" "$upstream" "$root/fixtures/loop_refused.das"
done
"$bin/zdaslang-signed-probe" valid "$upstream" "$root/fixtures/signed_scalar.das"
for mode in signed_div signed_mod signed_shift signed_cast signed_effect signed_nested; do
    "$bin/zdaslang-signed-probe" "$mode" "$upstream" "$root/fixtures/signed_refused.das"
done
python3 scripts/signed_context_probe.py "$bin/zdaslang" "$upstream" fixtures/signed_scalar.das
for mode in division bits; do
    "$bin/zdaslang-integer-probe" "$mode" "$upstream" fixtures/integer_semantics.das
done
"$bin/zdaslang-integer-probe" nested "$upstream" fixtures/integer_nested.das
for mode in int_and int_rotate int_narrow int_wide int_float int_effect int_call uint_pair int_and_then int_local int_loop int_after; do
    "$bin/zdaslang-integer-probe" "$mode" "$upstream" fixtures/integer_refused.das
done
python3 scripts/integer_context_probe.py "$bin/zdaslang" "$upstream" fixtures/integer_semantics.das fixtures/integer_nested.das fixtures/integer_refused.das
for provider in llvm zjit; do
    for mode in hybrid strict-refusal build-failure; do
        "$bin/zdaslang-dispatch-probe" "$provider" "$mode" "$upstream" fixtures/runtime_dispatch_scalar.das
    done
    log="$out/dispatch-$provider-loop.log"
    if "$bin/zdaslang-dispatch-probe" "$provider" loop "$upstream" benchmarks/scalar_branch.das > "$log" 2>&1; then
        cat "$log"
    else
        cat "$log" >&2; exit 1
    fi
    python3 benchmarks/validate_dispatch.py "$log"
done
python3 scripts/runner_probe.py "$bin/zdaslang" "$upstream" fixtures/runner_mixed.das
python3 scripts/runner_build_failure.py "$adapter" "$upstream" fixtures/runner_mixed.das
for mode in arithmetic predicates; do
    "$bin/zdaslang-float-probe" "$mode" "$upstream" fixtures/float_semantics.das
    "$bin/zdaslang-double-probe" "$mode" "$upstream" fixtures/double_semantics.das
done
for mode in fp_div fp_convert fp_effect fp_double fp_nested; do
    "$bin/zdaslang-float-probe" "$mode" "$upstream" fixtures/float_refused.das
done
for mode in dp_div dp_convert dp_effect dp_float dp_mixed dp_nested; do
    "$bin/zdaslang-double-probe" "$mode" "$upstream" fixtures/double_refused.das
done
"$stock" -dasroot "$upstream" -no-module-cache fixtures/float_semantics.das > "$out/stock-f32.log"
"$stock" -dasroot "$upstream" -no-module-cache fixtures/double_semantics.das > "$out/stock-f64.log"
python3 scripts/float_context_probe.py "$bin/zdaslang" "$upstream" fixtures/float_semantics.das fixtures/float_refused.das "$out/stock-f32.log"
python3 scripts/double_context_probe.py "$bin/zdaslang" "$upstream" fixtures/double_semantics.das fixtures/double_refused.das "$out/stock-f64.log" fixtures/fp_rollback.das
echo 'PASS: actual source differential and Context restore/refusal gates, including exact F32/F64 bits'
# The ordinary runner was built with no managed option, and must remain isolated.
otool -L "$bin/zdaslang" > "$out/runner-linkage.log"
if grep -E 'zdas-managed-fault|libgc-rc' "$out/runner-linkage.log"; then
    echo 'unexpected managed dependency in ordinary runner' >&2; exit 1
fi
zig build-lib src/managed_verify_probe.zig -dynamic -lc -femit-bin="$out/libzdas_managed_verify.dylib"
python3 scripts/managed_source_proof.py "$adapter" "$out/libzdas_managed_verify.dylib" "$upstream" fixtures/managed_source_minimal.das
python3 scripts/managed_stock_limit.py "$adapter" "$upstream" fixtures/memory_lifetime.das
zig build test-zgc-managed test-zgc-executor managed-executor-probe test -j1 \
    -Dzgc-managed-probe=true -Doptimize=fast -Dllvm-config="$llvm_config" \
    -Dllvm-library-name="$llvm_name" -Dfrontend-library-dir="$front" --prefix "$out/managed"
python3 scripts/managed_execution_probe.py "$out/managed/bin/zdaslang-managed-executor-probe" "$upstream" fixtures/managed_source_minimal.das
echo 'PASS: separately enabled managed V5 allocation, rollback, source and fault gates'
# Pure source-derived AOT feasibility is a correctness smoke, not a timed comparison.
zig build benchmark-providers -j1 -Doptimize=fast -Dzjit-provider=false \
    -Dllvm-config="$llvm_config" -Dllvm-library-name="$llvm_name" -Dbenchmark-adapter-dir="$front" \
    --prefix "$out/aot"
mkdir "$out/aot-own" "$out/aot-stock"
"$out/aot/bin/zdaslang-loop-bench-llvm" "$upstream" benchmarks/scalar_branch_aot.das --emit-object "$out/aot-own/zdas_own.o"
cc -dynamiclib "$out/aot-own/zdas_own.o" -Wl,-install_name,@rpath/zdas_own.dylib -o "$out/aot-own/zdas_own.dylib"
cc -std=c11 -O3 -Wall -Wextra -Werror benchmarks/aot_kernel_host.c "$out/aot-own/zdas_own.dylib" \
    "-Wl,-rpath,$out/aot-own" -o "$out/aot-own/host"
"$stock" -dasroot "$upstream" -no-module-cache -lib -lib-export-all -output "$out/aot-stock/zdas_bench" \
    benchmarks/scalar_branch_aot.das -- --jit-opt-level=3
cc -std=c11 -O3 -Wall -Wextra -Werror -DZDAS_STOCK_LIB=1 "-I$out/aot-stock" benchmarks/aot_kernel_host.c \
    "$out/aot-stock/zdas_bench.dylib" "-Wl,-rpath,$out/aot-stock" -o "$out/aot-stock/host"
"$out/aot-own/host" --verify > "$out/aot-own/verify.log"
"$out/aot-stock/host" --verify > "$out/aot-stock/verify.log"
cmp "$out/aot-own/verify.log" "$out/aot-stock/verify.log"
PYTHONPATH="$root/benchmarks" python3 - "$out/aot-own/verify.log" <<'PY'
from pathlib import Path
from aot_vs_stock import verify_boundary
import sys
print('PASS: pure source AOT independent boundary checks:', verify_boundary(Path(sys.argv[1]).read_text()))
PY
git -C "$upstream" diff --quiet HEAD --
echo 'PASS: all bounded Apple ARM64 Release foundation gates; not full language or cross-platform certification'
