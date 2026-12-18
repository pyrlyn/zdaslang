---
title: Usage
tags:
  - zdaslang
  - guide
---

# Usage

ZDaslang has no installer and no released binaries. Everything is built from source against a
local LLVM 22 and, for anything that reads Daslang source, a pinned upstream checkout. See
[[Build]] for the toolchain.

## Check the toolchain

```sh
scripts/probe.sh /path/to/llvm-config /new/empty/output-directory
```

This runs the unit tests, builds `zdaslang-probe`, executes synthetic functions through LLVM ORC,
emits an object file from the same lowering and links and runs a C host against it. No upstream
source is involved. Details in [[PROBE]].

## Run the real-source probes

```sh
scripts/frontend_probe.sh /isolated/pinned/upstream /path/to/llvm-config /new/output-directory
```

The script builds the C++ adapter against the upstream checkout, then runs the frontend, loop,
signed and dispatch probes over the files in `fixtures/` and `benchmarks/scalar_branch.das`.
`ZDAS_ZJIT_PROVIDER=true` adds the ZJIT provider. Details in [[FRONTEND_PROBE]].

## The `zdaslang run` command

`zdaslang` is the one command meant to be run on a script of your own. It compiles the script
with the upstream compiler, generates native code for the exported functions you name, installs
them in the script's `Context`, runs the interpreted `main` once and restores everything.

Build it against a static Release adapter (the build that `scripts/ci_release.sh` produces under
`<output>/frontend/bridge-lib`):

```sh
zig build runner -j1 -Doptimize=fast -Dcontext-dispatch=true -Dzjit-provider=true \
  -Dfrontend-library-dir=/isolated/static-context-adapter/bridge-lib \
  -Dllvm-config=/existing/llvm22/bin/llvm-config --prefix /isolated/runner
```

Run it:

```sh
/isolated/runner/bin/zdaslang run --jit=zjit --mode=strict \
  --das-root=/existing/exact/pinned/daslang-root \
  --export=sum_pair --export=choose_pair --export=roll_loop fixtures/runner_mixed.das
```

| Argument | Required | Meaning |
| --- | --- | --- |
| `run` | yes | The only subcommand |
| `--jit=llvm` or `--jit=zjit` | yes | Native provider. `zjit` needs a build with `-Dzjit-provider=true` |
| `--mode=strict` or `--mode=hybrid` | no, default `strict` | What to do with a selected export that cannot be compiled |
| `--das-root=<dir>` | yes | Upstream Daslang root matching the adapter's pinned revision |
| `--export=<name>` | one to eight | Exported function to compile; ASCII identifier, no duplicates |
| script path | yes | The `.das` file; must not start with `-` |

In strict mode every selected export must be accepted before anything is built or `main` runs.
In hybrid mode an unsupported pure function of a supported signature stays on the interpreter and
the decision is reported. `--jit`, `--mode` and `--das-root` may each be given once.

The script's own output goes to standard output. The runner reports to standard error: one
`ZDAS_RUN_EXPORT` line per selected export, then a `ZDAS_RUN` summary and a
`ZDAS_RUN_DIAGNOSTIC` line. For the fixture above:

```text
ZDAS_RUN_EXPORT|sum_pair|native|eligible
ZDAS_RUN_EXPORT|choose_pair|native|eligible
ZDAS_RUN_EXPORT|roll_loop|native|eligible
ZDAS_RUN|zjit|status=0|requested=3|eligible=3|fallback=0|builds=3|installed=3|restored=3|native_calls=3|main_completed=1
ZDAS_RUN_DIAGNOSTIC|OK
```

The process exits with an error on a compile, selection, provider or runtime failure.

> [!warning]
> The runner is for trusted local source only. It is not a sandbox, runs one private Context on
> one thread, and supports only the function shapes listed in [[Overview#What works today]].
> The full list of limits is in [[EXPERIMENTAL_RUNNER]].

## Using the bridge from Zig

There is no stable library API. Inside the repository the flow each probe follows is:

1. Call an adapter entry point from [bridge_c.h](../src/bridge_c.h) with the upstream root, the
   script path, the export names and a callback.
2. In the callback, copy and validate the borrowed record with `bridge.ingestVersioned`,
   `bridge.ingestSigned`, `bridge.ingestFloat`, `bridge.ingestDouble` or `bridge_loop.ingest`.
3. Generate code with `lowering.addFunction` or `lowering.addLoop` into an LLVM module, or with
   the `compile*` functions in `zjit_provider.zig`.

[dispatch_probe.zig](../src/dispatch_probe.zig) is the most complete example: `buildUnit`
ingests a dispatch unit and `compileOrc` or `compileNative` returns the entry address.
