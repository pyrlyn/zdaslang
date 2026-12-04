#!/usr/bin/env python3
"""Diagnostic only: analyze trusted local .das input, never execute script."""
import ctypes
import os
import sys
from pathlib import Path

if len(sys.argv) != 4:
    sys.exit("usage: managed_inventory.py <adapter dylib/so> <pinned das root> <fixture>")
library, root, fixture = (Path(s).resolve(strict=True) for s in sys.argv[1:])
fn = ctypes.CDLL(str(library)).zdas_frontend_managed_inventory
fn.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t]
fn.restype = ctypes.c_int
diag = ctypes.create_string_buffer(2048)
status = fn(os.fsencode(root), os.fsencode(fixture), diag, len(diag))
flush = ctypes.CDLL(None).fflush
flush.argtypes = [ctypes.c_void_p]
flush.restype = ctypes.c_int
flush(None)
print(f"status {status}: {diag.value.decode(errors='replace')}", flush=True)
sys.exit(status)
