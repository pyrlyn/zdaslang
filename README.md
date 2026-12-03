# ZDaslang

An independent experimental compiler backend for [Daslang (formerly daScript)](https://github.com/GaijinEntertainment/daScript), written in Zig. Reuse the upstream parser, type inference, macro expansion, semantic analysis and runtime; do not create a second language.

The first goal is a measurable alternative JIT backend, with shared typed lowering and LLVM code generation. Native AOT is a conditional second goal: upstream already supports both C++ AOT and direct LLVM binary/object emission, so ZDaslang must demonstrate a real advantage before committing to replacing either. Evaluate [ZJIT](https://github.com/pyrlyn/zjit) as an optional fast baseline tier and [ZGC](https://github.com/pyrlyn/zgc) as a separately gated runtime experiment, not as mandatory replacements.

**Status:** pre-integration research. [T01](plan/T01/task.md) specifies the stages, evidence and parity gates. [Architecture and baseline](docs/ARCHITECTURE.md) records the pinned upstream interfaces and how to compare all existing execution modes.

## Toolchain probe

Zig 0.17.1 and an installed LLVM 22 shared development library are required. No daScript source is built by the probe:

```sh
scripts/probe.sh /path/to/llvm-config /new/empty/output-directory
```

[Local verification](docs/PROBE.md): ORC JIT and linked AOT object both returned the expected results on arm64 macOS (Zig 0.17.1 / LLVM 22.1.8). The probe lowers a synthetic two-argument `u32` addition using Zig/LLVM-C, verifies and executes it with ORC LLJIT, emits an object from the same lowering, then compiles and executes a C harness against the object. It does **not** establish integration, language parity, performance, or AOT superiority.

## Attribution

ZDaslang is not affiliated with or endorsed by Gaijin Entertainment. Daslang is developed by Gaijin; its upstream code is BSD-3-Clause. Any later redistribution of upstream code must retain copyright, conditions and disclaimer; dependencies' own notices and licenses also apply. The licensing of new ZDaslang code remains an owner decision; this bootstrap does not relicense or vendor upstream code.
