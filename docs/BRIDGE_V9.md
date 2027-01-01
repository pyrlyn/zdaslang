---
title: "V9 integer division, modulo, shifts and I32/U32 casts"
tags:
  - zdaslang
  - spec
---

# V9 integer division, modulo, shifts and I32/U32 casts

V9 covers one more function shape: `I32(I32,I32)` bodies built from `+ - * / % << >>`, `int` and
`uint` constants, the casts `int(uint)` and `uint(int)`, and one lazy tail conditional. The result
and every raised error match the stock interpreter of the pinned upstream
`354993026c249ba1c13dd4393b54e34681777951`. [[BRIDGE_V6|V6]] keeps its shape and its refusals;
the exporter tries V6 first and V9 for what V6 does not take.

## Stock rules

The rules come from
[`SimPolicy_Bin` and `SimPolicy_IntBin`](https://github.com/GaijinEntertainment/daScript/blob/354993026c249ba1c13dd4393b54e34681777951/include/daScript/simulate/sim_policy.h#L58-L131)
and are checked against the running interpreter, not assumed.

| Operation | `int` | `uint` |
| --- | --- | --- |
| `a / b`, `b == 0` | raises `division by zero` | raises `division by zero` |
| `INT_MIN / -1` | raises `division overflow` | no special case |
| `a % b`, `b == 0` | raises `division by zero in modulo` | raises `division by zero in modulo` |
| `INT_MIN % -1` | `0` | no special case |
| `a << b`, `a >> b` | count masked with 31, `>>` arithmetic | count masked with 31, `>>` logical |
| cast | same 32 bits | same 32 bits |

Division rounds toward zero, and the remainder has the sign of the dividend. The left operand is
evaluated first, so `(a/b)+(b%a)` with `a == b == 0` reports the division. An operation in the
conditional arm that is not taken does not run and cannot raise.

## Record

[bridge_v9.h](../src/bridge_v9.h) keeps the physical layout of V1 with version 9. Nodes are `I32` or
`U32` inside the body; the parameters and the result are `I32`. `ZDAS_OP_DIV`, `MOD`, `SHL` and `SHR`
follow the type of their node. `ZDAS_OP_CAST` has one operand of the other type. The nodes are in
stock evaluation order, which makes the first raising node the one the interpreter reports.
[bridge_integer.zig](../src/bridge_integer.zig) validates the record and copies it: exact types per
operand, no reference across the two conditional arms, no non-canonical immediate, a terminal root.
The older decoders refuse version 9, and this one refuses all others.

## Raising from native code

Native code has no Daslang unwind information, so it never throws. The entry is
`uint64_t(int64_t,int64_t)`:

- success: the high 32 bits are 0 and the low 32 bits are the result;
- raise: the high 32 bits are `node << 2 | kind` and the low 32 bits are 0.

The C++ thunk checks that the node exists and can raise that kind, and then calls the stock
`Context::throw_error_at` with the stock text and the source position of that node. This happens
after the native frame has returned, so `try`/`recover` in the script and an unhandled error behave
as in the interpreter. A status that names an impossible node or kind is reported as a broken native
entry, not as a script error.

- **LLVM** tests the divisor (and `INT_MIN / -1`) in its own blocks before `sdiv`, `udiv`, `srem` or
  `urem`, because LLVM calls those cases undefined. `INT_MIN % -1` divides by 1 instead. Shift counts
  are masked before the shift.
- **ZJIT** computes on canonical 64-bit registers: `I32` sign-extended, `U32` zero-extended. The
  64-bit division is exact for both types, and a quotient of 2^31 is the overflow case.

## Refused

Each refusal happens before any provider is called, with this reason:

| Source | Reason |
| --- | --- |
| `a&b`, <code>a&#124;b</code>, `a^b`, `a<<<b`, `a>>>b` | `integer operator is not one of + - * / % << >>` |
| casts through `int8`, `int64`, `float` and every other call | `call is not a cast between int and uint` |
| a conditional inside an operand or an arm | not by V9; the exporter writes a [[BRIDGE_V10\|V10]] record |
| effects such as `print`, or a `uint` signature | `unsupported integer signature/effects` |

In hybrid mode `zdaslang run` can leave a function interpreted only when it has no effects and
cannot raise. A refused function that may raise stops the run, as before.

## Checks

`fixtures/integer_semantics.das` has 16 functions. Each runs in the stock interpreter on the 10×10
grid of `INT_MIN`, `INT_MIN+1`, -32, -7, -1, 0, 1, 5, 33 and `INT_MAX`. An independent Zig oracle,
LLVM ORC and ZJIT must give the same 1,600 outcomes: the value, or the error kind and its line and
column. 72 of them raise. `fixtures/integer_refused.das` holds the refused shapes.
`scripts/integer_context_probe.py` runs the same source through `zdaslang run` with both providers:
8 installed functions and 32 native calls of V9 and as many of V10, recovered errors, 4 unhandled
errors with their stock text, and 22 refusals.

```sh
zig build integer-probe runner -Dzjit-provider=true -Dcontext-dispatch=true \
  -Dllvm-config="$LLVM_CONFIG" -Dfrontend-library-dir="$FRONTEND_LIBRARY_DIR"
for mode in division bits; do
  zig-out/bin/zdaslang-integer-probe "$mode" "$PINNED_ROOT" fixtures/integer_semantics.das
done
PYTHONDONTWRITEBYTECODE=1 python3 scripts/integer_context_probe.py zig-out/bin/zdaslang \
  "$PINNED_ROOT" fixtures/integer_semantics.das fixtures/integer_nested.das fixtures/integer_refused.das
```

These checks ran on Linux x86-64 with a Debug adapter, Zig 0.17.1 and LLVM 22.1.8, with the probes
built in debug and fast mode. The Release gate in [[CI]] runs them on arm64 macOS. There is no
performance claim.
