#!/usr/bin/env python3
"""Real stock Context V9 and V10 runner checks: results and raised errors against an independent oracle."""
from pathlib import Path
import subprocess
import sys
import tempfile
from runner_probe import SUMMARY

INPUTS = [(-7, 2), (7, 0), (-2147483648, -1), (0, 5)]
DIVISION = ("int_div", "int_mod", "int_order", "int_lazy", "int_arms", "uint_div", "uint_mod", "int_shr")
NESTED = ("nest_arm", "nest_operand", "nest_condition", "nest_early", "nest_chain", "nest_uint", "nest_deep",
          "nest_guard")
REFUSED = ("int_and", "int_rotate", "int_narrow", "int_wide", "int_float", "int_effect", "int_call",
           "int_and_then", "int_local", "int_loop", "int_after")
RAISES = (("int_div", "7,0", "division by zero"), ("int_div", "-2147483647-1,-1", "division overflow"),
          ("int_mod", "7,0", "division by zero in modulo"), ("uint_div", "7,0", "division by zero"))


class Raised(Exception):
    pass


def wrap(v):
    return ((v + (1 << 31)) & 0xffffffff) - (1 << 31)


def div(a, b):
    if b == 0 or (a == -(1 << 31) and b == -1):
        raise Raised
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


def mod(a, b):
    if b == 0:
        raise Raised
    return abs(a) % abs(b) * (-1 if a < 0 else 1)


def unsigned(op, a, b):
    if b == 0:
        raise Raised
    return wrap(op(a & 0xffffffff, b & 0xffffffff))


def nest_chain(a, b):
    if a < 0:
        return div(a, b) if b < 0 else mod(a, b)
    return div(b, a) if a == 0 else wrap(a << (b & 31))


def nest_deep(a, b):
    if a < -30:
        return 1
    if a < -5:
        return div(b, a + 7)
    if a < 0:
        return 3 if b >= 0 else div(b, a) if a == -1 else 2
    if a < 5:
        return 4 if b < a else mod(b, a)
    if a <= 30:
        return 6
    return div(a, b) if b > 0 else 5


ORACLE = {
    "int_div": div,
    "int_mod": mod,
    "int_order": lambda a, b: wrap(div(a, b) + mod(b, a)),
    "int_lazy": lambda a, b: div(a, b) if b != 0 else a,
    "int_arms": lambda a, b: mod(a, wrap(b + 1)) if div(a, 3) > mod(b, 7) else div(b, wrap(a - 5)),
    "uint_div": lambda a, b: unsigned(lambda x, y: x // y, a, b),
    "uint_mod": lambda a, b: unsigned(lambda x, y: x % y, a, b),
    "int_shr": lambda a, b: a >> (b & 31),
    "nest_arm": lambda a, b: div(a, b) if a < b and a < 0 else b,
    "nest_operand": lambda a, b: wrap(min(a, b) * 3 + (mod(a, b) if b != 0 else 7)),
    "nest_condition": lambda a, b: div(a, wrap(b - 5)) if wrap(abs(a)) > (div(100, b) if b < 0 else b) else b,
    "nest_early": lambda a, b: a if b == 0 else 1 if a == b else wrap(div(a, b) + mod(b, a)),
    "nest_chain": nest_chain,
    "nest_uint": lambda a, b: unsigned(lambda x, y: x // y, min(a & 0xffffffff, b & 0xffffffff), 3 if a != 0 else b),
    "nest_deep": nest_deep,
    "nest_guard": lambda a, b: a >> 1 if b == 0 else wrap(-b) if a == 0 else wrap(div(b, a) + div(a, b)),
}


def expected_lines(names):
    lines = []
    for a, b in INPUTS:
        lines.append("INTEGER_TIER|" + "true|" * len(names) + "false")
        for name in names:
            try:
                lines.append(f"INTEGER_VALUE|{name}|{a}|{b}|{ORACLE[name](a, b)}")
            except Raised:
                lines.append(f"INTEGER_RAISED|{name}|{a}|{b}")
    return lines


def main():
    if len(sys.argv) != 6:
        sys.exit("usage: integer_context_probe.py <runner> <pinned root> <integer fixture> <nested fixture> <refused fixture>")
    binary, root, fixture, nested, refused = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    source = fixture.read_text()
    prefix, separator, _ = source.partition("[export]\ndef main()")
    if not separator:
        raise RuntimeError("integer fixture has no main")

    def run(provider, mode, names, script, accounting):
        p = subprocess.run([binary, "run", f"--jit={provider}", f"--mode={mode}", f"--das-root={root}",
                            *[f"--export={name}" for name in names], script],
                           text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        lines = p.stdout.splitlines()
        rows = [SUMMARY.fullmatch(l) for l in lines if l.startswith("ZDAS_RUN|")]
        if len(rows) != 1 or not rows[0] or rows[0][1] != provider:
            raise RuntimeError(f"missing integer runner accounting: {p.stdout}")
        got = tuple(int(v) for v in rows[0].groups()[1:])
        if not accounting(got) or (p.returncode == 0) != (got[0] == 0):
            raise RuntimeError(f"wrong integer Context lifetime/call accounting {got}: {p.stdout}")
        return lines

    for provider in ("llvm", "zjit"):
        calls = 0
        for names, script in ((DIVISION, fixture), (NESTED, nested)):
            count = len(names)
            expected = (0, count, count, 0, count, count, count, count * len(INPUTS), 1)
            lines = run(provider, "strict", names, script, lambda got: got == expected)
            if [l for l in lines if l.startswith("INTEGER_")] != expected_lines(names):
                raise RuntimeError(f"integer context mismatch: {lines}")
            calls += expected[7]
        with tempfile.TemporaryDirectory(prefix="zdas-integer-") as tmp:
            for name, values, message in RAISES:
                script = Path(tmp) / "raise.das"
                script.write_text(f'{prefix}{separator} {{\n    print("INTEGER_BEFORE\\n")\n'
                                  f'    print("INTEGER_AFTER|{{{name}({values})}}\\n")\n}}\n')
                lines = run(provider, "strict", (name,), script, lambda got: got == (4, 1, 1, 0, 1, 1, 1, 1, 0))
                if "INTEGER_BEFORE" not in lines or any(l.startswith("INTEGER_AFTER") for l in lines):
                    raise RuntimeError(f"wrong output around a raise: {lines}")
                if f"ZDAS_RUN_DIAGNOSTIC|{message}" not in lines:
                    raise RuntimeError(f"missing stock error text {message!r}: {lines}")
        for mode in ("strict", "hybrid"):
            for name in REFUSED:
                lines = run(provider, mode, ("int_ok", name), refused,
                            lambda got: got[0] != 0 and got[4:] == (0, 0, 0, 0, 0))
                if "must not execute" in lines:
                    raise RuntimeError(f"refused function executed: {lines}")
        print(f"{provider}: actual integer Context {len(DIVISION) + len(NESTED)} installed/restored, {calls} native calls, "
              f"{len(RAISES)} unhandled raises, {2 * len(REFUSED)} refusals PASS")


if __name__ == "__main__":
    main()
