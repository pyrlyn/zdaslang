---
title: Build and test
tags:
  - zdaslang
  - guide
---

# Build and test

## Toolchain

| Tool | Version | Source |
| --- | --- | --- |
| Zig | 0.17.1 | [mise.toml](../mise.toml), `minimum_zig_version` in [build.zig.zon](../build.zig.zon) |
| LLVM | 22, shared development library | `build.zig` runs `llvm-config --version` and stops unless it starts with `22.` |
| CMake 3.24 or newer, Ninja, a C and C++ compiler | | the `frontend/` and `benchmarks/` CMake projects and the scripts |
| Python 3 | | checkers in `scripts/` and `benchmarks/` |
| Upstream Daslang | commit `354993026c249ba1c13dd4393b54e34681777951` | checked by the scripts and CMake projects |

`scripts/ci_release.sh` is stricter than the build file: it requires macOS on arm64, Zig exactly
0.17.1 and LLVM exactly 22.1.8.

> [!warning]
> Upstream CMake writes binaries, libraries and generated files into its own source tree. Always
> give the scripts a fresh disposable upstream checkout at the pinned commit, never a working
> tree. The scripts refuse a checkout that is at another commit or has tracked changes, and
> refuse an output directory that already exists.

Zig dependencies `zjit` and `zgc` are lazy and pinned by commit and hash in `build.zig.zon`.
They are fetched only when `-Dzjit-provider=true` or `-Dzgc-managed-probe=true` is given.

## Build options

Options defined in [build.zig](../build.zig), next to the standard target and optimize options:

| Option | Default | Effect |
| --- | --- | --- |
| `-Dllvm-config=<path>` | `llvm-config` | The `llvm-config` used to find LLVM headers and libraries |
| `-Dllvm-library-name=<name>` | `LLVM-22` | Shared LLVM library name to link |
| `-Dfrontend-library-dir=<dir>` | unset | Directory holding `libzdaslang_frontend`; enables the real-source probes |
| `-Dcontext-dispatch=true` | false | Also builds `zdaslang-dispatch-probe` and `zdaslang`; requires `-Dfrontend-library-dir` |
| `-Dzjit-provider=true` | false | Builds the ZJIT provider and its probes; host target only, AArch64 or x86-64 |
| `-Dzgc-managed-probe=true` | false | Builds the isolated ZGC managed proofs; 64-bit host target only |
| `-Dbenchmark-adapter-dir=<dir>` | unset | Prebuilt Release adapter for `benchmark-providers` |
| `-Dcontext-benchmark-adapter-dir=<dir>` | unset | Static Release Context adapter for `benchmark-context` |

## Build steps

| Step | Needs | Does |
| --- | --- | --- |
| `zig build` | LLVM | Installs `zdaslang-probe` and, depending on options, the probes listed in [[Modules#Executables]] |
| `zig build test` | LLVM | Runs the bridge validation tests and the synthetic V5 ownership tests |
| `zig build test-managed-v5` | LLVM | Runs only the synthetic V5 ownership tests |
| `zig build test-zjit-provider` | `-Dzjit-provider=true` | Runs `zdaslang-zjit-probe` |
| `zig build test-zgc-managed` | `-Dzgc-managed-probe=true` | Runs the isolated managed POD lifetime proof |
| `zig build test-zgc-executor`, `managed-executor-probe` | `-Dzgc-managed-probe=true`, `-Dfrontend-library-dir`, macOS | Runs or builds the V5 managed executor probe |
| `zig build runner` | `-Dcontext-dispatch=true` | Builds only the `zdaslang` command |
| `zig build signed-probe`, `integer-probe`, `float-probe`, `double-probe` | `-Dfrontend-library-dir` | Build one source probe |
| `zig build float-provider-probe` | `-Dzjit-provider=true` | Builds the F32 provider feasibility probe |
| `zig build benchmark-providers` | `-Dbenchmark-adapter-dir`, `-Doptimize=fast` | Builds the loop benchmark hosts |
| `zig build benchmark-context` | `-Dcontext-benchmark-adapter-dir`, `-Doptimize=fast` | Builds the Context benchmark hosts |

`llvm-config` is run while the build is configured, so every step needs an LLVM 22 installation,
including `zig build test`. The ZGC and benchmark steps fail with a message naming the option they
need when it is missing; the runner and source-probe steps are only defined when their options
are given.

## Scripts

Each script creates its output directory, keeps the Zig caches inside it and runs every step in
order, stopping at the first failure.

Synthetic probe, no upstream source (see [[PROBE]]):

```sh
scripts/probe.sh /path/to/llvm-config /new/empty/output-directory
```

Real-source probes with a Debug adapter (see [[FRONTEND_PROBE]]); set `ZDAS_ZJIT_PROVIDER=true`
to include the ZJIT provider:

```sh
scripts/frontend_probe.sh /isolated/pinned/upstream /path/to/llvm-config /new/output-directory
```

Full Release gate, as run by CI:

```sh
scripts/ci_release.sh /new/disposable/upstream /path/to/llvm-config /new/proof-output
python3 -m unittest discover -s benchmarks -p 'test_*.py'
```

## Continuous integration

[.github/workflows/ci.yml](../.github/workflows/ci.yml) has one job, on a `macos-26` runner, for
pushes to `main`, pull requests and manual runs. It installs Zig through mise, installs the
Homebrew `llvm@22` package and checks that it is 22.1.8, fetches the pinned upstream commit into
a temporary directory, runs `scripts/ci_release.sh` and then the Python unit tests in
`benchmarks/`. [[CI]] describes what the script checks and how to reproduce it locally.

The repository has no separate lint or formatting step.
