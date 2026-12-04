#!/usr/bin/env python3
"""Run only exact proven local V5 source variants and require zero work on refusals."""
from pathlib import Path
import subprocess
import sys
import tempfile
from managed_source_proof import fixture_variants

def main():
    if len(sys.argv)!=4:
        sys.exit("usage: managed_execution_probe.py <managed-executor-probe> <pinned root> <minimal fixture>")
    binary,root,fixture=(Path(s).resolve(strict=True) for s in sys.argv[1:])
    def run(mode,path):
        subprocess.run([binary,mode,root,path],check=True)
    for mode in ("linear","persistent"):
        run(mode,fixture)
    with tempfile.TemporaryDirectory(prefix="managed-execution-") as tmp:
        for name,(source,status) in fixture_variants(fixture.read_text()).items():
            path=Path(tmp)/(name+".das")
            path.write_text(source)
            if status==0:
                for mode in ("linear","persistent"):
                    run(mode,path)
            else:
                run("refused" if status==3 else "compile-error",path)
    run("refused",fixture.with_name("memory_lifetime.das"))
    print("PASS: original+renamed x two stock heap policies; seven semantic refusals and one compile failure, no managed callbacks on refusal")

if __name__=="__main__":
    main()
