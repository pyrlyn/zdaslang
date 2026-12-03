#!/usr/bin/env python3
"""Narrow source-derived V3 two-kernel LLVM AOT library feasibility (macOS)."""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import signal
import statistics
import subprocess
import sys
import time

sys.dont_write_bytecode = True
from stock_tiers import HERE, PIN, MASK, validate
from own_vs_stock import digest

AOT_PHASES = set("frontend_total_ns frontend_init_ns frontend_compile_ns export_ns ingest_ns frontend_shutdown_ns aot_target_ns aot_lower_ns aot_optimize_ns aot_emit_ns".split())
SEEDS = (0, 1, 2, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff)
BOUNDS = (-2147483648, -7, -1, 0, 1, 2, 7, 31)
SAMPLES = {(seed, n) for seed in SEEDS for n in BOUNDS} | {(123456789 + r, 100000) for r in range(8)} | {(0, 100000), (MASK, 100000)}


def oracle(kind, seed, n):
    acc = seed
    for i in range(max(0, n)):
        if kind == "scalar" or acc < 0x80000000:
            acc = ((acc + i) * 1664525 + 1013904223) & MASK
        else:
            acc = ((acc - i) * 22695477 + 1) & MASK
    return acc


def verify_boundary(text):
    found = set()
    for line in text.splitlines():
        if not line.startswith("ZDAS_AOT_VERIFY|"):
            continue
        m = re.fullmatch(r"ZDAS_AOT_VERIFY\|(\d+)\|(-?\d+)\|(\d+)\|(\d+)", line)
        if not m:
            raise RuntimeError("bad verification row")
        a, n, s, b = map(int, m.groups())
        if (a, n) not in SAMPLES or (a, n) in found:
            raise RuntimeError("unexpected/duplicate verification input")
        if s != oracle("scalar", a, n) or b != oracle("branch", a, n):
            raise RuntimeError("AOT boundary checksum mismatch")
        found.add((a, n))
    if found != SAMPLES:
        raise RuntimeError("missing AOT boundary samples")
    return len(found) * 2


def phases(text):
    if [l for l in text.splitlines() if l.startswith("ZDAS_AOT_OBJECT|")] != ["ZDAS_AOT_OBJECT|2"]:
        raise RuntimeError("no verified two-kernel object")
    result = {}
    for line in text.splitlines():
        if not line.startswith("ZDAS_OWN_PHASE|"):
            continue
        m = re.fullmatch(r"ZDAS_OWN_PHASE\|([a-z_]+)\|(\d+)", line)
        if not m or m[1] in result:
            raise RuntimeError("invalid phase")
        result[m[1]] = int(m[2])
    if set(result) != AOT_PHASES:
        raise RuntimeError("wrong AOT phase set")
    return result


def runtime_times(text):
    measurements = {}
    for key in ("SETUP", "TEARDOWN"):
        matches = [x for x in text.splitlines() if x.startswith("ZDAS_AOT_" + key + "_NS|")]
        if len(matches) != 1 or not re.fullmatch(r"ZDAS_AOT_" + key + r"_NS\|\d+", matches[0]):
            raise RuntimeError("missing/duplicate runtime phase")
        measurements[key.lower() + "_ns"] = int(matches[0].split("|")[1])
    return measurements


def stats(values):
    return dict(median=statistics.median(values), min=min(values), max=max(values))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("upstream", "stock-build", "emitter", "adapter", "llvm-runtime-dir", "out"):
        p.add_argument("--" + name, type=Path, required=True)
    p.add_argument("--trials", type=int, default=3)
    a = p.parse_args()
    if not 3 <= a.trials <= 8 or platform.system() != "Darwin":
        p.error("macOS, 3..8 trials")
    u, b, emitter, adapter, llvm_lib, out = (getattr(a, n).resolve() for n in ("upstream", "stock_build", "emitter", "adapter", "llvm_runtime_dir", "out"))
    if subprocess.check_output(["git", "-C", u, "rev-parse", "HEAD"], text=True).strip() != PIN:
        raise RuntimeError("wrong pin")
    subprocess.run(["git", "-C", u, "diff", "--quiet", "HEAD", "--"], check=True)
    if "CMAKE_BUILD_TYPE:STRING=Release" not in (b / "CMakeCache.txt").read_text() or "CMAKE_BUILD_TYPE:STRING=Release" not in (adapter.parent.parent / "CMakeCache.txt").read_text():
        raise RuntimeError("require pinned Release frontend/toolchain")
    source = HERE / "scalar_branch_aot.das"
    # Assert the kernel-only source matches original workload declarations;
    # do not compare a different recurrence under same labels.
    canonical = (HERE / "scalar_branch.das").read_text().split("[export]\ndef run_benchmark")[0].replace("require daslib/fio\n", "").rstrip()
    if source.read_text().rstrip() != canonical:
        raise RuntimeError("kernel body source drift")
    stock = u / "bin/daslang"
    runtime = u / "lib/liblibDaScriptDyn_runtime.dylib"
    env = {k: v for k, v in os.environ.items() if not k.startswith("DAS_")}
    env["DAS_JOBQUE_THREADS"] = "2"
    env["DYLD_FALLBACK_LIBRARY_PATH"] = str(llvm_lib)
    out.mkdir(exist_ok=False)
    report = dict(pin=PIN, platform=platform.platform(), trials=a.trials, fixture_sha256=digest(source),
                  scope="same two pure source kernels, stock -lib Context generated C ABI vs own stateless direct C ABI; identical driver/timing work; packaging contracts differ",
                  start_load=os.getloadavg(), runs=[], artifacts={})
    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    def artifact(label, path, linkage=False):
        if not path.is_file() or not path.stat().st_size:
            raise RuntimeError("missing artifact " + label)
        item = dict(bytes=path.stat().st_size, sha256=digest(path))
        if linkage:
            item["linkage"] = subprocess.check_output(["otool", "-L", path], text=True)
        report["artifacts"][label] = item
        return item
    for label, path in (("stock_cli", stock), ("stock_runtime", runtime), ("own_emitter", emitter), ("own_adapter", adapter)):
        artifact(label, path, True)

    def run(label, command, kind=None, attributed=False):
        if max(os.getloadavg()[:2]) > 20:
            raise RuntimeError("host load above threshold")
        local_env = dict(env, DAS_LOG_LEVEL="info") if attributed else env
        start = time.perf_counter_ns()
        proc = subprocess.Popen(command, cwd=out, env=local_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, start_new_session=True, preexec_fn=lambda: os.nice(15))
        timed_out = False
        try:
            stdout, _ = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            timed_out = True
            os.killpg(proc.pid, signal.SIGTERM)
            try:
                stdout, _ = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                stdout, _ = proc.communicate()
        elapsed = time.perf_counter_ns() - start
        (out / (label + ".log")).write_text(stdout)
        row = dict(label=label, wall_ns=elapsed, exit=proc.returncode, timeout=timed_out)
        report["runs"].append(row)
        save()
        if timed_out or proc.returncode:
            raise RuntimeError(f"{label} failed")
        if kind == "emit":
            row["phases_ns"] = phases(stdout)
        elif kind == "verify":
            row["checks"] = verify_boundary(stdout)
        elif kind == "runtime":
            row["samples"] = validate(stdout)
            row.update(runtime_times(stdout))
        save()
        print(label, flush=True)
        return row

    base = [stock, "-dasroot", u, "-no-module-cache"]
    for r in range(a.trials):
        trial = out / f"trial-{r}"
        trial.mkdir()
        for lane in ("stock", "own") if r % 2 == 0 else ("own", "stock"):
            prefix = f"{r}-{lane}"
            directory = trial / lane
            directory.mkdir()
            host = directory / "host"
            if lane == "stock":
                libbase = directory / "zdas_bench"
                lib = libbase.with_suffix(".dylib")
                run(prefix + "-library", base + ["-lib", "-lib-export-all", "-output", libbase, source, "--", "--jit-opt-level=3"])
                artifact(prefix + "-header", libbase.with_suffix(".h"))
                artifact(prefix + "-object", libbase.with_suffix(".o"))
                header = libbase.with_suffix(".h").read_text()
                if "zdas_bench_run_benchmark" in header or "zdas_bench_main(" in header:
                    raise RuntimeError("stock header exports extra benchmark wrapper")
                flags = ["-DZDAS_STOCK_LIB=1", "-I", directory]
            else:
                obj = directory / "zdas_own.o"
                lib = directory / "zdas_own.dylib"
                run(prefix + "-object", [emitter, u, source, "--emit-object", obj], "emit")
                artifact(prefix + "-object", obj)
                artifact(prefix + "-header", HERE / "zdas_own_aot.h")
                symbols = subprocess.check_output(["nm", "-gU", obj], text=True)
                if sorted(line.split()[-1] for line in symbols.splitlines() if line.strip()) != ["_zdas_bench_branch", "_zdas_bench_scalar"]:
                    raise RuntimeError("own object exported unexpected symbols")
                run(prefix + "-library", ["cc", "-dynamiclib", obj, "-Wl,-install_name,@rpath/zdas_own.dylib", "-o", lib])
                flags = []
            item = artifact(prefix + "-library", lib, True)
            deps = "\n".join(item["linkage"].splitlines()[1:])
            if lane == "own" and ("liblibDaScript" in deps or "libLLVM" in deps):
                raise RuntimeError("unexpected runtime dependency in pure own AOT library")
            if lane == "stock" and "liblibDaScriptDyn_runtime" not in deps:
                raise RuntimeError("stock context library runtime closure changed")
            run(prefix + "-host-link", ["cc", "-std=c11", "-O3", "-Wall", "-Wextra", "-Werror",
                                       *flags, HERE / "aot_kernel_host.c", lib,
                                       "-Wl,-rpath," + str(directory), "-o", host])
            artifact(prefix + "-host", host, True)
            run(prefix + "-verify", [host, "--verify"], "verify")
            run(prefix + "-runtime", [host], "runtime")
    attr = out / "logging_only.das"
    attr.write_text("options log_compile_time = true\n" + source.read_text())
    attr_dir = out / "attribution"
    attr_dir.mkdir()
    run("stock-attribution", base + ["-lib", "-lib-export-all", "-log-compile-time", "-output", attr_dir / "zdas_bench", attr, "--", "--jit-opt-level=3"], attributed=True)
    report["summary"] = {}
    for lane in ("stock", "own"):
        rows = {suffix: [x for x in report["runs"] if re.fullmatch(r"\d+-" + lane + "-" + suffix, x["label"])]
                for suffix in ("object", "library", "host-link", "runtime")}
        group = dict(library_wall_ns=stats([rows["library"][i]["wall_ns"] + (rows["object"][i]["wall_ns"] if lane == "own" else 0) for i in range(a.trials)]),
                     host_link_ns=stats([r["wall_ns"] for r in rows["host-link"]]),
                     runtime_wall_ns=stats([r["wall_ns"] for r in rows["runtime"]]),
                     setup_ns=stats([r["setup_ns"] for r in rows["runtime"]]),
                     teardown_ns=stats([r["teardown_ns"] for r in rows["runtime"]]),
                     warm_ns={kind: stats([r["samples"][kind]["warm_median_ns"] for r in rows["runtime"]]) for kind in ("scalar", "branch")})
        if lane == "own":
            group["object_process_wall_ns"] = stats([r["wall_ns"] for r in rows["object"]])
            group["link_library_ns"] = stats([r["wall_ns"] for r in rows["library"]])
            group["phases_ns"] = {k: stats([r["phases_ns"][k] for r in rows["object"]]) for k in AOT_PHASES}
        report["summary"][lane] = group
    report["end_load"] = os.getloadavg()
    report["complete"] = True
    save()
    print(json.dumps(report["summary"], indent=2))


if __name__ == "__main__":
    main()
