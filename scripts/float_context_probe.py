#!/usr/bin/env python3
"""Actual V7 Context dispatch, exact stock raw results and rejection before execution."""
from pathlib import Path
import subprocess
import sys
from runner_probe import SUMMARY
from float_semantics_oracle import main as independent_oracle

BATCHES = (("fp_add", "fp_sub", "fp_mul", "fp_affine"),
           ("fp_eq", "fp_ne", "fp_lt", "fp_le", "fp_gt", "fp_ge"))
REFUSED = ("fp_div", "fp_convert", "fp_effect", "fp_double", "fp_nested")

def main():
    if len(sys.argv) != 6:
        sys.exit("usage: float_context_probe.py <runner> <pinned root> <fixture> <refused> <stock-log>")
    runner,root,fixture,refused,stock = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    independent_oracle(stock)
    stock_bytes = stock.read_bytes()
    for backend in ("llvm","zjit"):
        def invoke(mode,names,source):
            return subprocess.run([runner,"run",f"--jit={backend}",f"--mode={mode}",f"--das-root={root}",
                *[f"--export={n}" for n in names],source],capture_output=True)
        for names in BATCHES:
            p=invoke("strict",names,fixture)
            assert p.returncode==0 and p.stdout==stock_bytes, (backend,p.stderr)
            matches=[SUMMARY.fullmatch(s) for s in p.stderr.decode().splitlines() if s.startswith("ZDAS_RUN|")]
            assert len(matches)==1 and matches[0] and matches[0][1]==backend
            count=len(names)
            assert tuple(map(int,matches[0].groups()[1:]))==(0,count,count,0,count,count,count,count*256,1), p.stderr
        for mode in ("strict","hybrid"):
            for name in REFUSED:
                p=invoke(mode,("fp_ok",name),refused)
                assert p.returncode!=0 and p.stdout==b"", (backend,mode,name,p.stdout,p.stderr)
                matches=[SUMMARY.fullmatch(s) for s in p.stderr.decode().splitlines() if s.startswith("ZDAS_RUN|")]
                assert len(matches)==1 and matches[0] and tuple(map(int,matches[0].groups()[1:]))[4:]==(0,0,0,0,0),p.stderr
        print(f"{backend}: 10 actual installs/restores, 2560 native calls, all stock output bytes matched; 10 strict/hybrid refusals before any provider build or main")

if __name__=="__main__":
    main()
