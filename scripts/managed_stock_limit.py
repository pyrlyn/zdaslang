#!/usr/bin/env python3
"""Stock-only logical heap limit test. Never induce host OOM or call ZGC."""
import ctypes
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def run_one(adapter, root, fixture, policy):
    fn = ctypes.CDLL(str(adapter)).zdas_frontend_memory_probe_v1
    fn.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32,
                   ctypes.c_char_p, ctypes.c_size_t]
    fn.restype = ctypes.c_int
    diag = ctypes.create_string_buffer(1024)
    status = fn(os.fsencode(root), os.fsencode(fixture), policy, diag, len(diag))
    print(f"stock bounded heap, persistent={policy}: {status}, {diag.value.decode()}")
    if status != 4 or diag.value != b"stock interpreter panic":
        raise RuntimeError("expected stock interpreter refusal at one-byte logical heap limit")


def main():
    if len(sys.argv) == 6 and sys.argv[1] == "single":
        run_one(*(Path(s).resolve(strict=True) for s in sys.argv[2:5]), int(sys.argv[5]))
        return
    if len(sys.argv) != 4:
        sys.exit("usage: managed_stock_limit.py <adapter> <pinned root> <memory_lifetime.das>")
    adapter, root, original = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    text = original.read_text().replace("options gen2", "options gen2\noptions heap_size_limit = 1", 1)
    with tempfile.TemporaryDirectory(prefix="managed-stock-limit-") as tmp:
        fixture = Path(tmp) / "limited_memory.das"
        fixture.write_text(text)
        for policy in (0, 1):
            subprocess.run([sys.executable, __file__, "single", str(adapter), str(root),
                            str(fixture), str(policy)], check=True)
    print("PASS: stock-only one-byte logical heap cap, no host OOM, no ZGC call")


if __name__ == "__main__":
    main()
