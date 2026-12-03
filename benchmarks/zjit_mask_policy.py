#!/usr/bin/env python3
"""Matched same executable, same Release frontend, pure V3 ZJIT mask A/B."""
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
from own_vs_stock import own_output, digest
from stock_tiers import HERE, PIN


def stats(values):
    return dict(median=statistics.median(values), min=min(values), max=max(values))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("upstream", "binary", "adapter", "llvm-mc", "out"):
        p.add_argument("--" + name, type=Path, required=True)
    p.add_argument("--trials", type=int, default=3)
    p.add_argument("--experiment", choices=("mask", "hoist"), default="mask")
    args = p.parse_args()
    if not 3 <= args.trials <= 10:
        p.error("3..10 trials")
    u, binary, adapter, llvm_mc, out = (getattr(args, n).resolve() for n in ("upstream", "binary", "adapter", "llvm_mc", "out"))
    if subprocess.check_output(["git", "-C", u, "rev-parse", "HEAD"], text=True).strip() != PIN:
        raise RuntimeError("wrong upstream pin")
    subprocess.run(["git", "-C", u, "diff", "--quiet", "HEAD", "--"], check=True)
    if "CMAKE_BUILD_TYPE:STRING=Release" not in (adapter.parent.parent / "CMakeCache.txt").read_text():
        raise RuntimeError("require existing Release adapter")
    linkage = subprocess.check_output(["otool", "-L", binary], text=True)
    if "libLLVM" in "\n".join(linkage.splitlines()[1:]):
        raise RuntimeError("unexpected LLVM link in native-only host")
    source = HERE / "scalar_branch.das"
    env = {k: v for k, v in os.environ.items() if not k.startswith("DAS_")}
    env["DAS_JOBQUE_THREADS"] = "2"
    out.mkdir(exist_ok=False)
    lanes = ("every-op", "observation-only") if args.experiment == "mask" else ("observation-only", "observation-hoisted")
    report = {"pin": PIN, "platform": platform.platform(), "binary_sha256": digest(binary),
              "experiment": args.experiment, "binary_bytes": binary.stat().st_size, "adapter_sha256": digest(adapter),
              "fixture_sha256": digest(source), "linkage": linkage, "trials": args.trials,
              "scope": "same executable, same analyzed kernel/ABI, fresh process, alternating order; no OS cache flush; dump runs separate",
              "start_load": os.getloadavg(), "runs": [], "machine_code": {}}

    def run(policy, label, dump=False):
        start = time.perf_counter_ns()
        proc = subprocess.run(["nice", "-n", "15", binary, u, source, ("dump-" if dump else "") + policy],
                              cwd=out, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=30, check=True)
        elapsed = time.perf_counter_ns() - start
        (out / (label + ".log")).write_text(proc.stdout)
        parsed = own_output(proc.stdout, "zjit")
        if [s for s in proc.stdout.splitlines() if s.startswith("ZDAS_MASK_POLICY|")] != ["ZDAS_MASK_POLICY|" + policy.replace("-", "_")]:
            raise RuntimeError("wrong policy marker")
        if dump:
            lines = [s for s in proc.stdout.splitlines() if s.startswith("ZDAS_NATIVE_HEX|")]
            if len(lines) != 2:
                raise RuntimeError("missing machine-code dump")
            for line, name, count in zip(lines, ("scalar", "branch"), parsed["native_code_bytes"]):
                prefix = f"ZDAS_NATIVE_HEX|{name}|"
                if not line.startswith(prefix):
                    raise RuntimeError("unexpected machine-code dump label")
                code = bytes.fromhex(line[len(prefix):])
                if len(code) != count:
                    raise RuntimeError("machine-code length mismatch")
                # Raw bytes from initialized live mapping, disassemble outside timings.
                asm = subprocess.run([llvm_mc, "--disassemble", "--triple=aarch64-apple-darwin"],
                                     input=" ".join(f"0x{byte:02x}" for byte in code) + "\n",
                                     text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True).stdout
                if "invalid instruction" in asm.lower():
                    raise RuntimeError("invalid machine code disassembly")
                (out / f"{policy}-{name}.s").write_text(asm)
                report["machine_code"][policy + ":" + name] = {"bytes": count, "hex": code.hex(), "sha256": hashlib.sha256(code).hexdigest(),
                                                              "and_instructions": len(re.findall(r"^\s*and\s", asm, flags=re.M))}
        else:
            report["runs"].append(dict(label=label, policy=policy, wall_ns=elapsed, **parsed))

    for lane in lanes:
        run(lane, "dump-" + lane, True)
    for r in range(args.trials):
        for lane in lanes if r % 2 == 0 else reversed(lanes):
            if max(os.getloadavg()[:2]) > 20:
                raise RuntimeError("host load above bounded-test threshold")
            run(lane, f"{r}-{lane}")
    report["end_load"] = os.getloadavg()
    report["summary"] = {}
    for lane in lanes:
        rows = [r for r in report["runs"] if r["policy"] == lane]
        report["summary"][lane] = {"wall_ns": stats([r["wall_ns"] for r in rows]),
            "ready_ns": stats([r["phases_ns"]["provider_ready_ns"] for r in rows]),
            "warm_ns": {kind: stats([r["samples"][kind]["warm_median_ns"] for r in rows]) for kind in ("scalar", "branch")}}
    (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report["summary"], indent=2))
    print(json.dumps({k: {x: v[x] for x in ("bytes", "and_instructions")} for k, v in report["machine_code"].items()}, indent=2))


if __name__ == "__main__":
    main()
