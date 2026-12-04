#!/usr/bin/env python3
"""Compile/analyze trusted fixtures and verify V5 records; never execute source."""
import ctypes
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

EXPECTED_ID = 10613131795583708796  # pinned fixture's exact U32,U32 signature identity
EXPECTED_RECORDS = [
    (1, 0, 0, 0), (2, 0, 0, 0), (3, 2, 0, 0),
    (6, 3, 2, 1), (7, 0, 3, 0), (4, 4, 0, 0),
    (8, 0, 0, 0), (9, 0, 0, 0), (11, 0, 4, 0),
]


def single(adapter, verifier, root, fixture, expected):
    lib = ctypes.CDLL(str(adapter))
    fn = lib.zdas_frontend_managed_export_v5
    fn.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                   ctypes.c_char_p, ctypes.c_size_t]
    fn.restype = ctypes.c_int
    # Explicit 8-byte alignment for the extern snapshot.
    raw = (ctypes.c_uint64 * 68)()
    diag = ctypes.create_string_buffer(2048)
    status = fn(os.fsencode(root), os.fsencode(fixture), raw, diag, len(diag))
    print(f"{fixture.name}: status {status}: {diag.value.decode(errors='replace')}", flush=True)
    if status != expected:
        raise RuntimeError(f"expected status {expected}")
    if status:
        if any(raw):
            raise RuntimeError("partial snapshot published on rejection")
        return
    header = struct.unpack_from("=6IQ", raw)
    if header != (5, 544, 1, 1, len(EXPECTED_RECORDS), 0, EXPECTED_ID):
        raise RuntimeError(f"unexpected header: {header}")
    records = list(struct.iter_unpack("=4I", bytes(raw)[32:]))
    if records[:len(EXPECTED_RECORDS)] != EXPECTED_RECORDS or any(any(r) for r in records[len(EXPECTED_RECORDS):]):
        raise RuntimeError(f"unexpected source records: {records}")
    verify = ctypes.CDLL(str(verifier)).zdas_verify_managed_v5
    verify.argtypes = [ctypes.c_void_p, ctypes.c_uint64, ctypes.c_void_p]
    verify.restype = ctypes.c_int
    counts = (ctypes.c_uint32 * 3)()
    if verify(raw, EXPECTED_ID, counts) != 0 or list(counts) != [1, 1, 1]:
        raise RuntimeError("independent Zig verifier rejected source snapshot")
    print("  Zig V5 verify: balanced alloc/drop 1/1, peak 1; NO execution")


def fixture_variants(source):
    return {
        "renamed": (source.replace("ManagedCell", "OtherCell").replace("owner", "owned")
                    .replace("alias", "borrowed").replace("value", "item"), 0),
        "extra_field": (source.replace("value : uint", "value : uint\n    extra : uint = 0u"), 3),
        "effect": (source.replace("let first = alias.value", 'let first = alias.value\n    print("not executed")'), 3),
        "late_alias": (source.replace("return first", "return alias.value"), 3),
        "guard": (source.replace("return first", 'if (owner != null) {\n        panic("not executed")\n    }\n    return first'), 3),
        "user_finalizer": (source.replace("[export]", "def finalize(var p : ManagedCell) {\n    p.value += 1u\n}\n\n[export]"), 3),
        "wrong_argument": (source.replace("owner.value += b", "owner.value += a"), 3),
        "compile_error": (source.replace("return first", 'return "not a uint"'), 2),
    }


def main():
    if len(sys.argv) == 7 and sys.argv[1] == "single":
        single(*(Path(s).resolve(strict=True) for s in sys.argv[2:6]), int(sys.argv[6]))
        return
    if len(sys.argv) != 5:
        sys.exit("usage: managed_source_proof.py <adapter> <verifier> <pinned root> <minimal fixture>")
    adapter, verifier, root, fixture = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    source = fixture.read_text()
    variants = fixture_variants(source)
    def run(path, expected):
        subprocess.run([sys.executable, __file__, "single", str(adapter), str(verifier),
                        str(root), str(path), str(expected)], check=True)
    run(fixture, 0)
    with tempfile.TemporaryDirectory(prefix="managed-proof-") as tmp:
        for name, (text, status) in variants.items():
            path = Path(tmp) / (name + ".das")
            path.write_text(text)
            run(path, status)
    run(fixture.with_name("memory_lifetime.das"), 3)
    print("PASS: 2 source snapshots, 7 compile-valid refused fixtures, 1 compile failure; no execution")


if __name__ == "__main__":
    main()
