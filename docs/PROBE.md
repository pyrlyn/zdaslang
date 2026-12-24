---
title: "P1 local toolchain check (initial commit 4107fb6)"
tags:
  - zdaslang
  - research
---

# P1 local toolchain check (initial commit 4107fb6)

**2026-12-03, arm64 macOS 27.0.1, Zig 0.17.1, installed LLVM development library 22.1.8.** No upstream checkout or dependency installation was required. The exact LLVM library used by the probe was `libLLVM.22.1.dylib`; upstream's pinned LLVM binding version is 22.1.5, not an identical benchmark baseline.

The synthetic `zdas_add_u32` module defines a regular C ABI two-argument function. The same `newModule` lowering is used for two separately owned LLVM modules:

- Set host target and data layout, verify IR, transfer module/context ownership to ORC LLJIT, look up native function, call it and dispose resources.
- Set host target and target-machine layout, verify IR, emit a PIC object, link it with a C driver via installed `zig cc`, and execute it.

Both validate 40+2, unsigned modulo wrap (4294967295+1) and 7+13. The locally run corrected compile and execution sequence returned exit code 0:

```text
ORC JIT: 42, 0, 20 (PASS)
AOT object: 42, 0, 20 (PASS)
probe.o:    Mach-O 64-bit object arm64
probe-host: Mach-O 64-bit executable arm64
```

Observed sizes: object 520 bytes, linked synthetic host executable 50,120 bytes; `otool -L` shows only `libSystem` for the linked host, while the compiler probe depends on `libLLVM.22.1.dylib`. These are synthetic artifact observations, **not** an improvement measurement or evidence that full Daslang AOT has no runtime dependencies.

The first attempts caught a Zig 0.17 CLI cache option mismatch and a removed/missing LLVM C API context getter. Both were corrected. The final run reused only its own isolated scratch cache to avoid an unnecessary compiler rebuild; it used the same build/JIT/object/link/run steps as `scripts/probe.sh`. Shell syntax and Zig formatting checks passed. The wrapper insists on a fresh output directory and never installs packages or removes existing files.

Remaining: build the pinned upstream frontend and runtime and run `-jit`/`-jit-no-cache`/`-aot`/`-exe`/`-lib` baselines, then bridge one real analyzed function. No Daslang source was parsed or executed in P1, no provider integration or other OS/architecture was tested, and AOT advantage remains unproven. No meaningful size/time ranking from this tiny test is possible.

The subsequent typed-record consumer and expanded boundary tests replace the fixed-body probe; see [[BRIDGE_V1]] for current evidence.
