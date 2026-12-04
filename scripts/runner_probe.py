#!/usr/bin/env python3
"""Trusted mixed exported-source runner functional tests (no timing claim)."""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

SUMMARY = re.compile(r"^ZDAS_RUN\|(llvm|zjit)\|status=(\d+)\|requested=(\d+)\|eligible=(\d+)\|fallback=(\d+)\|builds=(\d+)\|installed=(\d+)\|restored=(\d+)\|native_calls=(\d+)\|main_completed=(\d+)$")
NATIVE = ("sum_pair", "choose_pair", "roll_loop")
FALLBACK = ("xor_pair", "offset_loop")


def expected_values():
    acc = 7
    for i in range(4):
        acc = ((acc + i) * 3 + 1) & 0xffffffff
    return [7 + 3, (7 - 3) * 5, acc, 7 ^ 3, 7 + sum(range(1, 4))]


def run(binary, root, fixture, provider, names, mode, expected, marker=None, diagnostic=None):
    command = [binary, "run", f"--jit={provider}", f"--mode={mode}", f"--das-root={root}"]
    command += [f"--export={name}" for name in names]
    command += [fixture]
    result = subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
    output = result.stdout
    rows = [SUMMARY.fullmatch(line) for line in output.splitlines() if line.startswith("ZDAS_RUN|")]
    if len(rows) != 1 or rows[0] is None or rows[0][1] != provider:
        raise RuntimeError(f"missing/wrong run summary: {output}")
    got = tuple(int(x) for x in rows[0].groups()[1:])
    if got != expected or (result.returncode == 0) != (expected[0] == 0):
        raise RuntimeError(f"bad accounting: {got} vs {expected}; {output}")
    if diagnostic and diagnostic not in output:
        raise RuntimeError(f"missing diagnostic: {output}")
    if marker:
        if [line for line in output.splitlines() if line.startswith("RUN_TIER|")] != [marker]:
            raise RuntimeError(f"wrong actual tiers: {output}")
        values = [line for line in output.splitlines() if line.startswith("RUN_VALUE|")]
        if len(values) != 1 or [int(x, 0) for x in values[0].split("|")[1:]] != expected_values():
            raise RuntimeError(f"wrong/duplicate actual source output: {output}")
    elif "RUN_TIER|" in output or "RUN_VALUE|" in output:
        raise RuntimeError(f"main ran on refusal: {output}")
    if "must not run during export preflight" in output:
        raise RuntimeError(f"effectful refused function executed: {output}")
    print(f"{provider} {mode} {','.join(names)}: status={got[0]} installs/restores={got[5]}/{got[6]} calls={got[7]} PASS")
    return output


def main():
    if len(sys.argv) != 4:
        sys.exit("usage: runner_probe.py <zdaslang> <pinned root> <runner_mixed.das>")
    binary, root, fixture = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    native_marker = "RUN_TIER|true|true|true|false|false|false"
    pure_stock_marker = "RUN_TIER|false|false|false|false|false|false"
    with tempfile.TemporaryDirectory(prefix="zdas-runner-") as tmp:
        panic = Path(tmp) / "panic.das"
        invalid = Path(tmp) / "invalid.das"
        multi = Path(tmp) / "multi.das"
        source = fixture.read_text()
        panic.write_text(source.replace("exercise(7u,3u,4)", 'exercise(7u,3u,4)\n    panic("intentional runner source panic")'))
        invalid.write_text(source.replace("return a + b", 'return "not a uint"', 1))
        multi.write_text(source.replace("options gen2", "options gen2\noptions multiple_contexts = true", 1))
        for p in ("llvm", "zjit"):
            # status, requested, eligible, fallback, builds, installs, restores, calls, main
            run(binary, root, fixture, p, NATIVE, "strict", (0, 3, 3, 0, 3, 3, 3, 3, 1), native_marker)
            text = run(binary, root, fixture, p, NATIVE + FALLBACK, "hybrid", (0, 5, 3, 2, 3, 3, 3, 3, 1), native_marker)
            for name in FALLBACK:
                if f"ZDAS_RUN_EXPORT|{name}|interpreter|" not in text:
                    raise RuntimeError("hidden fallback")
            run(binary, root, fixture, p, FALLBACK, "hybrid", (0, 2, 0, 2, 0, 0, 0, 0, 1), pure_stock_marker)
            for name in FALLBACK:
                run(binary, root, fixture, p, (NATIVE[0], name), "strict", (3, 2, 1, 0, 0, 0, 0, 0, 0), diagnostic=f"export {name} at ")
            for name in ("effect_pair", "absent", "main"):
                run(binary, root, fixture, p, (NATIVE[0], name), "hybrid", (3, 2, 1, 0, 0, 0, 0, 0, 0), diagnostic=f"export {name} at ")
            run(binary, root, invalid, p, NATIVE, "strict", (2, 3, 0, 0, 0, 0, 0, 0, 0), diagnostic="source ")
            run(binary, root, multi, p, NATIVE, "strict", (3, 3, 0, 0, 0, 0, 0, 0, 0), diagnostic="one synchronous patchable Context")
            run(binary, root, panic, p, NATIVE, "strict", (4, 3, 3, 0, 3, 3, 3, 3, 0), native_marker, "intentional runner source panic")
    duplicate = subprocess.run([binary, "run", "--jit=llvm", f"--das-root={root}", "--export=sum_pair", "--export=sum_pair", fixture],
                               text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
    if duplicate.returncode == 0 or "DuplicateExport" not in duplicate.stdout or "RUN_VALUE|" in duplicate.stdout:
        raise RuntimeError("duplicate CLI export accepted")
    print("PASS: 22 stock-source runs, duplicate CLI selection rejected; no automatic fallback or replay")


if __name__ == "__main__":
    main()
