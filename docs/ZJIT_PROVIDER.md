---
title: "Optional native ZJIT scalar provider"
tags:
  - zdaslang
  - spec
---

# Optional native ZJIT scalar provider

The same real analyzed V1 snapshot used by the LLVM ORC probe now has a second **strict native** provider. It is opt-in, and does not replace the LLVM path or the interpreter/context ABI yet.

## Exact dependency

- [Pyrlyn ZJIT `db52f694477ef2dad6b95afb358b19e632087ace`](https://github.com/pyrlyn/zjit/tree/db52f694477ef2dad6b95afb358b19e632087ace), Zig package 0.4.0.
- Content hash `zjit-0.4.0-thJb0a_6IgEPGc0tfEloT77PL2F49cq1FVRKIHVr0hSv`, verified by fetching that exact Git revision into an isolated Zig cache. The existing machine-global cached ZJIT packages were other pins and were not reused or modified. No third-party install.
- The pinned package's [LICENSE](https://github.com/pyrlyn/zjit/blob/db52f694477ef2dad6b95afb358b19e632087ace/LICENSE) and [NOTICE](https://github.com/pyrlyn/zjit/blob/db52f694477ef2dad6b95afb358b19e632087ace/NOTICE) are Apache-2.0 with notice obligations; the README's older licensing statement is stale. Preserve applicable upstream notices if distributing linked binaries. No vendored sources committed.
- `build.zig.zon` makes this dependency lazy. Default builds do not request it. `-Dzjit-provider=true` builds the host's AArch64 or x86-64 compiler module with validation enabled, KXBC disabled, no optional ZJIT LLVM backend requested. Only arm64 macOS was executed here; x86-64 support remains to be tested in this consumer.

## Lowering/ABI

The pinned [ZJIT IR](https://github.com/pyrlyn/zjit/blob/db52f694477ef2dad6b95afb358b19e632087ace/src/core/ir.zig) exposes `Func.addBlock`, `newVReg`, `emit`, `verifySsa`, `verifyTypeCheck`, and wrapping i64 `arith` operations. It has no scalar U32 ABI type. `src/zjit_provider.zig` deliberately uses **i64(i64,i64)** C ABI (not a cast to a presumed U32 signature). Zig widens U32 inputs to i64, the IR masks both parameters and every add/sub/mul result to low 32 bits, and the host checks the native result is canonical U32 before narrowing. Constants remain exact, and modulo wrap semantics are preserved at every node. The IR is constructed directly from the owned typed DAG, not from source or a text parser.

The provider creates one pure integer body, verifies SSA/types, refuses noneligible signatures, calls the architecture compiler, copies finalized code through ZJIT's `JitRuntime.add`, executes it in its own mapping and releases the mapping. No call to LLVM, no fallback, no global symbol lookup, no external relocations, no runtime/GC helpers. A native-provider compile/error/parity failure makes the opt-in experiment fail. Do not generalize this to context `vec4f` wrappers, other types, exception/unwind/debug, cross-target code or lazy hot reload.

## Reproduce and verified local results

AArch64 macOS 27.0.1, Zig 0.17.1, installed LLVM 22.1.8 for the separate ORC comparator, exact upstream Daslang pin `3549930`. Run from the repo with the existing isolated pinned frontend build or use the full `scripts/frontend_probe.sh`:

```sh
# Fresh disposable upstream checkout, existing LLVM development library.
ZDAS_ZJIT_PROVIDER=true scripts/frontend_probe.sh /isolated/pinned/upstream /path/to/llvm-config /new/output-dir
# Standalone synthetic native lane (use isolated Zig cache variables as in the script):
zig build test-zjit-provider -j1 -Dzjit-provider=true -Dllvm-config=/path/to/llvm-config
```

Observed independent standalone ZJIT-native-only proof:

```text
ZJIT native-only: 98 boundary comparisons, unsupported signature refused; code 20/40 bytes (PASS)
```

`otool -L` on `zdaslang-zjit-probe` lists only `libSystem.B.dylib`, no libLLVM. The real frontend comparator intentionally links LLVM for its independent ORC lane, then compiles the **same** actual analyzed snapshot using ZJIT:

```text
zdas_add_u32: ZJIT native 20 bytes, 52 interpreter parity checks (PASS)
zdas_add_u32: 3 analyzed nodes, 52 interpreter/native comparisons (PASS)
zdas_affine_u32: ZJIT native 40 bytes, 52 interpreter parity checks (PASS)
zdas_affine_u32: 7 analyzed nodes, 52 interpreter/native comparisons (PASS)
frontend status 0: OK
```

The two actual `.das` functions therefore pass 104 stock-interpreter ↔ LLVM comparisons (including independent arithmetic oracle) **and** 104 stock-interpreter ↔ ZJIT comparisons. Both type-invalid and valid-but-unsupported fixtures still refuse before native callback. The 20/40 bytes are raw emitted native code only, not a measured size/speed comparison against LLVM or stock Daslang. The default LLVM-only path remains functional. No AOT rewrite decision or performance claim follows from these tiny correctness fixtures; fair own-provider measurements against the [[STOCK_BENCHMARK|stock Release baseline]] remain pending.

[[BRIDGE_V2|V2 typed conditional]] uses strict native ZJIT unsigned `cbr`, masked i64 operands and separate return blocks for all six comparison ops; 312 additional real-source interpreter comparisons, 147 standalone synthetic comparisons (still no libLLVM) and default LLVM-only regression passed. The historical V1 evidence above is unchanged.

The standalone probe also runs one synthetic V7 and one V8 conditional (98 raw-bit comparisons of finite values) and checks that a float function defining a value twice is refused by `verifySsa` before native code exists. The native function names follow the type: `zdas_scalar_f32_pair` and `zdas_scalar_f64_pair`.
