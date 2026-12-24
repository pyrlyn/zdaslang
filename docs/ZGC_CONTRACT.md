---
title: "ZGC candidate contract: preserve the upstream memory model first"
tags:
  - zdaslang
  - spec
---

# ZGC candidate contract: preserve the upstream memory model first

**Merged upstream pin (consumer integration not yet reverified):** the source now follows ZGC PR #34 at exact commit `44ecaabc0cd7ebc1790cfe81fff5bbc8cf2abc3c` (Zig resolver hash `zgc-0.1.0-qQGyHpLIBwBt5zKZkkJPJyNA2NHITUSCqFT9HxCXXv9n`). Before merge, rerun the isolated managed probe/executor. All measurements below remain historical, not evidence for this new pin.

Previously verified optional pin [Pyrlyn ZGC `426c62c76416a560e568f7e190f3bf2186f67da9`](https://github.com/pyrlyn/zgc/tree/426c62c76416a560e568f7e190f3bf2186f67da9), Apache-2.0. It incorporates separately approved [ZGC #30](https://github.com/pyrlyn/zgc/pull/30) with opt-in fallible RC allocation. **Linked only into the standalone bridge-owned managed POD proofs**, not the normal stock interpreter/JIT/Context heap. See the [[MANAGED_EXECUTOR_V5|isolated V5 source executor]] for real analyzed-source result and controlled failure mapping; the historical first managed-store proof below predates this pin. This remains a compatibility investigation, not a silent heap replacement.

## Why it is not a drop-in allocator

The pinned [kxgc.h](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/kxgc.h) exposes `KXGC_API_VERSION=1`. Its object contract includes word-0 RC/count and collector color/buffer bits, word-1 `KxVTab` pointer, `rel/trav/relo/freemem` callbacks, and optional cycle-layout descriptors. Generated owners do retain/release fast paths and call `rt_alloc`/`rt_alloc_trace`, `rt_free`/`rt_free_trace`, possible-root/dead hints. Deferred collectors additionally require `rt_gc_log_inc`, `rt_gc_log_dec`, `rt_gc_write_barrier`, `rt_gc_free_later` and supporting runtime/TLS/drain callbacks. Raw Daslang object bytes and borrowed C++ pointers do not have this header/vtable/refcount discipline; passing them unchanged to ZGC would be wrong.

At the pinned [upstream Context setup](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/runtime/context.cpp), each `das::Context` owns separate `heap`, `stringHeap` and constant string storage/roots. `persistent_heap` selects linear/persistent policies; `gc` is optional. [AnyHeapAllocator](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/heap.h) requires raw byte allocate/free/reallocate, ptr ownership/validity, mark/sweep, reset/shrink, limit/error handling, heap instrumentation and counters. String storage has its own interning/reclaim rules. [SimNode_DeleteStructPtr](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/src/simulate/simulate.cpp) frees the appropriate pointer and explicitly clears it; `var inscope` adds cleanup before scope exit. Pointer aliases share one payload; the pre-delete pointer identity, deterministic explicit deletion, scope finalization, C++ layout, panic semantics and thread/context ownership are observable. The compiler's AST GC (`gc_root`) is a separate subsystem, and stays upstream-owned.

## Gate for a source-integrated managed adapter (remaining future work)

- Start with a separate explicitly managed object class/subheap and an opaque generation-checked handle or wrapper that has the exact pinned KX header/vtable. Do not cast arbitrary `T?`, `void*`, arrays, tables or host buffers to that wrapper. A payload visible to legacy/native code must preserve its size/alignment/address and cannot move unexpectedly; explicit borrow/pin lifetime and release must be defined. Preserve source-language semantics (no new syntax required) and keep incompatible allocations in stock runtime.
- Generate ownership transitions only for a proved compatible type: clear owners versus borrowed references, copy/move/drop, tracing children and roots, write barriers, pending release, pin/unpin, cycle/finalizer ordering, panic/unwind and context/thread isolation. No double finalization or freeing through both allocators. Respect manual `delete` nulling exactly; do not replace it with eventual collection. Preserve existing context reset/clone/shared-global and string behavior. Require exact KX API version, one collector implementation per process, no symbol collisions, and validate callbacks before exporting the managed adapter.
- Test acyclic and cyclic managed-only fixtures, borrowed/pinned native callbacks, explicit delete and inscope cleanup under both normal and exceptional paths, pointer equality/alias writes, nested arrays/tables/string interning, allocator limits/realloc, clone/context shutdown, root traversal and thread barriers. Stock and candidate must match return values, diagnostics, finalizer order, live-object behavior and no leaks/use-after-free under the appropriate sanitizer/leak fixtures. Invalid or unproved ownership must be declined before generating candidate code.
- Only then compare representative heap churn, live/RSS/peak bytes, allocation/deletion throughput and p50/p95/p99/max pauses, including compiler/runtime changes and matching GC/heap policies. Keep the default stock allocator until correctness and measured benefit are established. A separate allocator/RC integration is not bundled with the pure scalar JIT path.

## First actual stock memory-lifetime fixture (verified, 2026-12-03)

`fixtures/memory_lifetime.das` exercises one explicit `new` of a U32 struct, a raw alias observing the payload mutation **before** deletion, explicit `delete` nulling its owner (panic if not null), and a second `var inscope` allocation cleaned on function return. It never dereferences the old alias after deletion. The independent checksum is `(a + b + b + 1) mod 2^32`. `options force_allocate_on_stack=false` explicitly forces actual heap allocation for this semantics fixture, not an optimized performance baseline.

The upstream-only interpreter probe uses `CodeOfPolicies.persistent_heap` false/true in separate processes, verifies the pure C host signature and actual stock interpreter dispatch, executes the same 52 sample/boundary pairs under each policy, and measures `Context.heap` allocation/free/requested/deleted counters before/after. Native/ZGC code is not used, and no LLVM target initialization is needed in these memory-only modes.

```text
memory status 0: stock linear heap: 52 checks, allocations=104 frees=104 requested=416 deleted=416 live_before=0 live_after=0
memory status 0: stock persistent heap: 52 checks, allocations=104 frees=104 requested=416 deleted=416 live_before=0 live_after=0
frontend status 3: unsupported exported signature/effects
memory-refusal: no native consumer called (PASS)
```

For this fixture, each policy actually allocated/freed two 4-byte objects per call, and requested/deleted bytes and live allocation matched. This records stock allocator semantics; reserved memory/overhead and GC pause performance are not inferred. The existing V1 exporter still refuses the memory fixture before native callback (neither LLVM nor ZJIT hides unsupported memory effects). These checks establish a first real oracle for later compatibility work, **not ZGC integration or superiority**. Reproduce via `scripts/frontend_probe.sh`, or invoke `zdaslang-frontend-probe memory-linear|memory-persistent|memory-refusal <pinned-root> <fixture>` against its isolated build.


## Historical first isolated ZGC managed-POD proof (verified 2026-12-03)

The exact first-party package at `25d2cc4af5c139c217bfca88549cc734dc5f0ed8` (`kxgc` 0.1.0) was fetched into an isolated checkout and Zig package cache, verified content hash `kxgc-0.1.0-qQGyHticBwCoXd748037m8vLMkwqou8L6CrJisZTdzjb`. Pinned license Apache-2.0, accompanying NOTICE (`zgc`, Copyright 2026 pyrlyn); preserve applicable notices when distributing linked binaries. No vendored edits, no installations. Zig 0.17.1, arm64 macOS 27.0.1. Only the opt-in `gc-rc` **actual consumer static archive** from the package is linked, with `-Dleakcheck=true`, pool disabled, no deferred/traced collector. Its runtime host is the package's `runtime_host.zig` (expects consumer runtime callbacks), not a mock collector. `src/zgc_runtime_hooks.c` includes the exact `kxgc.h`, asserts API version and 64-bit KxVTab layout, implements only this bounded probe's consumer clock/panic/flags/leak-accounting callbacks. The actual pinned [`rc.zig`](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/src/rc.zig) forwards `rt_alloc/rt_free` to [`regions`](https://github.com/pyrlyn/zgc/blob/25d2cc4af5c139c217bfca88549cc734dc5f0ed8/src/common/regions.zig), with actual leakcheck hook and region tags; it is plain immediate RC (`rt_gc_collect` no-op, zero collector stats), not a trial-deletion, incremental or epoch cycle collector.

```sh
# Same project build config needs an existing LLVM 22 llvm-config; this
# standalone native executable itself does NOT link LLVM or Daslang.
export ZIG_LOCAL_CACHE_DIR=/isolated/zig-local-cache
export ZIG_GLOBAL_CACHE_DIR=/isolated/zig-global-cache
zig build test-zgc-managed -j1 -Dzgc-managed-probe=true -Dllvm-config=/existing/llvm22/bin/llvm-config --summary all
```

Default builds never request the lazy ZGC package or link any collector into their interpreter/native executables. This standalone proof has only `libSystem` dynamic linkage (`otool -L`); `nm` confirms actual `rt_alloc`, `rt_free`, `rt_gc_name`, `rt_leak_obj` symbols. The managed `Pod` is an `extern` Zig struct with exact KX count/header at byte 0, KxVTab pointer at byte 8, U32 payload at byte 16, 24-byte total structure with reserved padding. Both Zig mirror and C header layout are checked. `rt_alloc` returns only bridge-owned storage; creation initializes header count 1 and its own class vtable, no color/buffer/traced flags. vtable `rel` decrements validated count, at zero invokes its `freemem` which checks zero count, increments the deterministic finalization counter and calls real `rt_free`. `trav/relo` no reference fields, `cyclic=null`. No stock heap pointers, native-binding objects, strings, tables, AST GC roots or arbitrary `void*` imports are accepted. No linking simultaneously with another collector.

### Ownership and refusal contract

`src/zgc_probe.zig` uses a private bounded single-thread store, non-copyable by convention in this experiment. Its domain ID, token kind, slot and monotonic generation are checked before resolving any internal pointer. Separate generations are globally issued *within the domain* across both owner and borrow token kinds, never recycled, so a stale copy or changing a borrow's kind alone cannot become a live ownership token. Each retained owner is a separate token and increments exactly one KX count; releasing one invalidates its token/nulls the optional handle before decrement, and another owner remains live until last release. The object slot is cleared before freeing the last count. Borrow tokens hold no reference, are tied to one live owner; the owner cannot release while its borrow is outstanding. Close the borrow explicitly, then delete/release the owner; stale borrow/owner, double close/drop, bad slot, foreign store domain or inappropriate kind returns structured Zig error *before* any KX pointer access. No raw pointer import interface exists. This is a trusted internal token model, not a cryptographic/untrusted-process capability or stock pointer representation. Finite capacity (8 objects, 16 owners, 16 borrows), no allocation/refcount change when the tested owner/borrow capacity is exhausted; closing a store with live ownership is a refusal, not implicit hidden cleanup. Scoped cleanup uses Zig `defer`, including a deliberately returned error that first closes a borrow then releases its owner. No C++ panic/unwind, native agent threads or collector mutation barriers are tested.

### Observable stock-equivalent subset and actual accounting

The separate bridge-managed fixture is *not* compiled Daslang `new/delete` and not an allocator swap. It performs the same 52 sample/boundary pairs as `memory_lifetime.das`: create an owned U32 object, borrow an alias, mutate payload and observe alias before deletion, close borrow and null owner on explicit release, allocate a second scoped object and clean up on return. Independently check `(a+b+b+1) mod 2^32` and zero live objects after every call. Explicit borrow-close is stricter than the original raw alias semantics; we only claim parity of these observable valid results/lifetime, not a drop-in pointer API. `retain`/distinct owner, stale copied token and slot-generation reuse, foreign domain, wrong/altered-kind, invalid index, borrow-before-delete, capacity and synthetic error-return cleanup are additional managed-only gates. Actual collector hook and finalization counts, not just a simulated refcount, are verified:

```text
managed fixture: 52 stock-equivalent checksums, 104 real RC alloc/free, 104 finalizations, live=0 (PASS)
ZGC rc managed-only: actual alloc=109 free=109 finalizations=109 live=0; retain/borrow/stale/foreign/capacity/cleanup gates PASS
region: rc allocated=109 freed=109 traced=0
region: trace allocated=0 freed=0
region: collector runs=0 visits=0 outside-trace=0
```

All actual library build/run steps passed. Total 109 includes the 104 checksum-fixture objects and five ownership/capacity/error objects. Re-ran the **unchanged** stock interpreter linear and persistent memory fixture in separate processes: each still 52 checks, 104 allocations/frees, 416 requested/deleted payload bytes, live before/after 0; previous native exporter continues to refuse this memory fixture before callback. Default ABI tests remain green (existing 16/16 build result cached) with no ZGC artifact requested. The managed KX object has extra header bytes and leakcheck's region prefix; these are correctness counters, not memory/throughput/GC pause comparisons. No sanitizers or exhaustive UAF/cycle/finalizer/pin/thread tests in this slice.

### Historical next safe source integration (partially fulfilled by V5)

Do not replace `Context.heap` or reinterpret its 4-byte `ZdasCell`. A future typed bridge extension should emit explicit managed allocate/retain/release/borrow/end-borrow/payload operations exclusively for a proven non-escaping U32 POD local or opted-in separate managed object class; use exact analyzed variable identity, ownership and alias/escape/finalization proof, source scope cleanup, no alias valid after deterministic delete, no raw C++/Context pointer transfer or arbitrary field/reference storage. If owner or raw alias semantics cannot be proved, leave the stock object on the stock allocator and refuse the candidate path. A real native-managed fixture must be derived from analyzed source, compare stock outputs and exact ownership events, and keep the default stock allocator. Only after this proof, consider traced reference children, cycle layouts/traversal, collector-specific retain/write barriers and deferred release, root/pin/thread/clone/context lifecycle, aggregate/string compatibility and representative leak/sanitizer/performance tests. **No wholesale GC compatibility, stock memory replacement or AOT superiority claim.**
