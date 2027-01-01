---
title: "V10 nested conditionals and early returns"
tags:
  - zdaslang
  - spec
---

# V10 nested conditionals and early returns

V10 takes the same functions as [[BRIDGE_V9|V9]], `I32(I32,I32)` with `+ - * / % << >>`, constants and
I32/U32 casts, and lets a conditional stand wherever a value may stand. V9 has one conditional at the
end of the body. The exporter tries V6, then V9, then V10, so older records do not change.

## Accepted shapes

- `c ? x : y` in an arm, in an operand, in a cast and in the operands of a comparison, with `int` or
  `uint` arms;
- `if` / `elif` / `else` whose branches end in a `return`, at any depth;
- `if (c) { return x; }` followed by more statements, that is, a chain of early returns;
- `-x`, recorded as `0 - x`. Upstream also turns a written `0-x` into it.

A condition is one comparison, as in V9. Every path must end in a `return`, and the expression and
statement depth is at most 128.

## Record

[bridge_v10.h](../src/bridge_v10.h) keeps the physical layout of V1 with version 10. `ZDAS_OP_IF_I32`
and `ZDAS_OP_IF_U32` are values: comparison, true value, false value. An early return becomes a
conditional whose false value is the rest of the body, so the record needs no jumps. There are no new
operations.

The record is one expression tree in canonical postorder. Each node is used exactly once, the last
operand of a node is the node before it, and each earlier operand ends where the next one starts.
[bridge_integer.zig](../src/bridge_integer.zig) checks that order in one pass and refuses shared,
unused, reordered and mistyped nodes. The regions of a conditional follow from the order, so an arm
can never read a value of the other arm. Postorder is also the stock evaluation order, which keeps the
first raising node the one the interpreter reports. The V9 decoder rules stay as they are for version 9.

The native entry, the packed raise status and the error path are those of V9.

- **LLVM** gives each arm its own block and joins them in a phi.
- **ZJIT** passes the value of each arm to the join block as its parameter.

## Refused

Each refusal happens before any provider is called:

| Source | Reason |
| --- | --- |
| `&&`, <code>&#124;&#124;</code>, `!` or a `bool` value as condition | `unsupported integer predicate` or `unrecognized resolved integer comparison` |
| local variables, loops and other statements | `integer statement is not a return or a conditional` |
| a branch that falls through to the code after its `if` | `integer control flow path without a return` |
| a call to another function | `call is not a cast between int and uint` |

Direct calls need a record that holds more than one function and an error position inside the callee.
They are the next step of stage P4 in [T01](../plan/T01/task.md).

## Checks

`fixtures/integer_nested.das` has 8 functions, which run on the 10×10 grid of [[BRIDGE_V9#Checks|V9]] in
the stock interpreter, an independent Zig oracle, LLVM ORC and ZJIT: 800 outcomes, compared by value or
by error kind, line and column. `scripts/integer_context_probe.py` installs the same functions in a
stock `Context` with both providers. `fixtures/integer_refused.das` holds the refused shapes.

```sh
zig-out/bin/zdaslang-integer-probe nested "$PINNED_ROOT" fixtures/integer_nested.das
```

These checks ran on Linux x86-64 with a Debug adapter. The Release gate in [[CI]] runs them on arm64
macOS. There is no performance claim.
