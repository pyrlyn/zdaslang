#!/usr/bin/env python3
"""Independent binary64 oracle using the common FP fixture harness."""
import sys
from float_semantics_oracle import main as check

def main(path, native_path=None):
    check(path,native_path,double=True)

if __name__=="__main__":
    main(*sys.argv[1:])
