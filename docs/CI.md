---
title: "Experimental foundation CI"
tags:
  - zdaslang
  - guide
---

# Experimental foundation CI

The CI job `Apple ARM64 Release source / native parity` is intentionally scoped
to the verified Apple AArch64 host family, not a full language test suite or a
cross-platform certification. It pins Zig 0.17.1, shared LLVM 22.1.8 and the
upstream Daslang commit `354993026c249ba1c13dd4393b54e34681777951`.
The GitHub-hosted standard `macos-26` runner checks its architecture and tool
versions; it installs an official Homebrew `llvm@22` bottle only on that
ephemeral host. ZJIT and the optional managed ZGC dependency are fetched at the
exact lazy revisions and package hashes in `build.zig.zon`.

The script runs (and fails if any step fails):

- synthetic versioned bridge/ownership tests, actual LLVM ORC execution and
 linked C-host object;
- pinned static stock Release core/runtime/URI and stock CLI, then the thin
 Release C++ adapter with Context dispatch enabled;
- actual V1/V2/V3 unsigned, V6 signed and V9/V10 integer exports against stock interpretation and
 independent oracle in both LLVM and ZJIT, including strict refusal gates;
- actual stock Context hybrid selection, strict refusal, second-build failure,
 install/invoke/restore and interpreted main checks, specific F32/F64 exact raw
 bits (including the measured host NaN patterns) and rollback checks;
- separate opt-in V5 managed allocation/ownership, stock bounded logical OOM and
 controlled allocator refusal, verified source/variant tests; ordinary runner
 remains unlinked from the test interposer;
- a pure source LLVM object and stock `-lib` linked against the same independent
 C boundary driver, compared exactly; no timing assertion or general AOT claim.

Before it, the Linux job `Benchmark parser and validator unit tests` runs the Python benchmark
parser/validator tests only, not performance regression gates. If it fails, the macOS job does not
start.

CI runs on pushes to `main` and once per pull request, when it is opened or marked ready for review.
Drafts and later pushes start nothing; comment `/ci` or `run ci` on the pull request to run it for
the last commit.

To reproduce on an Apple AArch64 Mac where the exact Zig and LLVM versions are
already installed, use a **fresh disposable** upstream checkout. Stock CMake
writes outputs into that checkout; do not use a normal working tree containing
your changes. The proof output directory must not yet exist.

```sh
pin=354993026c249ba1c13dd4393b54e34681777951
git init /new/disposable/upstream
git -C /new/disposable/upstream fetch --depth=1 --no-tags https://github.com/GaijinEntertainment/daScript.git "$pin"
git -C /new/disposable/upstream switch --detach FETCH_HEAD
scripts/ci_release.sh /new/disposable/upstream /path/to/llvm-config /new/proof-output
python3 -m unittest discover -s benchmarks -p 'test_*.py'
```

The script inspects `llvm-config --link-shared --libnames` and uses the new
`-Dllvm-library-name` option for distributions whose library is called
`libLLVM.dylib` rather than `libLLVM-22.dylib`. Existing callers keep the
default `LLVM-22`. There are no system installation or environment changes in
the proof script; its caches and process-local loader path are isolated.

Build and numerical results on other platforms, arbitrary source, concurrency,
broad managed GC/ABI coverage and whole-language upstream/AOT parity remain
outside this foundation. Hosted CI status is evidence only for the checked
commit and exact configuration that actually completed.
