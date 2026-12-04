#!/usr/bin/env python3
"""Direct runner C ABI transaction gate: second provider callback fails."""
import ctypes as C
import os
from pathlib import Path
import subprocess
import sys


class Entry(C.Structure):
    _fields_ = [("abi_version", C.c_uint32), ("entry_abi", C.c_uint32), ("address", C.c_size_t)]


class Summary(C.Structure):
    _fields_ = [(name, C.c_uint32) for name in (
        "requested", "eligible", "fallback", "build_calls", "installed",
        "native_eval_checks", "native_invoke_checks", "fallback_checks",
        "cmres_checks", "caller_checks", "wrapper_calls", "restored", "restored_checks")]


def single(adapter, root, fixture, policy):
    fn = C.CDLL(str(adapter)).zdas_frontend_run_v4
    native_calls = 0
    builds = 0

    @C.CFUNCTYPE(C.c_uint32, C.c_uint32, C.c_uint32)
    def native(a, b):
        nonlocal native_calls
        native_calls += 1
        return (a + b) & 0xffffffff

    Builder = C.CFUNCTYPE(C.c_int, C.c_void_p, C.c_char_p, C.c_void_p, C.POINTER(Entry))

    @Builder
    def build(user, name, unit, entry):
        nonlocal builds
        builds += 1
        if builds == 1 and name == b"sum_pair":
            entry[0] = Entry(4, 1, C.cast(native, C.c_void_p).value)
            return 0
        return 1

    fn.argtypes = [C.c_char_p, C.c_char_p, C.c_uint32, C.POINTER(C.c_char_p),
                   C.c_uint32, Builder, C.c_void_p, C.POINTER(Summary), C.c_char_p, C.c_size_t]
    fn.restype = C.c_int
    names = [b"sum_pair", b"choose_pair"] + ([b"xor_pair"] if policy else [])
    array = (C.c_char_p * len(names))(*names)
    diag = C.create_string_buffer(1024)
    summary = Summary()
    status = fn(os.fsencode(root), os.fsencode(fixture), policy, array, len(names), build, None,
                C.byref(summary), diag, len(diag))
    if (status, builds, native_calls, summary.requested, summary.eligible, summary.fallback,
        summary.build_calls, summary.installed, summary.restored, summary.wrapper_calls,
        summary.caller_checks) != (5, 2, 0, len(names), 2, policy, 2, 0, 0, 0, 0):
        raise RuntimeError(f"partial publication or fallback: status={status}, {diag.value!r}")
    if b"no fallback" not in diag.value:
        raise RuntimeError("missing provider failure diagnostic")
    print(f"policy={policy}: two builders, zero installs/native calls/main; no fallback PASS")


def main():
    if len(sys.argv) == 6 and sys.argv[1] == "single":
        single(*(Path(s).resolve(strict=True) for s in sys.argv[2:5]), int(sys.argv[5]))
        return
    if len(sys.argv) != 4:
        sys.exit("usage: runner_build_failure.py <adapter> <pinned root> <fixture>")
    adapter, root, fixture = (Path(s).resolve(strict=True) for s in sys.argv[1:])
    for policy in (0, 1):
        proc = subprocess.run([sys.executable, __file__, "single", str(adapter), str(root),
                               str(fixture), str(policy)], check=True, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if "RUN_VALUE|" in proc.stdout or "RUN_TIER|" in proc.stdout:
            raise RuntimeError("main ran after failed provider build")
        print(proc.stdout, end="")


if __name__ == "__main__":
    main()
