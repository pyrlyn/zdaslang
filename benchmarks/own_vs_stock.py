#!/usr/bin/env python3
"""Compare exact stock V3 workload under Release: stock JIT vs our two hosts.

No downloads/builds/installs/deletion. The own hosts compile only the two
analyzed kernels; stock compiles its Daslang benchmark wrapper too. The timed
whole-kernel call scopes are similar, the ABI/context boundaries are not the
same. Validate every output independently after process completion.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time

sys.dont_write_bytecode = True
from stock_tiers import PIN, HERE, validate

PHASE = re.compile(r"^ZDAS_OWN_PHASE\|([a-z_]+)\|(\d+)$")
COMMON = {"frontend_total_ns", "frontend_init_ns", "frontend_compile_ns", "export_ns", "ingest_ns", "frontend_shutdown_ns", "provider_ready_ns"}
LLVM = {"provider_setup_ns", "lower_ns", "optimize_ns", "install_ns"}


def own_output(text, tier):
    markers = [line for line in text.splitlines() if line.startswith("ZDAS_OWN_TIER|")]
    if markers != [f"ZDAS_OWN_TIER|{tier}|2"]:
        raise ValueError(f"own native dispatch not proven: {markers}")
    phases = {}
    for line in text.splitlines():
        if line.startswith("ZDAS_OWN_PHASE|"):
            m = PHASE.fullmatch(line)
            if not m or m[1] in phases:
                raise ValueError(f"bad/duplicate phase: {line}")
            phases[m[1]] = int(m[2])
    if set(phases) != COMMON | (LLVM if tier == "llvm" else set()):
        raise ValueError(f"missing/unexpected own phases: {phases}")
    code = [line for line in text.splitlines() if line.startswith("ZDAS_OWN_CODE|")]
    if tier == "zjit" and (len(code) != 1 or not re.fullmatch(r"ZDAS_OWN_CODE\|[1-9]\d*\|[1-9]\d*", code[0])):
        raise ValueError("missing ZJIT native body sizes")
    if tier == "llvm" and code:
        raise ValueError("unexpected LLVM body size claim")
    return {"samples": validate(text), "phases_ns": phases, "native_code_bytes": [int(x) for x in code[0].split('|')[1:]] if code else None}


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f,"sha256").hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for name in ("upstream","stock-build","adapter-dir","own-bin-dir","llvm-runtime-dir","out"):
        ap.add_argument("--"+name,type=Path,required=True)
    ap.add_argument("--trials",type=int,default=3)
    args=ap.parse_args()
    if not 3 <= args.trials <= 10:
        ap.error("3..10 trials")
    u,b,adapter,bin_dir,llvm_lib,out=(getattr(args,n).resolve() for n in ("upstream","stock_build","adapter_dir","own_bin_dir","llvm_runtime_dir","out"))
    if subprocess.check_output(["git","-C",u,"rev-parse","HEAD"],text=True).strip()!=PIN:
        raise ValueError("wrong upstream pin")
    subprocess.run(["git","-C",u,"diff","--quiet","HEAD","--"],check=True)
    if "CMAKE_BUILD_TYPE:STRING=Release" not in (b/"CMakeCache.txt").read_text() or "CMAKE_BUILD_TYPE:STRING=Release" not in (adapter.parent/"CMakeCache.txt").read_text():
        raise ValueError("require stock and thin adapter Release builds")
    suffix=".dylib" if platform.system()=="Darwin" else ".so"
    stock=u/"bin/daslang"; own_llvm=bin_dir/"zdaslang-loop-bench-llvm"; own_zjit=bin_dir/"zdaslang-loop-bench-zjit"
    if not all(p.is_file() for p in (stock,own_llvm,own_zjit,adapter/("libzdaslang_frontend"+suffix))):
        raise ValueError("build stock and separate own Release hosts first")
    source=HERE/"scalar_branch.das"
    env={k:v for k,v in os.environ.items() if not k.startswith("DAS_")}
    env["DAS_JOBQUE_THREADS"]="2"
    loader="DYLD_FALLBACK_LIBRARY_PATH" if platform.system()=="Darwin" else "LD_LIBRARY_PATH"
    env[loader]=str(llvm_lib)+(os.pathsep+env[loader] if env.get(loader) else "")
    out.mkdir(parents=False,exist_ok=False)
    report={"pin":PIN,"platform":platform.platform(),"trials":args.trials,"fixture_sha256":digest(source),
            "cache_policy":"fresh process, AST cache and stock JIT DLL cache disabled; OS cache not flushed",
            "scope":"stock JIT compiles source benchmark wrapper + two kernels; own extracts only two kernels, external host timer around whole C-call",
            "artifacts":{},"runs":[]}
    def save(): (out/"report.json").write_text(json.dumps(report,indent=2)+"\n")
    def artifact(name,path):
        if not path.is_file(): raise ValueError(f"missing artifact {name}")
        tool=["otool","-L",str(path)] if platform.system()=="Darwin" else ["readelf","-d",str(path)]
        if not shutil.which(tool[0]): raise ValueError("dependency inspection unavailable")
        linkage=subprocess.check_output(tool,text=True)
        report["artifacts"][name]={"bytes":path.stat().st_size,"sha256":digest(path),"linkage":linkage}
        return linkage
    artifact("stock_cli",stock)
    artifact("stock_cli_main",u/"lib"/("libdaslang_main"+suffix))
    artifact("stock_core",u/"lib"/("liblibDaScriptDyn"+suffix))
    artifact("stock_runtime",u/"lib"/("liblibDaScriptDyn_runtime"+suffix))
    artifact("stock_llvm",u/"lib/LLVM.dll")
    artifact("installed_llvm",llvm_lib/("libLLVM"+suffix))
    adapter_linkage=artifact("thin_release_adapter",adapter/("libzdaslang_frontend"+suffix))
    llvm_linkage=artifact("own_llvm_host",own_llvm)
    zjit_linkage=artifact("own_zjit_host",own_zjit)
    # Native-only ZJIT host and direct shared adapter/core/runtime must not link LLVM.
    # Ignore path header in otool output; inspect dependencies only.
    deps=lambda text:"\n".join(text.splitlines()[1:])
    if "libLLVM" not in deps(llvm_linkage) or any("libLLVM" in deps(x) for x in (zjit_linkage,adapter_linkage,report["artifacts"]["stock_core"]["linkage"],report["artifacts"]["stock_runtime"]["linkage"])):
        raise ValueError("unexpected native-only/LLVM dependency linkage")
    report["stock_version"]=subprocess.check_output([stock,"--version"],env=env,cwd=out,text=True).strip()
    save()

    def run(label,command,tier=None):
        print(label,flush=True);start=time.perf_counter_ns()
        proc=subprocess.Popen([str(x) for x in command],env=env,cwd=out,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,start_new_session=True)
        timeout=False
        try: output,_=proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            timeout=True;os.killpg(proc.pid,signal.SIGTERM)
            try: output,_=proc.communicate(timeout=10)
            except subprocess.TimeoutExpired: os.killpg(proc.pid,signal.SIGKILL);output,_=proc.communicate()
        elapsed=time.perf_counter_ns()-start
        (out/(label+".log")).write_text(output)
        row={"label":label,"command":[str(x) for x in command],"exit":proc.returncode,"wall_ns":elapsed,"timeout":timeout}
        report["runs"].append(row);save()
        if timeout or proc.returncode: raise RuntimeError(f"failed {label}")
        if tier=="stock": row["samples"]=validate(output,"ZDAS_TIER|true|true")
        elif tier: row.update(own_output(output,tier))
        save()
    base=[stock,"-dasroot",u,"-no-module-cache"]
    lanes=[("stock",base+["-jit","-jit-no-cache",source,"--","--jit-opt-level=3"],"stock"),
           ("llvm",[own_llvm,u,source],"llvm"),("zjit",[own_zjit,u,source],"zjit")]
    for r in range(args.trials):
        k=r%len(lanes)
        for label,cmd,tier in lanes[k:]+lanes[:k]: run(f"{r}-{label}",cmd,tier)
        run(f"{r}-stock-prepare",base+["-jit","-jit-no-cache","-dry-run",source,"--","--jit-opt-level=3"])
        run(f"{r}-stock-compile",base+["-compile-only",source])
    def stats(values):return {"median":statistics.median(values),"min":min(values),"max":max(values)}
    report["summary"]={}
    for kind in ("stock","llvm","zjit","stock-prepare","stock-compile"):
        rows=[v for v in report["runs"] if v["label"].split("-",1)[1]==kind]
        result={"wall_ns":stats([v["wall_ns"] for v in rows])}
        if "samples" in rows[0]: result["kernel_ns"]={key:{"first":stats([v["samples"][key]["first_ns"] for v in rows]),"warm":stats([v["samples"][key]["warm_median_ns"] for v in rows])} for key in ("scalar","branch")}
        if "phases_ns" in rows[0]: result["phases_ns"]={key:stats([v["phases_ns"][key] for v in rows]) for key in rows[0]["phases_ns"]}
        report["summary"][kind]=result
    report["complete"]=True;save();print(out/"report.json")

if __name__=="__main__":main()
