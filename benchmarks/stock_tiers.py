#!/usr/bin/env python3
"""Reproducible local stock-tier benchmark. No installs, no fetch, no deletion.

Build the separately pinned stock Release tool first. This driver retains all
logs/artifacts and refuses checksum mismatches or interpreter fallback in JIT.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import statistics
import shutil
import subprocess
import sys
import time

PIN = "354993026c249ba1c13dd4393b54e34681777951"
HERE = Path(__file__).resolve().parent
SEED, ROUNDS, BATCHES = 123456789, 100000, 8
MASK = (1 << 32) - 1
PATTERN = re.compile(r"^ZDAS_BENCH\|(scalar|branch)\|(\d+)\|(\d+)\|(0x[0-9a-fA-F]+|\d+)$")


def oracle(kind, r):
    acc = SEED + r
    for i in range(ROUNDS):
        if kind == "scalar" or acc < (1 << 31):
            acc = ((acc + i) * 1664525 + 1013904223) & MASK
        else:
            acc = ((acc - i) * 22695477 + 1) & MASK
    return acc


EXPECTED = {(kind, r): oracle(kind, r) for kind in ("scalar", "branch") for r in range(BATCHES)}


def validate(text, required_tier=None):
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
        if key in samples or key not in EXPECTED or int(checksum, 0) != EXPECTED[key]:
            raise ValueError(f"invalid/duplicate checksum: {line}; expected {EXPECTED.get(key)}")
        samples[key] = int(elapsed)
    if set(samples) != set(EXPECTED):
        raise ValueError(f"missing benchmark cases: {set(EXPECTED) - set(samples)}")
    if required_tier is not None and markers != [required_tier]:
        raise ValueError(f"tier dispatch not demonstrated: {markers}, expected {required_tier}")
    return {kind: {"first_ns": samples[kind, 0],
                   "warm_ns": [samples[kind, r] for r in range(1, BATCHES)],
                   "warm_median_ns": statistics.median(samples[kind, r] for r in range(1, BATCHES))}
            for kind in ("scalar", "branch")}


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validate-log", type=Path, help="functional checksum validation only; prints no timings")
    parser.add_argument("--upstream", type=Path)
    parser.add_argument("--build", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--trials", type=int, default=3)
    args = parser.parse_args()
    if args.validate_log:
        validate(args.validate_log.read_text(), "ZDAS_TIER|false|false")
        print(f"functional stock interpreter: {len(EXPECTED)} checksums match; timings excluded")
        return
    if not all((args.upstream, args.build, args.out)) or not 1 <= args.trials <= 10:
        parser.error("require --upstream, --build, --out; trials 1..10")
    if platform.system() not in ("Darwin", "Linux"):
        parser.error("stock harness currently targets macOS/Linux")
    upstream, build, out = (p.resolve() for p in (args.upstream, args.build, args.out))
    if subprocess.check_output(["git", "-C", upstream, "rev-parse", "HEAD"], text=True).strip() != PIN:
        raise ValueError("wrong upstream revision")
    subprocess.run(["git", "-C", upstream, "diff", "--quiet", "HEAD", "--"], check=True)
    cache = (build / "CMakeCache.txt").read_text()
    if "CMAKE_BUILD_TYPE:STRING=Release" not in cache or "DAS_LLVM_DISABLED:BOOL=OFF" not in cache or str(upstream) not in cache:
        raise ValueError("require the benchmark's exact Release/LLVM-enabled CMake configuration")
    cli = upstream / "bin/daslang"
    if not cli.is_file():
        raise ValueError("build stock daslang and libDaScript_runtime first")
    out.mkdir(parents=False, exist_ok=False)
    env = os.environ.copy()
    # Run in the new scratch directory (not the user's cwd), disable application
    # AST cache and JIT DLL cache, do not pretend to flush the OS page cache.
    env["DAS_JOBQUE_THREADS"] = "2"
    compile_cmd = [str(cli), "-dasroot", str(upstream), "-no-module-cache"]
    source = str(HERE / "scalar_branch.das")
    report = {"pin": PIN, "platform": platform.platform(), "python": sys.version,
              "seed": SEED, "kernel_iterations": ROUNDS, "batches": BATCHES,
              "cache_policy": "AST + JIT DLL cache disabled; OS cache not flushed",
              "cli_sha256": digest(cli), "fixture_sha256": digest(Path(source)),
              "cmake_cache_sha256": digest(build / "CMakeCache.txt"), "runs": []}

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")

    def run(label, command, expected_tier=None, check_output=False, timeout=300):
        print(label, flush=True)
        start = time.perf_counter_ns()
        try:
            process = subprocess.run([str(x) for x in command], env=env, cwd=out, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, text=True, check=False, timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            captured = exc.stdout or b""
            (out / (label + ".log")).write_bytes(captured.encode() if isinstance(captured, str) else captured)
            raise RuntimeError(f"timeout: {label}") from exc
        elapsed = time.perf_counter_ns() - start
        (out / (label + ".log")).write_text(process.stdout)
        row = {"label": label, "command": [str(x) for x in command], "wall_ns": elapsed,
               "exit": process.returncode}
        report["runs"].append(row)
        save()
        if process.returncode != 0:
            raise RuntimeError(f"{label} failed; see its log")
        if check_output:
            row["samples"] = validate(process.stdout, expected_tier)
            save()
        return row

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
    run("jit-attribution", compile_cmd + ["-jit", "-jit-no-cache", "-log-compile-time", source, "--", "--jit-opt-level=3"],
        "ZDAS_TIER|true|true", True)
    for r in range(args.trials):
        trial = out / f"round-{r}"
        trial.mkdir()
        # Each AOT trial creates new artifacts. No previous output or generated
        # C++ source is reused. Configure time is recorded separately.
        native = trial / "stock_native"
        row = run(f"{r}-native-exe-build", compile_cmd + ["-exe", "-output", str(native), source, "--", "--jit-opt-level=3", "--jit-static"])
        artifact(row, native)
        if not os.access(native, os.X_OK):
            raise RuntimeError("expected executable artifact")
        libbase = trial / "zdas_bench"
        row = run(f"{r}-native-lib-build", compile_cmd + ["-lib", "-lib-export-all", "-output", str(libbase), source, "--", "--jit-opt-level=3"])
        library = libbase.with_suffix(".dylib" if platform.system() == "Darwin" else ".so")
        artifact(row, library); artifact(row, libbase.with_suffix(".h"))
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
    report["complete"] = True
    save()
    print(out / "report.json")


if __name__ == "__main__":
    main()
