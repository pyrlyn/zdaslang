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
