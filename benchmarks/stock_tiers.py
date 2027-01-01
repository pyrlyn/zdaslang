#!/usr/bin/env python3
"""Reproducible local stock-tier benchmark. No installs, no fetch, no deletion.

Build the separately pinned stock Release tool first. This driver retains all
logs/artifacts and refuses checksum mismatches or interpreter fallback in JIT.
"""
import argparse
import functools
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import statistics
import shutil
import signal
import subprocess
import sys
import time

PIN = "354993026c249ba1c13dd4393b54e34681777951"
HERE = Path(__file__).resolve().parent
SEED, ROUNDS, BATCHES = 123456789, 100000, 8
MASK = (1 << 32) - 1
PATTERN = re.compile(r"^ZDAS_BENCH\|(scalar|branch)\|(\d+)\|(\d+)\|(0x[0-9a-fA-F]+|\d+)$")


def oracle(kind, r, seed=SEED):
    acc = seed + r
    for i in range(ROUNDS):
        if kind == "scalar" or acc < (1 << 31):
            acc = ((acc + i) * 1664525 + 1013904223) & MASK
        else:
            acc = ((acc - i) * 22695477 + 1) & MASK
    return acc


EXPECTED = {(kind, r): oracle(kind, r) for kind in ("scalar", "branch") for r in range(BATCHES)}


def validate(text, required_tier=None, expected=None):
    expected = EXPECTED if expected is None else expected
    samples = {}
    markers = []
    for line in text.splitlines():
        if line.startswith("ZDAS_TIER|"):
            markers.append(line)
        if not line.startswith("ZDAS_BENCH|"):
            continue
        match = PATTERN.fullmatch(line)
        if not match:
            raise ValueError(f"malformed benchmark sample: {line}")
        kind, r, elapsed, checksum = match.groups()
        key = kind, int(r)
        if key in samples or key not in expected or int(checksum, 0) != expected[key]:
            raise ValueError(f"invalid/duplicate checksum: {line}; expected {expected.get(key)}")
        samples[key] = int(elapsed)
    if set(samples) != set(expected):
        raise ValueError(f"missing benchmark cases: {set(expected) - set(samples)}")
    if required_tier is not None and markers != [required_tier]:
        raise ValueError(f"tier dispatch not demonstrated: {markers}, expected {required_tier}")
    return {kind: {"first_ns": samples[kind, 0],
                   "warm_ns": [samples[kind, r] for r in range(1, BATCHES)],
                   "warm_median_ns": statistics.median(samples[kind, r] for r in range(1, BATCHES))}
            for kind in ("scalar", "branch")}


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def checked_cli(upstream, build):
    """Path of the stock CLI, after refusing any other revision or build configuration."""
    if platform.system() not in ("Darwin", "Linux"):
        raise ValueError("stock harness currently targets macOS/Linux")
    if subprocess.check_output(["git", "-C", upstream, "rev-parse", "HEAD"], text=True).strip() != PIN:
        raise ValueError("wrong upstream revision")
    subprocess.run(["git", "-C", upstream, "diff", "--quiet", "HEAD", "--"], check=True)
    cache = (build / "CMakeCache.txt").read_text()
    if "CMAKE_BUILD_TYPE:STRING=Release" not in cache or "DAS_LLVM_DISABLED:BOOL=OFF" not in cache or str(upstream) not in cache:
        raise ValueError("require the benchmark's exact Release/LLVM-enabled CMake configuration")
    cli = upstream / "bin/daslang"
    if not cli.is_file():
        raise ValueError("build stock daslang and libDaScript_runtime first")
    return cli


def child_environment(llvm_runtime_dir=None):
    """Environment of benchmark children only; no inherited Daslang tuning or cache policy."""
    env = {key: value for key, value in os.environ.items() if not key.startswith("DAS_")}
    env["DAS_JOBQUE_THREADS"] = "2"
    if llvm_runtime_dir:
        dependency_dir = llvm_runtime_dir.resolve()
        if not dependency_dir.is_dir():
            raise ValueError("LLVM runtime dependency directory does not exist")
        loader_variable = "DYLD_FALLBACK_LIBRARY_PATH" if platform.system() == "Darwin" else "LD_LIBRARY_PATH"
        env[loader_variable] = str(dependency_dir) + (os.pathsep + env[loader_variable] if env.get(loader_variable) else "")
    return env


class Recorder:
    """Runs children one at a time and keeps every log and row, also of a failed command."""

    def __init__(self, out, env, report):
        self.out, self.env, self.report = out, env, report

    def save(self):
        (self.out / "report.json").write_text(json.dumps(self.report, indent=2) + "\n")

    def run(self, label, command, expected_tier=None, check_output=False, timeout=300, extra_env=None,
            cwd=None, check=None, allow_failure=False):
        """`check` maps stdout to the row's samples; `check_output` uses the kernel validator."""
        print(label, flush=True)
        start = time.perf_counter_ns()
        command_env = {**self.env, **(extra_env or {})}
        process = subprocess.Popen([str(x) for x in command], env=command_env, cwd=cwd or self.out, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, errors="replace", start_new_session=True)
        timed_out = False
        try:
            stdout, _ = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            # Only terminate this command's own process group (compiler/linker children).
            os.killpg(process.pid, signal.SIGTERM)
            try:
                stdout, _ = process.communicate(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                stdout, _ = process.communicate()
        elapsed = time.perf_counter_ns() - start
        (self.out / (label + ".log")).write_text(stdout)
        row = {"label": label, "command": [str(x) for x in command], "wall_ns": elapsed,
               "exit": process.returncode, "timeout": timed_out, "extra_env": extra_env or {}}
        self.report["runs"].append(row)
        self.save()
        if (timed_out or process.returncode != 0) and not allow_failure:
            raise RuntimeError(f"{label} failed; see its log")
        if check_output:
            check = functools.partial(validate, required_tier=expected_tier)
        if check is not None:
            row["samples"] = check(stdout)
            self.save()
        return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validate-log", type=Path, help="functional checksum validation only; prints no timings")
    parser.add_argument("--upstream", type=Path)
    parser.add_argument("--build", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--trials", type=int, default=3)
    parser.add_argument("--llvm-runtime-dir", type=Path, help="Optional installed LLVM dependency directory for benchmark child processes only")
    args = parser.parse_args()
    if args.validate_log:
        validate(args.validate_log.read_text(), "ZDAS_TIER|false|false")
        print(f"functional stock interpreter: {len(EXPECTED)} checksums match; timings excluded")
        return
    if not all((args.upstream, args.build, args.out)) or not 1 <= args.trials <= 10:
        parser.error("require --upstream, --build, --out; trials 1..10")
    upstream, build, out = (p.resolve() for p in (args.upstream, args.build, args.out))
    cli = checked_cli(upstream, build)
    out.mkdir(parents=False, exist_ok=False)
    env = child_environment(args.llvm_runtime_dir)
    # Run in the new scratch directory (not the user's cwd), disable application
    # AST cache and JIT DLL cache, do not pretend to flush the OS page cache.
    compile_cmd = [str(cli), "-dasroot", str(upstream), "-no-module-cache"]
    source = str(HERE / "scalar_branch.das")
    report = {"pin": PIN, "platform": platform.platform(), "python": sys.version,
              "seed": SEED, "kernel_iterations": ROUNDS, "batches": BATCHES,
              "cache_policy": "AST + JIT DLL cache disabled; OS cache not flushed",
              "llvm_runtime_dir": str(args.llvm_runtime_dir.resolve()) if args.llvm_runtime_dir else None,
              "cli_sha256": digest(cli), "fixture_sha256": digest(Path(source)),
              "cmake_cache_sha256": digest(build / "CMakeCache.txt"), "runs": []}

    recorder = Recorder(out, env, report)
    save, run = recorder.save, recorder.run

    def artifact(row, path):
        if not path.is_file() or path.stat().st_size == 0:
            raise RuntimeError(f"empty artifact: {path}")
        item = {"path": str(path.relative_to(out)), "bytes": path.stat().st_size, "sha256": digest(path)}
        if os.access(path, os.X_OK) or path.suffix in (".dylib", ".so"):
            tool = ["otool", "-L", str(path)] if platform.system() == "Darwin" else ["readelf", "-d", str(path)]
            if shutil.which(tool[0]):
                linkage = subprocess.run(tool, cwd=out, text=True, stdout=subprocess.PIPE,
                                         stderr=subprocess.STDOUT, check=False)
                item["linkage"] = linkage.stdout
                item["linkage_exit"] = linkage.returncode
        row.setdefault("artifacts", []).append(item)
        save()

    report["version"] = subprocess.check_output([str(cli), "--version"], cwd=out, env=env, text=True).strip()
    report["runtime_files"] = [
        {"path": str(p.relative_to(upstream)), "bytes": p.stat().st_size, "sha256": digest(p)}
        for p in sorted((upstream / "lib").glob("*DaScript*")) if p.is_file()
    ]
    save()
    # Untimed attribution runs: logging changes timings. Raw upstream parse,
    # infer, optimize, simulate and LLVM JIT plan/emit logs are preserved.
    run("compile-attribution", compile_cmd + ["-compile-only", "-log-compile-time", source])
    # The pinned direct-JIT emitter's inner phase logging requires the source
    # option as well as CLI frontend logging; create a logging-only copy.
    attributed_source = out / "scalar_branch_attribution.das"
    attributed_source.write_text("options log_compile_time = true\n" + Path(source).read_text())
    run("jit-attribution", compile_cmd + ["-jit", "-jit-no-cache", "-log-compile-time", attributed_source, "--", "--jit-opt-level=3"],
        "ZDAS_TIER|true|true", True, extra_env={"DAS_LOG_LEVEL": "info"})
    if "LLVM JIT time:" not in (out / "jit-attribution.log").read_text():
        raise RuntimeError("upstream JIT phase attribution not available")
    for r in range(args.trials):
        trial = out / f"round-{r}"
        trial.mkdir()
        # Each AOT trial creates new artifacts. No previous output or generated
        # C++ source is reused. Configure time is recorded separately.
        native = trial / "stock_native"
        row = run(f"{r}-native-exe-build", compile_cmd + ["-exe", "-output", str(native), source, "--", "--jit-opt-level=3", "--jit-static"])
        artifact(row, native)
        if native.with_suffix(".o").is_file(): artifact(row, native.with_suffix(".o"))
        if not os.access(native, os.X_OK):
            raise RuntimeError("expected executable artifact")
        libbase = trial / "zdas_bench"
        row = run(f"{r}-native-lib-build", compile_cmd + ["-lib", "-lib-export-all", "-output", str(libbase), source, "--", "--jit-opt-level=3"])
        library = libbase.with_suffix(".dylib" if platform.system() == "Darwin" else ".so")
        artifact(row, library); artifact(row, libbase.with_suffix(".h"))
        if libbase.with_suffix(".o").is_file(): artifact(row, libbase.with_suffix(".o"))
        lib_host = trial / "native_lib_host"
        row = run(f"{r}-native-lib-host-compile-link", ["cc", "-std=c11", "-O3", "-Wall", "-Wextra", "-Werror", "-I", trial,
                           HERE / "native_lib_host.c", library, "-Wl,-rpath," + str(trial), "-o", lib_host])
        artifact(row, lib_host)
        generated = trial / "cpp"
        generated.mkdir()
        shutil.copy2(HERE / "cpp_aot_host.cpp", generated / "cpp_aot_host.cpp")
        row = run(f"{r}-cpp-aot-emit", compile_cmd + [str(upstream / "utils/aot/main.das"), "--", "-ctx", source, str(generated)])
        artifact(row, generated / "scalar_branch.das.cpp"); artifact(row, generated / "scalar_branch.das.h")
        run(f"{r}-cpp-aot-configure", ["cmake", "-S", HERE, "-B", build, "-DZDAS_GENERATED=" + str(generated)])
        row = run(f"{r}-cpp-aot-compile-link", ["cmake", "--build", build, "--target", "zdas_benchmark_cpp_aot", "--parallel", "2"])
        cpp_exe = build / "zdas_benchmark_cpp_aot"
        copied = trial / "cpp_aot"
        # Keep each measured native artifact without moving or removing the build output.
        shutil.copy2(cpp_exe, copied)
        artifact(row, copied)
        lanes = [
            ("compile", compile_cmd + ["-compile-only", source], None, False),
            ("interp-prepare", compile_cmd + ["-dry-run", source], None, False),
            ("jit-prepare", compile_cmd + ["-jit", "-jit-no-cache", "-dry-run", source, "--", "--jit-opt-level=3"], None, False),
            ("interp", compile_cmd + [source], "ZDAS_TIER|false|false", True),
            ("jit", compile_cmd + ["-jit", "-jit-no-cache", source, "--", "--jit-opt-level=3"], "ZDAS_TIER|true|true", True),
            ("native-exe", [native], None, True),
            ("cpp-aot", [copied], None, True),
            ("native-lib", [lib_host], None, True),
        ]
        # Rotate process lane order each round. The native library host uses an
        # external timer, including its C ABI call, unlike the in-script timer.
        k = r % len(lanes)
        for name, command, tier, verify in lanes[k:] + lanes[:k]:
            run(f"{r}-{name}", command, tier, verify)
    # Keep complete samples and also provide descriptive per-lane ranges.
    groups = {}
    for row in report["runs"]:
        trial_prefix, _, name = row["label"].partition("-")
        if not trial_prefix.isdigit():
            continue
        groups.setdefault(name, []).append(row)
    report["summary"] = {}
    for name, rows in groups.items():
        wall = [row["wall_ns"] for row in rows]
        result = {"n": len(rows), "wall_median_ns": statistics.median(wall), "wall_min_ns": min(wall), "wall_max_ns": max(wall)}
        if "samples" in rows[0]:
            result["warm_median_ns_by_kernel"] = {
                kind: statistics.median(row["samples"][kind]["warm_median_ns"] for row in rows)
                for kind in ("scalar", "branch")
            }
        report["summary"][name] = result
    report["complete"] = True
    save()
    print(out / "report.json")


if __name__ == "__main__":
    main()
