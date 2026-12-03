#!/usr/bin/env python3
"""Matched actual stock interpreted main/driver and Context-installed JIT loops."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys
import time

sys.dont_write_bytecode = True
from stock_tiers import HERE, PIN, validate
from own_vs_stock import digest

PHASES = set("initialize_ns frontend_ns export_ns simulate_ns provider_ns install_ns caller_ns restore_ns shutdown_ns".split())


def checks(text):
    if [x for x in text.splitlines() if x.startswith("ZDAS_CALLER_TIER|")] != ["ZDAS_CALLER_TIER|false|false"]:
        raise RuntimeError("main/driver not stock interpreted")
    return validate(text, "ZDAS_TIER|true|true")


def own(text, provider):
    if [x for x in text.splitlines() if x.startswith("ZDAS_CONTEXT_TIER|")] != [f"ZDAS_CONTEXT_TIER|{provider}|2|2|16"]:
        raise RuntimeError("missing Context install/restore accounting")
    phases = {}
    for line in text.splitlines():
        if not line.startswith("ZDAS_CONTEXT_PHASE|"):
            continue
        m = re.fullmatch(r"ZDAS_CONTEXT_PHASE\|([a-z_]+)\|(\d+)", line)
        if not m or m[1] in phases:
            raise RuntimeError("malformed/duplicate context phase")
        phases[m[1]] = int(m[2])
    if set(phases) != PHASES:
        raise RuntimeError("wrong Context phase set")
    return phases


def stats(values):
    return dict(median=statistics.median(values), min=min(values), max=max(values))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("upstream", "stock-build", "adapter", "bin-dir", "llvm-runtime-dir", "out"):
        p.add_argument("--" + name, type=Path, required=True)
    p.add_argument("--trials", type=int, default=3)
    a = p.parse_args()
    if not 3 <= a.trials <= 8:
        p.error("3..8 trials")
    u, b, adapter, bins, llvm_lib, out = (getattr(a, n).resolve() for n in ("upstream", "stock_build", "adapter", "bin_dir", "llvm_runtime_dir", "out"))
    if subprocess.check_output(["git", "-C", u, "rev-parse", "HEAD"], text=True).strip() != PIN:
        raise RuntimeError("wrong upstream pin")
    subprocess.run(["git", "-C", u, "diff", "--quiet", "HEAD", "--"], check=True)
    if "CMAKE_BUILD_TYPE:STRING=Release" not in (b / "CMakeCache.txt").read_text():
        raise RuntimeError("stock not Release")
    cache = (adapter.parent.parent / "CMakeCache.txt").read_text()
    if "CMAKE_BUILD_TYPE:STRING=Release" not in cache or "ZDAS_STATIC_CONTEXT_DISPATCH:BOOL=ON" not in cache:
        raise RuntimeError("not complete static Release Context adapter")
    source = HERE / "scalar_branch_context.das"
    stock = u / "bin/daslang"
    llvm, zjit = (bins / ("zdaslang-context-bench-" + provider) for provider in ("llvm", "zjit"))
    env = {k: v for k, v in os.environ.items() if not k.startswith("DAS_")}
    env["DAS_JOBQUE_THREADS"] = "2"
    env["DYLD_FALLBACK_LIBRARY_PATH"] = str(llvm_lib)
    out.mkdir(exist_ok=False)
    report = {"pin": PIN, "platform": platform.platform(), "fixture_sha256": digest(source),
              "scope": "same interpreted source main/driver with selected native kernel markers, stock no-cache JIT vs own Context wrappers; separate phase attribution",
              "trials": a.trials, "start_load": os.getloadavg(), "runs": [], "artifacts": {}}
    for label, file in (("stock", stock), ("stock_core", u / "lib/liblibDaScriptDyn.dylib"),
                        ("stock_runtime", u / "lib/liblibDaScriptDyn_runtime.dylib"),
                        ("static_core", u / "lib/liblibDaScript.a"), ("static_runtime", u / "lib/liblibDaScript_runtime.a"),
                        ("adapter", adapter), ("llvm", llvm), ("zjit", zjit)):
        linkage = "" if file.suffix == ".a" else subprocess.check_output(["otool", "-L", file], text=True)
        report["artifacts"][label] = dict(bytes=file.stat().st_size, sha256=digest(file), linkage=linkage)
        deps = "\n".join(linkage.splitlines()[1:])
        if label in ("zjit", "adapter") and "libLLVM" in deps:
            raise RuntimeError("unexpected LLVM dependency in native-only path")
        if label == "adapter" and "liblibDaScriptDyn" in deps:
            raise RuntimeError("mixed static/dynamic stock runtime")
    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    def run(label, command, tier=None, attributed=False):
        if max(os.getloadavg()[:2]) > 20:
            raise RuntimeError("host load above threshold")
        child_env = dict(env, DAS_LOG_LEVEL="info") if attributed else env
        start = time.perf_counter_ns()
        # Direct exec preserves the process-local dyld path, unlike system nice.
        proc = subprocess.run(command, cwd=out, env=child_env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, timeout=60, preexec_fn=lambda: os.nice(15))
        elapsed = time.perf_counter_ns() - start
        (out / (label + ".log")).write_text(proc.stdout)
        row = {"label": label, "tier": tier, "wall_ns": elapsed, "exit": proc.returncode}
        report["runs"].append(row)
        save()
        if proc.returncode:
            raise RuntimeError(f"{label}: exit {proc.returncode}")
        if tier is not None:
            row["samples"] = checks(proc.stdout)
            if tier != "stock":
                row["phases_ns"] = own(proc.stdout, tier)
        save()
        print(label, flush=True)
    base = [stock, "-dasroot", u, "-no-module-cache"]
    lanes = (("stock", base + ["-jit", "-jit-no-cache", source, "--", "--jit-opt-level=3"]),
             ("llvm", [llvm, u, source]), ("zjit", [zjit, u, source]))
    for r in range(a.trials):
        k = r % len(lanes)
        for name, cmd in lanes[k:] + lanes[:k]:
            run(f"{r}-{name}", cmd, name)
        run(f"{r}-stock-prepare", base + ["-jit", "-jit-no-cache", "-dry-run", source, "--", "--jit-opt-level=3"])
        run(f"{r}-stock-frontend", base + ["-compile-only", source])
    attr = out / "logging_only.das"
    attr.write_text(source.read_text().replace("options gen2", "options gen2\noptions log_compile_time = true", 1))
    run("stock-attribution", base + ["-jit", "-jit-no-cache", "-log-compile-time", attr, "--", "--jit-opt-level=3"], "stock", True)
    if "LLVM JIT time:" not in (out / "stock-attribution.log").read_text():
        raise RuntimeError("stock JIT phase attribution missing")
    report["summary"] = {}
    for name in ("stock", "llvm", "zjit", "stock-prepare", "stock-frontend"):
        rows = [row for row in report["runs"] if re.fullmatch(r"\d+-" + name, row["label"])]
        item = {"wall_ns": stats([row["wall_ns"] for row in rows])}
        if "samples" in rows[0]:
            item["warm_ns"] = {kind: stats([r["samples"][kind]["warm_median_ns"] for r in rows]) for kind in ("scalar", "branch")}
        if "phases_ns" in rows[0]:
            item["phases_ns"] = {key: stats([r["phases_ns"][key] for r in rows]) for key in PHASES}
        report["summary"][name] = item
    report["end_load"] = os.getloadavg()
    report["complete"] = True
    save()
    print(json.dumps(report["summary"], indent=2))


if __name__ == "__main__":
    main()
