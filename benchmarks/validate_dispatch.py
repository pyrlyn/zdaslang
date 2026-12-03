#!/usr/bin/env python3
"""Verify actual interpreted stock benchmark caller using installed native kernels."""
from pathlib import Path
import sys
sys.dont_write_bytecode = True
from stock_tiers import validate

if len(sys.argv) != 2:
    raise SystemExit("usage: validate_dispatch.py <captured Context loop log>")
validate(Path(sys.argv[1]).read_text(), "ZDAS_TIER|true|true")
print("stock interpreted benchmark caller: both JIT markers and 16 independent checksums pass")
