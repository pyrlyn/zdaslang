---
title: "Isolated V5 exact-source managed POD executor"
tags:
  - zdaslang
  - spec
---

# Isolated V5 exact-source managed POD executor

The historical fatal-allocator blocker is resolved by owner-approved
[ZGC #30](https://github.com/pyrlyn/zgc/pull/30), exact merged revision
`426c62c76416a560e568f7e190f3bf2186f67da9`. Its exact PR head passed
[full Linux/macOS CI](https://github.com/pyrlyn/zgc/actions/runs/47193033410):
default, leakcheck, pool, plain-malloc (all eight full suites), with
actual C archive link checks. ZDaslang pins the verified package hash
`kxgc-0.1.0-qQGyHhbBBwDkoereWpCvjE6KjndhU6jk_ZeYuF5VaFm8`,
lazy and first-party Apache-2.0/NOTICE. No upstream package edits.

**This is a separate opt-in, trusted-source diagnostic executor.** It
does not install a native JIT node, replace `Context.heap`, import raw
stock objects/pointers, run arbitrary source, trace cycles, alter normal
runner behavior or advertise general allocator/GC compatibility.

## Ownership and failure contract

`managed_store.zig` shares the earlier generation-checked private KX
acyclic POD store with the old standalone proof, but uses the new
`rt_rc_try_alloc` API. A failed allocation returns a Zig error before
publishing a token/generation or slot. Each live object has the exact
24-byte KX header/vtable + U32 payload layout, with reference count 1
and no traced fields; the actual pinned RC archive's original
`rt_free` and leakcheck callback record successful allocation/free.
The bridge never imports or reinterprets the stock four-byte POD.

The executor copies the fixed-size V5 record, validates its complete
private immutable snapshot and trusted surrounding function identity
before opening a store, and follows the verified owner/borrow/scalar
records. No arbitrary operations or callbacks are accepted. On every
structured error, close outstanding borrows in reverse slot order,
then release outstanding owners in reverse slot order; check store
close and exact actual allocation/free/finalization counts before
returning an ordinary status and zero result for failure. No Zig
exception/longjmp/C++ unwind crosses its C callback.

Two distinct test mechanisms:
- Synthetic interruptions before the first and after every verified
  operation (including terminal return), to exercise rollback of every
  ownership transition.
- Real bounded allocator-edge failure in the exact linked RC archive:
  only the dedicated Darwin test executable links a tiny
  `__DATA,__interpose` dylib. Thread-local arming immediately around
  `rt_rc_try_alloc` refuses exactly one 40-byte malloc (24-byte KX POD
  plus 16-byte leakcheck prefix); all other calls use the real libc.
  A hit counter must equal one. It disarms immediately after the call,
  before cleanup and exception reporting. No actual memory exhaustion,
  environment/system setting, general allocator override or production
  failure-injection hook. Other hosts' test interposition is unverified
  and the dedicated target fails closed there.

## Real source and C++ boundary

The existing exact analyzed AST proof accepts only the six-statement
one-field U32 POD owner/alias read/write/delete/captured-return shape.
It validates source identity, finalizer/body, effects and aliases
before emitting the nine pointer-free V5 records. The new
`zdas_frontend_managed_execute_probe_v5` is separate from the existing
compile-only export and normal runner.

First the pinned stock interpreter executes the same 52 sample pairs,
under a private linear or persistent Context heap. Then the separate
executor callback runs the verified records and returns plain U32
and status; compare the stock result and independent wrapping sum.
The stock private test Context's logical heap limit is temporarily
set to 1 to test the exact minimal source's stock OOM, then restored.
This is not evidence of host OOM.

For the managed failure, a C++ `Context::runWithCatch` invokes the
test callback. The actual linked `rt_rc_try_alloc` returns NULL, Zig
returns normally after cleanup and reports status. **Only then** the
C++ side calls stock `Context::throw_out_of_memory(false,4,&line)`;
the stock catch observes "out of heap memory" and "requested 4 bytes".
There is no Zig frame on that exception path. The requested size
here is the source field payload, not the KX allocation's internal
overhead. Actual stock failure and mapped error agree on reason and
requested bytes, not the full usage/limit text or arbitrary exception
semantics. The stock heap pointer/counters remain unchanged by
managed callbacks. A separate explicit fresh invocation after
clearing the error succeeds; the failed invocation is never replayed
or automatically rerouted.

## Verified results (macOS AArch64, Zig 0.17.1, pinned Release stock)

- Synthetic ordinary records and overlapping two-owner/borrow records,
  27 per-prefix interruptions with exact expected successful
  allocation-prefix counts. Real malloc NULL on first allocation:
  0 alloc/free/final. Real NULL on second while owner+borrow live:
  1 successful alloc/free/final, 0 live afterward. Invalid record
  refused before allocation or fault arming. Total actual synthetic
  46 allocated = freed = finalized, no live/traced objects.
- Genuine analyzed minimal source and independently renamed source
  (type/field/local identity), each with both stock heap policies,
  four positive process runs: **208** stock/managed/independent
  checks in total. Each has stock 52 alloc/free and 208/208 source
  requested/deleted bytes; managed 53 alloc/free/finalizations
  including explicit fresh invocation, one actual NULL, stock-side
  caught error, zero live. Total managed 212 successful allocations
  and frees/finalizations. No stock heap mutation by managed callback.
- Seven compile-valid source refusals (extra field, print, late
  alias, guard/panic, user finalizer, wrong argument, older scoped
  fixture) and one compile failure, with zero managed callbacks or
  allocations. These are trusted fixture-specific gates, not a
  language-wide security boundary.
- Old standalone RC ownership proof still gives 109/109 successful
  alloc/free/finalizations. Existing compile-only proof still gives
  two accepted snapshots and seven semantic refusals/one compile
  failure with no execution. All 25 bridge/verifier unit tests passed
  (21 scalar, 4 managed). Default test build with no ZGC option
  passed, and old 22 runner cases, signed/FP Context checks passed
  against the updated adapter. Normal runner dynamic dependencies
  remain LLVM + frontend (no fault library or managed rail).

## Reproduce

```sh
# Use the previously built exact pinned upstream static Release adapter.
cmake --build "$FRONTEND_BUILD_DIR" --target zdaslang_frontend --parallel 1
zig build test-zgc-executor managed-executor-probe test-zgc-managed test \
  -j1 -Dzgc-managed-probe=true -Doptimize=fast \
  -Dllvm-config="$LLVM_CONFIG" -Dfrontend-library-dir="$FRONTEND_LIBRARY_DIR"
PYTHONDONTWRITEBYTECODE=1 python3 scripts/managed_execution_probe.py \
  zig-out/bin/zdaslang-managed-executor-probe "$PINNED_ROOT" \
  fixtures/managed_source_minimal.das
```

Only the dedicated probe links the test failure interposer; the
installed executable locates the companion dylib using its loader
relative path. No new upstream build or installation is required.
No benchmark, AOT claim, full GC integration, arbitrary source,
multi-context/thread, cyclic/traced, aggregate/string, language-wide
unwind or portability claim.
