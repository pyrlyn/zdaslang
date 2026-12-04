#!/usr/bin/env python3
"""Real stock Context signed V6 runner checks, independent modular oracle."""
from pathlib import Path
import subprocess
import sys
from runner_probe import SUMMARY

NAMES = ("signed_add", "signed_affine", "signed_lt", "signed_le", "signed_gt", "signed_ge", "signed_eq", "signed_ne")
INPUTS = [(2147483647, -1), (-2147483648, 1), (-1, 2147483647)]


def wrap(v):
    return ((v + (1 << 31)) & 0xffffffff) - (1 << 31)


def expected(a, b):
    yes = wrap(a + b * 3)
    no = wrap((a - b) * 5)
    return [wrap(a + b), wrap((a + b) * -3 - b)] + [
        yes if test else no for test in (a < b, a <= b, wrap(a + 1) > b, a >= b, a == b, a != b)]


def main():
    if len(sys.argv) != 4:
        sys.exit("usage: signed_context_probe.py <runner> <pinned root> <signed fixture>")
    binary, root, fixture = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    for provider in ("llvm", "zjit"):
        p = subprocess.run([binary, "run", f"--jit={provider}", f"--das-root={root}", "--mode=strict",
                            *[f"--export={name}" for name in NAMES], fixture],
                           check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        lines = p.stdout.splitlines()
        marker = "SIGNED_TIER|" + "true|" * 8 + "false"
        if [l for l in lines if l.startswith("SIGNED_TIER|")] != [marker] * 3:
            raise RuntimeError(f"missing stock signed native/interpreter markers: {p.stdout}")
        results = [[int(v, 0) for v in l.split("|")[1:]] for l in lines if l.startswith("SIGNED_VALUE|")]
        if results != [[a, b, *expected(a, b)] for a, b in INPUTS]:
            raise RuntimeError(f"signed context mismatch: {p.stdout}")
        summaries = [SUMMARY.fullmatch(l) for l in lines if l.startswith("ZDAS_RUN|")]
        if len(summaries) != 1 or not summaries[0] or summaries[0][1] != provider:
            raise RuntimeError("missing signed runner accounting")
        if tuple(int(v) for v in summaries[0].groups()[1:]) != (0, 8, 8, 0, 8, 8, 8, 24, 1):
            raise RuntimeError(f"wrong signed Context lifetime/call accounting: {p.stdout}")
        print(f"{provider}: actual signed Context 8 installed/restored, 24 native calls, 24 independent results PASS")


if __name__ == "__main__":
    main()
