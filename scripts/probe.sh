#!/bin/sh
# No downloads, install actions, dependency changes or deletion. Output path must not exist.
set -eu
if [ "$#" -ne 2 ]; then
    echo "usage: $0 /path/to/llvm-config /new/output-directory" >&2
    exit 2
fi
llvm_config=$1
out=$2
if [ -e "$out" ]; then
    echo "output path already exists: $out" >&2
    exit 2
fi
mkdir "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/.."
zig version
"$llvm_config" --version
export ZIG_LOCAL_CACHE_DIR="$out/zig-cache"
export ZIG_GLOBAL_CACHE_DIR="$out/zig-global-cache"
zig build test -j1 -Dllvm-config="$llvm_config"
zig build -j1 -Dllvm-config="$llvm_config" --prefix "$out/install"
"$out/install/bin/zdaslang-probe" "$out/probe.o"
zig cc "$out/probe.o" src/probe_host.c -o "$out/probe-host"
"$out/probe-host"
