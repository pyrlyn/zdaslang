#!/usr/bin/env python3
"""Stock JIT starts with the default DLL cache: cold, warm, edit and revert, plus self-tests.

Uses the same stock Release build and the same refusals as stock_tiers.py. The cache is
relative to the working directory, so every sequence runs in a new directory of its own and
never sees or changes another cache. A cache hit or miss is proven from the DLL files in that
directory, not assumed from the order of the runs. No installs, no fetch, no deletion.
"""
import argparse
import functools
import json
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys

import large_workload
import stock_tiers
from stock_tiers import HERE, PIN, Recorder, checked_cli, child_environment, digest

JIT_TIER, INTERPRETER_TIER = "ZDAS_TIER|true|true", "ZDAS_TIER|false|false"
# The step, whether the source is the edited one, and what the DLL cache must do.
SEQUENCE = (("cold", False, "miss"), ("warm", False, "hit"), ("edit", True, "miss"),
            ("edit-warm", True, "hit"), ("revert", False, "hit"))
CACHE_POLICIES = {"dll": ["-no-module-cache"], "dll-ast": []}
SELF_TESTS = ("tests/language", "tests/jit_tests")
LOG_LINE = re.compile(r"LLVM JIT: DLL cache (hit|miss, codegen for) (\S+)\.dll")
OBJECT_CACHE = re.compile(r"LLVM JIT: obj cache - (\d+)/(\d+) partitions cached")
ANSI = re.compile(r"\x1b\[[0-9;]*m")
COUNTS = re.compile(r"(\d+) tests, (\d+) passed, (\d+) failed, (\d+) errors, (\d+) skipped")
FAILED_TEST = re.compile(r"--- FAIL '([^']+)'")


@functools.lru_cache(maxsize=None)
def kernel_checksums(edit):
    return {(kind, r): stock_tiers.oracle(kind, r, stock_tiers.SEED + edit) for kind, r in stock_tiers.EXPECTED}


class KernelWorkload:
    """The two scalar kernels of stock_tiers.py; the edit changes the seed in `main`."""
    name = "kernels"
    seed_text = f"run_benchmark({stock_tiers.SEED}u"

    def write(self, directory, edit):
        text = (HERE / "scalar_branch.das").read_text()
        if text.count(self.seed_text) != 1:
            raise ValueError("benchmark source no longer holds the seed to edit")
        path = directory / "scalar_branch.das"
        path.write_text(text.replace(self.seed_text, f"run_benchmark({stock_tiers.SEED + 1}u") if edit else text)
        return path

    def check(self, text, required_tier, edit):
        return stock_tiers.validate(text, required_tier, kernel_checksums(edit))


class LargeWorkload:
    """The generated multi-module program; the edit changes one constant in one module."""
    name = "large"

    def write(self, directory, edit):
        return large_workload.write(directory, edit)

    def check(self, text, required_tier, edit):
        return large_workload.validate(text, required_tier, edit)


WORKLOADS = (KernelWorkload(), LargeWorkload())


def dll_files(directory):
    """Every cached DLL below `directory`; upstream uses the .dll suffix on all systems."""
    return {str(p.relative_to(directory)): (digest(p), p.stat().st_mtime_ns)
            for p in sorted((directory / ".cache/daslang").rglob("*.dll"))}


def cache_event(before, after):
    """("hit", None) when no DLL was written, ("miss", path) when exactly one new one was."""
    if before and before == after:
        return "hit", None
    changed = [path for path in after if before.get(path) != after[path]]
    if len(changed) == 1 and changed[0] not in before and all(path in after for path in before):
        return "miss", changed[0]
    raise ValueError(f"cannot tell hit from miss: before {sorted(before)}, after {sorted(after)}")


def logged_event(text):
    """What the JIT itself logged at the info level, for the untimed proof sequence."""
    events = LOG_LINE.findall(text)
    if len(events) != 1:
        raise ValueError(f"expected one DLL cache line in the JIT log, got {events}")
    event, path = events[0]
    return event.partition(",")[0], Path(path).name


def object_cache(text):
    """Partitions linked from the per-module object cache after a DLL miss; None when not logged."""
    match = OBJECT_CACHE.search(text)
    return {"cached": int(match[1]), "partitions": int(match[2])} if match else None


def jit_command(cli, upstream, policy, source, *switches):
    return [cli, "-dasroot", upstream, *CACHE_POLICIES[policy], "-jit", *switches, source, "--", "--jit-opt-level=3"]


def run_sequence(recorder, label, workload, command_for, logged=False):
    """Run SEQUENCE in a new directory and refuse any step whose cache event is not proven."""
    directory = recorder.out / label
    directory.mkdir()
    written = {}
    for step, edit, event in SEQUENCE:
        source = workload.write(directory, edit)
        before = dll_files(directory)
        row = recorder.run(f"{label}-{step}", command_for(source), cwd=directory,
                           check=functools.partial(workload.check, required_tier=JIT_TIER, edit=edit),
                           extra_env={"DAS_LOG_LEVEL": "info"} if logged else None)
        seen, path = cache_event(before, dll_files(directory))
        row["cache"] = {"event": seen, "written": path}
        recorder.save()
        if seen != event:
            raise RuntimeError(f"{label}-{step}: expected a DLL cache {event}, got a {seen}")
        if path:
            written[edit] = path
        if logged:
            text = (recorder.out / f"{label}-{step}.log").read_text()
            row["cache"]["objects"] = object_cache(text)
            recorder.save()
            kind, name = logged_event(text)
            if (kind, name) != (event, Path(written[edit]).stem):
                raise RuntimeError(f"{label}-{step}: the JIT logged a {kind} of {name}, files show a {event} of {written[edit]}")


def self_test_result(text, row):
    """Outcome of one upstream suite; a failure is a result to report, not an error here."""
    plain = ANSI.sub("", text)
    counts = COUNTS.findall(plain)
    names = ("total", "passed", "failed", "errors", "skipped")
    return {"exit": row["exit"], "timeout": row["timeout"],
            "counts": dict(zip(names, map(int, counts[-1]))) if counts else None,
            "failed_tests": sorted(set(FAILED_TEST.findall(plain))),
            "tail": plain.splitlines()[-12:]}


def run_self_tests(recorder, cli, upstream, paths, timeout):
    """Upstream's own tests as correctness probes, interpreted and through the JIT."""
    results = recorder.report["self_tests"] = []
    for path in paths:
        if not (upstream / path).exists():
            raise ValueError(f"no such upstream test path: {path}")
        for tier, switches in (("interp", []), ("jit", ["-jit"])):
            label = f"self-test-{path.replace('/', '-')}-{tier}"
            directory = recorder.out / label
            directory.mkdir()
            row = recorder.run(label, [cli, "-dasroot", upstream, *switches, upstream / "dastest/dastest.das",
                                       "--", "--timeout", timeout, "--test", upstream / path],
                               timeout=timeout + 60, cwd=directory, allow_failure=True)
            results.append({"path": path, "tier": tier,
                            **self_test_result((recorder.out / f"{label}.log").read_text(), row)})
            recorder.save()


def machine():
    """What the results have to be read with; the load shows whether the machine was quiet."""
    if platform.system() == "Darwin":
        cpu = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    else:
        cpu = next((line.partition(":")[2].strip() for line in Path("/proc/cpuinfo").read_text().splitlines()
                    if line.startswith("model name")), platform.machine())
    return {"cpu": cpu, "arch": platform.machine(), "logical_cpus": os.cpu_count(), "load_average": os.getloadavg()}


def summarize(runs):
    """Median and range per lane over the timed rounds, whose labels start with the round."""
    groups = {}
    for row in runs:
        prefix, _, lane = row["label"].partition("-")
        if prefix.isdigit():
            groups.setdefault(lane, []).append(row)
    return {lane: {"n": len(rows),
                   "wall_median_ns": statistics.median(row["wall_ns"] for row in rows),
                   "wall_min_ns": min(row["wall_ns"] for row in rows),
                   "wall_max_ns": max(row["wall_ns"] for row in rows)} for lane, rows in groups.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--trials", type=int, default=3)
    parser.add_argument("--llvm-runtime-dir", type=Path, help="Installed LLVM dependency directory for child processes only")
    parser.add_argument("--self-test", action="append", metavar="PATH",
                        help=f"upstream test path, repeatable (default: {', '.join(SELF_TESTS)})")
    parser.add_argument("--no-self-tests", action="store_true")
    parser.add_argument("--self-test-timeout", type=int, default=3600, help="seconds for each suite and tier")
    args = parser.parse_args()
    if not 1 <= args.trials <= 10:
        parser.error("trials 1..10")
    upstream, build, out = (p.resolve() for p in (args.upstream, args.build, args.out))
    cli = checked_cli(upstream, build)
    out.mkdir(parents=False, exist_ok=False)
    env = child_environment(args.llvm_runtime_dir)
    report = {"pin": PIN, "platform": platform.platform(), "python": sys.version, "machine_before": machine(),
              "cache_policies": CACHE_POLICIES, "sequence": SEQUENCE,
              "cli_sha256": digest(cli), "cmake_cache_sha256": digest(build / "CMakeCache.txt"), "runs": []}
    recorder = Recorder(out, env, report)
    # Untimed: the JIT's own log has to name the same event and DLL as the files do.
    for workload in WORKLOADS:
        run_sequence(recorder, f"proof-{workload.name}", workload,
                     functools.partial(jit_command, cli, upstream, "dll"), logged=True)
    lanes = [(workload, policy) for workload in WORKLOADS for policy in CACHE_POLICIES]
    for r in range(args.trials):
        # Rotate the order so that no lane always runs on the warmest machine.
        k = r % len(lanes)
        for workload, policy in lanes[k:] + lanes[:k]:
            run_sequence(recorder, f"{r}-{workload.name}-{policy}", workload,
                         functools.partial(jit_command, cli, upstream, policy))
        for workload in WORKLOADS:
            directory = out / f"{r}-{workload.name}-uncached"
            directory.mkdir()
            source = workload.write(directory, False)
            for lane, tier, command in (
                    ("jit-memory", JIT_TIER, jit_command(cli, upstream, "dll", source, "-jit-no-cache")),
                    ("interp", INTERPRETER_TIER, [cli, "-dasroot", upstream, "-no-module-cache", source])):
                recorder.run(f"{r}-{workload.name}-{lane}", command, cwd=directory,
                             check=functools.partial(workload.check, required_tier=tier, edit=False))
    report["summary"] = summarize(report["runs"])
    report["machine_after"] = machine()
    recorder.save()
    if not args.no_self_tests:
        run_self_tests(recorder, cli, upstream, args.self_test or SELF_TESTS, args.self_test_timeout)
    report["complete"] = True
    recorder.save()
    for result in report.get("self_tests", []):
        print(json.dumps({key: result[key] for key in ("path", "tier", "exit", "timeout", "counts", "failed_tests")}))
    print(out / "report.json")


if __name__ == "__main__":
    main()
