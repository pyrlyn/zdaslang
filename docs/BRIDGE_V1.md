---
title: "Typed scalar handoff — V1 (initial synthetic proof)"
tags:
  - zdaslang
  - spec
---

# Typed scalar handoff — V1 (initial synthetic proof)

`src/bridge_v1.h` is a deliberately narrow **process-local C ABI**, not a serialized file format or public long-term API. A compiled C producer supplies `zdas_function_v1` and its borrowed arrays. Zig ingests them once, validates every record and copies them to an owned immutable typed tree/DAG (`src/bridge.zig`). No frontend object pointers cross the boundary. A trusted producer must supply a valid, aligned header and readable, stable arrays for the declared lengths; this API is not an untrusted-pointer validator. No pointers are persisted, and function IDs are opaque identities, not a linker symbol or cache key.

V1 accepts only a plain by-value unsigned 32-bit result and arguments, with at most 8 parameters and 1024 pure scalar nodes. Node IDs are zero-based/topological; all binary operands must precede their use, so forward references and cycles are rejected before LLVM. Opcodes are explicit modulo arithmetic (`ADD_WRAP`, `SUB_WRAP`, `MUL_WRAP`), parameter references and U32 constants. Every record has an explicit type; integer values outside U32, malformed operand/return IDs, nonzero reserved fields, unknown versions/types/ops and null arrays are rejected. Optional line/column are preserved as metadata; debug emission is not implemented. Unknown/unsupported constructs must return a structured refusal rather than fall through to arbitrary LLVM IR or modify an existing module.

`src/lowering.zig` constructs function signatures and instructions from the owned records. Ordinary LLVM integer add/sub/mul provide the specified wrap semantics without `nsw`/`nuw`. Symbol names come from the trusted host. The module is verified before ORC publication or AOT object emission. This is **not** the Daslang `SimFunction` wrapper ABI; only regular host C-callable scalar functions are executed in the present proof.

## Mapping the actual pinned frontend (initial design)

The first narrow real adapter has since been implemented and tested; see [[FRONTEND_PROBE]] for actual source/stock interpreter evidence and limits. The following records the original extraction requirements.

Research pin: [GaijinEntertainment/daScript `354993026c249ba1c13dd4393b54e34681777951`](https://github.com/GaijinEntertainment/daScript/tree/354993026c249ba1c13dd4393b54e34681777951). These C++ paths and field names were inspected at that revision, not inferred from language syntax:

| Pinned upstream evidence | Required adapter rule (initial design) |
|---|---|
| [Embedding API](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/skills/cpp_integration.md), [ast.h](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast.h): `Module::Initialize`, `compileDaScript`, `Program::failed`, `Program::visit`, `Function::arguments/result/body`, `getMangledNameHash` | Own `ModuleGroup`, `FileAccessPtr`, `ProgramPtr`, diagnostics on C++ side; run upstream syntax, macros and type inference. Refuse any failed or ambiguous compilation, select an exact exported function by resolved identity rather than source spelling. Test interpreter first using upstream `Context`, `simulateProgram`, `evalWithCatch`. Keep the adapter-owned program/AST lifetime intact during extraction; release it only after copying. |
| [ast_typedecl.h](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast_typedecl.h): `TypeDecl::baseType`, `isRef`, `isRefType`, `getSizeOf64`, `getAlignOf` | Map only resolved simple `Type::tUInt`, verified 4-byte scalar value, no references/array dimensions/type aliases requiring additional handling. Keep source and target layout distinct. Reject unknown or incompatible types. |
| [ast_expressions.h](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast_expressions.h): `ExprBlock::list/finalList`, `ExprReturn::subexpr`, `returnFlags`; `Expression::type/at` and purity flags in `ast.h` | Start from a function whose body is exactly one understood return of a pure expression with no cleanup/finalizer/unsupported return convention. Preserve typed source coordinates and evaluation dependencies. Do not erase panic or runtime semantics. Use `Function::hasObservableEffects`/`mayRaise` plus explicit node whitelist; verify actual inferred tree before accepting. |
| `ExprVar::variable`, `argumentIndex`, `argument`, `r2v`; `ExprRef2Value::subexpr` | Map a parameter only when its resolved `Variable*` identity matches the selected function's own argument and the access is a plain by-value read. `ExprRef2Value` and implicit conversions must be inspected on the real analyzed AST; do not blindly erase references or assume all variable reads are arguments. Refuse local/global/closure/block/mutable references. |
| `ExprConstUInt::getValue` | Read the resolved unsigned constant, never parse the original literal spelling. |
| `ExprOp2::left/right`, inherited `ExprOp::op` and `ExprCallFunc::func`; `Function::getMangledName`, built-in flags and types | Allow only resolved canonical unsigned built-ins with a verified pinned behavior of wrapping arithmetic. Operator spelling alone is insufficient: overloads and derived `ExprCopy`/other op shapes exist. Check the exact runtime target/signature and known builtin identity/effects; reject user calls and unknown op nodes. Do not assume generic `rtti_isOp2()` implies arithmetic. |

First real fixtures were proposed in `fixtures/pod_uint.das` and `fixtures/pod_uint_invalid.das`; they had not been executed during this synthetic-only stage. Compile both against the pin, confirm invalid code produces diagnostics without emitted native output; inspect the *actual* analyzed shape (including any fold/inlining/ref-to-value transforms), adapt the restrictive exporter, report structured refusals, and compare native and interpreter on the same boundary grid. If the real stock runtime does not have the expected wrap behavior, change the typed contract before claiming parity. The production C++ producer API should expose explicit compile/select/export/release status with diagnostics and bounded arrays; implement it alongside real upstream integration tests. The initial V1 synthetic checks themselves did not establish an AST exporter. The later limited probe does these steps in a one-invocation C ABI callback rather than a persistent public session API.

## Verified synthetic evidence (2026-12-03)

AArch64 macOS 27.0.1, Zig 0.17.1, installed LLVM 22.1.8. `src/bridge_fixture.c` is a compiled C producer of two record arrays: `add(a,b) = a+b` and `affine(a,b) = (a+b)*3-b`, modulo 2^32. The LLVM probe no longer hardcodes their body in Zig. Both ORC and independently emitted/linked Mach-O objects called the two functions. Three explicit sample pairs and a 7x7 unsigned boundary grid were validated against wrapping Zig/C expressions for each function in each mode (104 comparisons per mode including samples):

```text
ORC JIT: add 42, 0, 20; affine 124, 4294967295, 47; 49 boundary pairs each (PASS)
AOT object: add 42, 0, 20; affine 124, 4294967295, 47; 49 boundary pairs each (PASS)
```

`zig build test` passed 7/7 focused tests: compiled C producer layout and values, independent ownership after producer mutation, version/size/reserved rejection, bounds and null arrays, unsupported types/ops, malformed graph/constant and a zero-argument constant snapshot. Zig formatting, shell syntax and diff checks passed. Test execution used the existing isolated scratch cache and a single job. No upstream checkout/build/adapter or Daslang parser/interpreter tests were run. This is a consumer/ABI proof, not source-language support, runtime integration, or an AOT performance claim.

The separately versioned [[BRIDGE_V2|V2 conditional]] extends the experimental decoder/provider only at a version-aware entry. V1 contract stays unchanged.
