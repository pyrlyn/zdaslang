---
title: "Managed source gate (design only; not enabled)"
tags:
  - zdaslang
  - spec
---

# Managed source gate (design only; not enabled)

The current opt-in ZGC proof is a host-owned acyclic U32 POD store, not a compiler for the stock memory fixture. This gate is deliberately not implemented until the analyzed constructor/finalization and error paths can be verified. A source spelling match or successful stock checksum is insufficient. The existing memory refusal before native callbacks stays in force.

## Evidence from the exact pinned frontend

At Daslang `354993026c249ba1c13dd4393b54e34681777951`:

- [`ast_expressions.h`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/ast/ast_expressions.h): `ExprNew` has a resolved initializer function as an `ExprCallFunc`, `typeexpr`, `initializer` and `allocate_on_stack`. `ExprField` has resolved `fieldRef`, `fieldIndex` and write/dereference flags. `ExprDelete` has an operand, optional size and native flag. `ExprLet` carries variables and inScope, and `ExprBlock` has a separate `finalList`.
- [`ast_infer_type.cpp`, InferTypes::visit(ExprDelete)](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_infer_type.cpp#L3078-L3167): before native deletion, inference can resolve a finalize overload, replace deletion with a generated ExprCall, or synthesize a pointer finalizer. Checking only the source token delete or the generated flag does not establish that cleanup is effect-free.
- [`ast_infer_type.cpp`, in-scope local handling](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_infer_type.cpp#L5769-L5818): inference creates a delete for the exact local, inserts it into the owning scope's finalList, or uses a different lowering for generators. A visitor that only sees the ordinary block list misses cleanup.
- [`ast_simulate.cpp`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_simulate.cpp#L1654-L1715): deletion chooses different runtime nodes for class/structure/tuple/variant/handle/array/table, uses structure persistence and lambda flags, and requires special class size expressions. [New simulation](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/ast/ast_simulate.cpp#L1793-L1835) uses the resolved initializer and potentially wide signature, and distinguishes handles, persistent structures and arrays.

Consequently the proposed exporter must prove the **final analyzed** tree and exact referenced declarations (including generated initializer/finalizer bodies), not just field count, names or original syntax. In particular, the stock fixture's null guard contains a panic call and its scope helper is a separate function with cleanup. No blanket waiver of mayRaise, unsafe, generated calls or finalList is permitted. Stock OOM and runtime error propagation are not yet matched by the ZGC probe; no Context-installed managed dispatch is allowed.

## Proposed V5 managed records

Separate version from scalar V1-V4; no pointer values, C++ types, addresses or raw Context handles cross the ABI. Bounded record array and typed parameter/temporary indices; opcodes:

| Record | Required abstract-state transition |
|---|---|
| ALLOC(owner, scalar) | unique fresh owner slot; acyclic single U32 field |
| BORROW(alias, owner) | owner live; fresh alias slot |
| LOAD(temp, owner-or-alias) | live matching token |
| ADD_WRAP_U32(temp,lhs,rhs) | both typed and defined |
| STORE(owner,scalar) | live owner; only resolved U32 field |
| END_BORROW(alias) | live alias; no later reference |
| DROP(owner) | live owner with no active aliases; slot becomes null |
| ASSERT_NULL(owner) | statically dropped owner; never substitutes a general panic |
| RETURN(scalar) | all owners/borrows dead; U32 result |

The bounded verifier validates the complete record list, exact ABI version and zero reserved fields, operand kinds/indices, single assignment, fresh/live/dropped owner distinction, alias-to-owner relation, type, order, and no outstanding ownership at return **before any managed execution callback or allocation**. End-borrow insertion is permitted only after last read with proof no escaping pointer, field, address, external call or closure. Scoped cleanup lowers from exact owning scope and proven finalList; any additional cleanup or control-flow edge is refused. Initially straight-line only: no loops/branches except the proven null guard unreachable after drop, no arbitrary calls except a separately verified bounded pure scoped helper whose records can be inlined. No plain raw pointers are accepted. Error/OOM behavior needs its own proof before enabling source execution.

## Acceptance and negative tests before integration

1. Inspect the actual analyzed fixture (including generated constructor, finalizer, resolved add/field/arg declarations, finalList and null comparison); validate one nonpersistent non-class non-lambda noninherited POD structure, one U32 field with exact offset and identity, no annotations/hooks/extra fields/initializers and no user-defined finalizer. Establish exact stock new/delete/error behavior. Reject instead of deriving facts from syntax.
2. Export a candidate only after proving the entire reachable body and each resolved helper's exact identity. Existing stock oracle independently runs all 52 boundary/sample pairs under both linear and persisted heap policies. No native execution before proof.
3. Verify records independently in Zig; run via existing private Store, compare all sample results against stock and independent wrapping arithmetic. Check each invocation has two actual allocations, frees and finalizations; live count returns to zero; on validated failure no leak and no partial publication.
4. Compile valid unsupported variants with external call, escaping/returned pointer, storage into another field, extra field, non-POD/type mismatch, owner reassignment, read after delete, alternate finalizer, conditional early exit, nonempty unrelated cleanup, persistent/class/array object, or changed null guard. A parser rejection is not evidence of an exporter gate: distinguish frontend compile failure from exporter semantic refusal. Require no managed callback or allocation on every unsupported exported candidate; malformed record tests exercise the Zig verifier separately.
5. Keep stock Context heap unchanged. Only an audited opt-in managed source path may use the store; stock unsupported functions remain on stock allocator/interpreter. No collector substitution and no AOT/performance/GC compatibility claim.

Current result: **read-only source audit and gate design, not verified V5 lowering**. The exact constructor/finalizer identity, lifetime and error-flow proof is larger than a token-pattern slice. Existing stock memory fixture and standalone RC proof are retained unmodified; no new build or benchmark was run. Next bounded step is an analyzed AST inventory (no runtime callback) including every linked initializer/finalizer and finalList, then derive acceptance rules from that evidence before implementing the verifier.

## Actual analyzed AST inventory (2026-12-03)

Added diagnostic-only `zdas_frontend_managed_inventory`; one invocation per process, trusted local fixture, compile/analyze only; no Context simulation, no managed callback/records, no ZGC link. The read-only upstream ConstVisitor visits normal and final lists, follows encountered exact Function pointers transitively, labels function/variable/structure identity with per-run stable ordinal IDs rather than addresses, and reports field declaration identity, resolved builtins, effects/mayRaise, and allocation flags. The 128-entry identity limit is not a general resource limit for arbitrary inputs; the printed node count counts visitor events (some leaf nodes receive nested callbacks). The diagnostic text is NOT accepted as a compiler input or semantic proof.

Reproduce using existing pinned isolated adapter:

```sh
cmake --build .probe-frontend-build --target zdaslang_frontend --parallel 1
python3 scripts/managed_inventory.py .probe-frontend-build/bridge-lib/libzdaslang_frontend.dylib .probe-upstream-3549930 fixtures/memory_lifetime.das
```

Observed **final analyzed** primary fixture (compiler status 0, 8 distinct resolved declarations, 18 variable identities, one structure, 69 visitor events):

- Source `new ZdasCell(value = a)` and helper allocation are **ExprAscend(stack=0) -> ExprMakeStruct(constructor=null)**, not ExprNew in the final AST. The exact structure identity is shared by both allocation and field access nodes, size 4, persisted/class/lambda/parent flags false, sole U32 field offset 0, no field initializer or annotations. The initializer uses exact argument identity a (or helper b). FieldIndex is -1, but resolved FieldDeclarationRef index is 0 and owner identity is the same structure; checking fieldIndex alone would reject valid input or misidentify it.
- Owner variable #3 ptr, alias #4 borrowed is a const raw pointer copy from exact #3, field mutation resolves the builtin `$::+=` (SetAdd, effects=true, mayRaise=false), destination is a resolved field of #3, read captures U32 #5 first from field of #4. Later return reads #5, not the alias. Explicit delete has become a call to exact generated pointer finalize declaration #3, passing the owner by mutable reference. Subsequent null guard uses exact pointer builtin `$::!=` (NotEqu, void-pointer operands) against null then an actual builtin panic with hidden context/line arguments. This must be recognized as a proven unreachable guard only after proving the entire finalizer.
- Pointer finalize #3 is generated and mayRaise/effectful; its body tests `__this != null`, then calls a second resolved generated structure finalize #8 on ExprPtr2Ref of the exact argument, performs ExprDelete(native=true, no size operand), and copies null to the exact same mutable argument. Finalize #8 has one ExprMemZero of its exact structure argument (nested leaf visitor events may duplicate that node). Neither function can be accepted merely by name or generated flag.
- The separate helper #7 inscope_value is effectful and mayRaise; its ordinary block has three entries and a separate **finalList of one entry**. Local #17 is marked inScope; allocation and SetAdd are the same identities as above, scalar return reads its named field, and the final list calls the exact pointer finalize #3 on #17. No hidden arbitrary call was accepted. The complete source shape makes a narrow verifier plausible, but error/OOM semantics and proof of the exact zeroing/finalizer, alias-last-use and unreachable guard are still required.

Also compiled four disposable, unexecuted variations of the fixture (absence of a managed callback is unconditional, not yet a semantic exporter gate):

| Variant | Diagnostics observed |
|---|---|
| extra field `extra : uint = 0u` | compile OK; two fields, size 8, extra offset 4, initializer present (must refuse V5) |
| inserted `print("not executed")` | compile OK; extra resolved builtin print, effects=true (must refuse V5) |
| return string instead of U32 | compile failed, status 2 incompatible return type |
| read borrowed.value after delete rather than saved scalar | compile OK; late alias reference in return appears in inventory (must refuse V5, do not interpret or run it) |

The negative variants were generated by straightforward source substitutions in an isolated scratch directory and never executed. Compile success here means **inventory success only**; no claim that a V5 ownership verifier exists or that these compiled variants were refused by such a verifier. No benchmark. Existing scalar ABI and opt-in ZGC managed-store proof are unchanged.

Next bounded implementation should use the proven shape above with actual typed node checks (including ExprAscend/ExprMakeStruct, nested finalize body and finalList) and an independently tested abstract-state verifier, not hardcode the text output or fixture names as acceptance. Preserve all existing refusal gates until stock error/lifetime equivalence is established.

## V5 pointer-free abstract ownership verifier (synthetic stage)

The new fixed-size `bridge_managed_v5.h` and `bridge_managed.zig` specify and check a 544-byte target-local value record with 32 inline records (no imported pointers). Exact signature U32(U32,U32), one acyclic U32 payload kind, trusted surrounding expected function ID, explicit version/size and zero flags, canonical unused operands and zero unused trailing records. Owner (8), borrow (16) and scalar (32) indices are distinct namespaces; scalar slots 0/1 are inputs, others are single-assignment; owner/borrow slots never reuse in the linear function. Owner slot tracks fresh/live/dead and outstanding borrow count; alias records track exact live owner identity and fresh/live/dead. Loads and stores require live ownership, end-borrow must precede drop, null assertion requires a proven dead owner, and the only return must be final, with defined scalar and no live owners/borrows. Wrapping U32 add and a constant opcode complete the synthetic scalar path. No pointer arithmetic, escape, arbitrary field, external call, print, branch, retain-to-external or exception opcode exists.

`verify` uses bounded stack arrays only (no allocator parameter, no collector or runtime link, no managed callback): it walks the full snapshot and returns a summary or a typed rejection. The synthetic fixture mirrors the inventoried allocation, alias observation, explicit drop/null guard and in-scope helper cleanup ordering; it is not emitted by the actual frontend. Negative tests exercise malformed headers/operands/count/identity, stale and duplicate owner/borrow and scalar identities, missing cleanup, false null and invalid flow, unsupported opcodes and an execution-hook counter that increments only after successful validation. A separate C header layout assertion matches the Zig extern layout. A future consumer must validate and execute the same immutable/private snapshot; there is no runtime executor yet. Arbitrary malicious source could be mistranslated to plausible records by an incorrect producer; this verifier cannot detect elided source effects. The source producer still needs the full AST proof of constructor/finalizer, exact field and scoping, alias nonescape, error/OOM semantics, and no hidden effects. The existing compile-to-native memory refusal remains.

Reproduce with `zig test src/bridge_managed.zig` or project `zig build test-managed-v5 -j1 -Dllvm-config=.../llvm-config`; suite included in ordinary bridge tests. No ZGC library required.

Verified on arm64 macOS / Zig 0.17.1: standalone four V5 tests passed, C11 and C++17 header static layout checks passed, integrated bridge build 6/6 steps successful (four new V5 tests passed, existing scalar ABI suite cached). No collector requested by these tests; zero synthetic execution-hook calls across rejected cases, one after valid complete validation. This is not a source execution, memory allocator or speed result.

## Real typed V5 snapshot, still no execution (2026-12-03)

Added a deliberately narrower source fixture, `fixtures/managed_source_minimal.das`: exact six-statement linear body (new one U32 cell from arg0; alias; SetAdd field with arg1; capture scalar alias read; explicit delete; return captured scalar). Unlike the original memory oracle there is no panic guard or scoped helper. The ordinary successful result is structurally a+b modulo 2^32, but this slice does **not** run either stock or managed execution.

The opt-in diagnostic entry `zdas_frontend_managed_export_v5` compiles/analyzes the trusted local source with pinned compiler, proves this specific analyzed shape using exact variable and declaration identities, rejects any different block length/finalList, allocation-on-stack, non-single POD layout or constructor hook, checks the actual ExprAscend/ExprMakeStruct fields and initializer, alias nonescape via exact whole-body use pattern, resolved SetAdd policy builtin/signature/binding, fieldRef and U32 result. The generated pointer finalizer is traversed structurally (exact null comparison, nested generated structure finalizer which must be one MemZero of its same argument, native delete, no-promotion null copy of the same pointer). A declaration being generated is not sufficient. The analyzed write field has underClone=true for SetAdd; the generated null copy has no_promotion and its destination underClone=true; these exact pinned flags are accepted only at those operations. The proof is intentionally brittle and exact, not whole-language ownership/escape analysis. A different shape (including old fixture) stays refused. Source macros/other frontend effects beyond these trusted local fixtures are not a supported input scope.

After the complete proof, nine ordinary-path pointer-free V5 records are returned: alloc/borrow/load owner/add/store/load alias/end borrow/drop/return. Independent Zig verifier receives the copied value snapshot via a tiny proof-only C ABI, checks expected pinned function ID and 1 allocation/1 drop/peak1 abstract count. The Python harness additionally checks exact header (544 bytes, 9 records, identity 10613131795583708796), operation/operand sequence and zero unused records. No managed allocator or Context installed, no callback, no runtime execution. These are abstract event counts, not observed RC events. All rejection paths in the harness return an all-zero snapshot.

```sh
# Existing isolated pinned adapter (no upstream rebuild necessary)
cmake --build .probe-frontend-build --target zdaslang_frontend --parallel 1
# macOS syntax; use .so output name on Linux
zig build-lib src/managed_verify_probe.zig -dynamic -lc -femit-bin=.probe-2/libzdas_managed_verify.dylib
python3 scripts/managed_source_proof.py .probe-frontend-build/bridge-lib/libzdaslang_frontend.dylib .probe-2/libzdas_managed_verify.dylib .probe-upstream-3549930 fixtures/managed_source_minimal.das
```

Actual arm64 macOS/Zig 0.17.1 results: two compile/analyze source positives (original and renamed type/field/local identities), each independently verified by Zig; seven compile-valid semantic refusals (extra field, print, post-delete alias read, guard/panic, user-defined finalizer, wrong mutation argument, original scoped/panic memory fixture); one compile failure (wrong return type). All expected statuses passed; no source execution, no new ZGC count or parity result. User-defined finalizer was declined by actual generated pointer-finalizer body structure, not source name matching. Refusal is a property of this exact test gate, not a general source security boundary.

**Next gate before any execution**: ordinary-path proof does not establish allocation failure/stock panic and unwind semantics, nor full cleanup behavior outside the exact explicit-delete shape. Establish an explicit managed executor contract and error/OOM behavior on independently controlled fixtures, or leave execution disabled. Keep current stock runtime memory paths unchanged. No AOT or performance claim.

## Historical executor safety gate: blocked by original pinned allocator failure contract

Read-only review of the exact linked ZGC candidate `25d2cc4af5c139c217bfca88549cc734dc5f0ed8` shows that its nominal optional-pointer RC export **does not return null on real host allocation failure**:

- [`src/rc.zig`](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/src/rc.zig#L10-L15) exports `rt_alloc(size) ?*anyopaque` and delegates to `regions.rtAlloc`.
- [`regions.zig`](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/src/common/regions.zig#L488-L507) uses a non-optional result. In the actual probe configuration (leakcheck=true, pool=false), it increments leak and region counters **before** calling host.malloc with the region prefix. A failure is not a transactional error.
- [`runtime_host.zig`](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/src/runtime_host.zig) uses [`lib/host_util.zig`](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/src/lib/host_util.zig#L7-L16): `malloc(n) *anyopaque { return c.malloc(n) orelse oom(); }`, and `oom() noreturn` calls `rt_panic("OutOfMemoryError")`. Existing proof's C consumer hook `src/zgc_runtime_hooks.c` aborts on rt_panic. The Zig Store's optional pointer check cannot recover from that noreturn path. Replacing abort with a C++ exception or longjmp across Zig frames is not a supported recovery technique and would skip ownership cleanup; pre-checking available memory cannot guarantee allocation success.

The desktop stock contract differs. At pinned Daslang `354993026c249ba1c13dd4393b54e34681777951`, [SimNode_Ascend](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/simulate_nodes.h#L3531-L3563) calls Context::allocate for nonpersistent heap allocations; [Context::allocate](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/simulate.h#L360-L365) calls throw_out_of_memory on null for nonzero size; [runtime/context.cpp](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/runtime/context.cpp#L810-L840) reports requested size and usage/limit via throw_error_at (desktop), then [simulate_exceptions.cpp](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/simulate/simulate_exceptions.cpp#L25-L64) records error and either C++ throws or longjmps when throwBuf exists. Existing probe CMake has DAS_CPP_EXCEPTIONS=OFF, and [evalWithCatch](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/simulate/simulate_exceptions.cpp#L188-L228) establishes the jump buffer and restores ABI args, CMRES, depth/stack watermark on failure. This is not a guarantee that arbitrary stock finalList runs on every error; inspect/test the precise source path before claiming that. Wasm's special nonallocating exit path is separate and outside this desktop proof.

Verified controlled stock test using existing adapter and temporary original fixture with `options heap_size_limit = 1`: both linear and persistent heap policies return frontend status 4, "stock interpreter panic" via existing evalWithCatch oracle rather than terminate the process. No large allocation or real host OOM was attempted; this is a deliberately one-byte logical Context limit, not a host allocator fault. The diagnostic does not inspect stock exact exception text or cleanup counters during failure. Reproduce:

```sh
python3 scripts/managed_stock_limit.py .probe-frontend-build/bridge-lib/libzdaslang_frontend.dylib .probe-upstream-3549930 fixtures/memory_lifetime.das
```

**Decision:** do not enable a V5 record executor or actual-source ZGC run at this pinned collector revision. Injecting a synthetic failure before alloc or after a borrow is useful for a future test of local ownership rollback, but it cannot exercise or account for the real fatal noreturn API, and leakcheck counters advance before host allocation. We already proved ordinary successful RC ownership and synthetic error-scope cleanup in the standalone managed-store probe; do not conflate that with real allocator failure handling. No new executor, no managed execution, no stock OOM/exception parity, no global heap substitutions.

Unblock with a reviewed ZGC revision (or separately approved narrow upstream library change) exporting a genuinely fallible transactional allocation entrypoint that returns status/null with no region/leak counters changed on failed allocation and no trap/unwind; preserve behavior of existing fatal API for its users. Test allocator failure through a bounded injected allocator in isolated process, no system OOM. Once fallible API exists, an isolated executor can copy and verify the immutable V5 records, maintain bounded owner/borrow ledgers, close borrows then release owners on structured failures, test injected fail-before-allocate and fail-after-every-state-transition with exact actual instrumentation and no live count, return an ordinary C ABI status, and then establish successful minimal-source parity and source-specific failure mapping separately. A caller must never longjmp/throw through the Zig frame; any stock error raising is performed only after executor cleanup and return. No automatic fallback/re-execution after managed side effects.

## Fallible RC gate resolved separately

The old allocator blocker was resolved by owner-approved ZGC [#30](https://github.com/pyrlyn/zgc/pull/30), merged as `426c62c76416a560e568f7e190f3bf2186f67da9`; its exact PR head passed the full Linux/macOS four-mode CI. The [[MANAGED_EXECUTOR_V5|isolated V5 managed executor]] now verifies and executes this exact minimal source shape, including real controlled allocation failure and cleanup before stock-side exception mapping. The original compile-only diagnostic entry is unchanged and performs no execution. Normal JIT/Context dispatch remains unchanged, and no arbitrary stock heap or pointer is imported.
