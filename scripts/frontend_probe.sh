#!/bin/sh
# Use a disposable, tracked-clean, exact upstream checkout: upstream CMake
# writes its libraries/generated outputs into that checkout. No downloads,
# installs, deletion or existing-output replacement by this script.
set -eu
if [ "$#" -ne 3 ]; then
    echo "usage: $0 /isolated/pinned/upstream /path/to/llvm-config /new/output-directory" >&2
    exit 2
fi
upstream=$(cd "$1" && pwd)
llvm_config=$2
out=$3
if [ -e "$out" ]; then
    echo "output path already exists: $out" >&2
    exit 2
fi
pin=354993026c249ba1c13dd4393b54e34681777951
if [ "$(git -C "$upstream" rev-parse HEAD)" != "$pin" ] || ! git -C "$upstream" diff --quiet HEAD --; then
    echo "expected tracked-clean upstream $pin" >&2
    exit 2
fi
mkdir "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/.."
root=$(pwd)
# Debug without debug sections for this functional experiment only (not a
# performance baseline). Use checked-in generated parsers; no optional SDKs.
cmake -S frontend -B "$out/frontend" -G Ninja -DZDAS_UPSTREAM_DIR="$upstream" \
    -DCMAKE_BUILD_TYPE=Debug -DCMAKE_CXX_FLAGS_DEBUG='-O0 -g0' -DCMAKE_C_FLAGS_DEBUG='-O0 -g0' \
    -DCMAKE_INSTALL_PREFIX="$out/not-installed"
cmake --build "$out/frontend" --target zdaslang_frontend --parallel 2
export ZIG_LOCAL_CACHE_DIR="$out/zig-cache"
export ZIG_GLOBAL_CACHE_DIR="$out/zig-global-cache"
zig build test -j1 -Dllvm-config="$llvm_config"
zig build -j1 -Dzjit-provider="${ZDAS_ZJIT_PROVIDER:-false}" -Dcontext-dispatch=true -Dllvm-config="$llvm_config" -Dfrontend-library-dir="$out/frontend/bridge-lib" --prefix "$out/install"
if [ "${ZDAS_ZJIT_PROVIDER:-false}" = true ]; then
    "$out/install/bin/zdaslang-zjit-probe"
fi
for mode in valid invalid unsupported memory-linear memory-persistent memory-refusal branch branch-v1-refusal nested-refusal effect-refusal; do
    case "$mode" in
        valid) fixture=pod_uint.das;;
        invalid) fixture=pod_uint_invalid.das;;
        unsupported) fixture=pod_uint_unsupported.das;;
        memory-*) fixture=memory_lifetime.das;;
        branch|branch-v1-refusal) fixture=pod_branch.das;;
        nested-refusal|effect-refusal) fixture=pod_branch_refused.das;;
    esac
    "$out/install/bin/zdaslang-frontend-probe" "$mode" "$upstream" "$root/fixtures/$fixture"
done

"$out/install/bin/zdaslang-loop-probe" valid "$upstream" "$root/benchmarks/scalar_branch.das"
"$out/install/bin/zdaslang-loop-probe" mask-boundary "$upstream" "$root/fixtures/loop_mask_boundary.das"
"$out/install/bin/zdaslang-loop-probe" constant-cap "$upstream" "$root/fixtures/loop_constant_cap.das"
for mode in unsigned_bound nonzero_range arbitrary_signed_cast other_local effect_loop; do
    "$out/install/bin/zdaslang-loop-probe" "$mode" "$upstream" "$root/fixtures/loop_refused.das"
done

"$out/install/bin/zdaslang-signed-probe" valid "$upstream" "$root/fixtures/signed_scalar.das"
for mode in signed_div signed_mod signed_shift signed_cast signed_effect signed_nested; do
    "$out/install/bin/zdaslang-signed-probe" "$mode" "$upstream" "$root/fixtures/signed_refused.das"
done
for mode in division bits; do
    "$out/install/bin/zdaslang-integer-probe" "$mode" "$upstream" "$root/fixtures/integer_semantics.das"
done
"$out/install/bin/zdaslang-integer-probe" nested "$upstream" "$root/fixtures/integer_nested.das"
for mode in int_and int_rotate int_narrow int_wide int_float int_effect int_call uint_pair int_and_then int_local int_loop int_after; do
    "$out/install/bin/zdaslang-integer-probe" "$mode" "$upstream" "$root/fixtures/integer_refused.das"
done
if [ "${ZDAS_ZJIT_PROVIDER:-false}" = true ]; then
    PYTHONDONTWRITEBYTECODE=1 python3 "$root/scripts/signed_context_probe.py" "$out/install/bin/zdaslang" "$upstream" "$root/fixtures/signed_scalar.das"
    PYTHONDONTWRITEBYTECODE=1 python3 "$root/scripts/integer_context_probe.py" "$out/install/bin/zdaslang" "$upstream" "$root/fixtures/integer_semantics.das" "$root/fixtures/integer_nested.das" "$root/fixtures/integer_refused.das"
fi

providers=llvm
if [ "${ZDAS_ZJIT_PROVIDER:-false}" = true ]; then providers="llvm zjit"; fi
for provider in $providers; do
    for mode in hybrid strict-refusal build-failure; do
        "$out/install/bin/zdaslang-dispatch-probe" "$provider" "$mode" "$upstream" "$root/fixtures/runtime_dispatch_scalar.das"
    done
    log="$out/dispatch-$provider-loop.log"
    if "$out/install/bin/zdaslang-dispatch-probe" "$provider" loop "$upstream" "$root/benchmarks/scalar_branch.das" > "$log" 2>&1; then
        cat "$log"
    else
        cat "$log" >&2; exit 1
    fi
    python3 "$root/benchmarks/validate_dispatch.py" "$log"
done
