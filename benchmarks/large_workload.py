#!/usr/bin/env python3
"""Deterministic multi-module Daslang workload with its own Python oracle.

It gives the front end and the JIT a program of realistic size: several modules, hundreds of
functions of four shapes, a struct and arrays. Every result is a pure U32 value that the
oracle here computes without Daslang. `edit=True` changes one constant in the last module,
so a stale cached program prints checksums that the oracle refuses.
"""
import argparse
import functools
from pathlib import Path
import re
import statistics

MODULES, FUNCTIONS, STEPS, BATCHES = 8, 32, 200, 4
MASK = (1 << 32) - 1
SHAPES = ("recurrence", "branch", "array", "struct")
MAIN = "zdas_large_main.das"
# Daslang prints an unsigned value in hexadecimal.
PATTERN = re.compile(r"^ZDAS_LARGE\|(\d+)\|(\d+)\|(\d+)\|(0x[0-9a-f]+)$")

BODIES = {
    "recurrence": """    var acc = seed
    for (i in range(n)) {{
        acc = (acc + uint(i)) * {mul}u + {add}u
    }}
    return acc
""",
    "branch": """    var acc = seed
    for (i in range(n)) {{
        if (acc < {limit}u) {{
            acc = acc * {mul}u + {add}u
        }} else {{
            acc = (acc ^ uint(i)) * {mul}u + 1u
        }}
    }}
    return acc
""",
    "array": """    var values : array<uint>
    values |> resize(64)
    var acc = seed
    for (i in range(n)) {{
        values[i & 63] = values[i & 63] + acc
        acc = acc * {mul}u + {add}u
    }}
    for (value in values) {{
        acc = (acc ^ value) * {mul}u
    }}
    return acc
""",
    "struct": """    var state = State{module}(low = seed, high = {add}u)
    for (i in range(n)) {{
        state.low = state.low * {mul}u + state.high
        state.high = state.high ^ (state.low >> 7u)
    }}
    return state.low + state.high
""",
}


def constants(module, function, edit=False):
    key = module * FUNCTIONS + function
    edited = edit and module == MODULES - 1 and function == 0
    return {"mul": (1664525 + 2654435760 * key) & MASK | 1,
            "add": (1013904223 + 69069 * key + edited) & MASK,
            "limit": (1 << 31) + 7919 * key}


def sources(edit=False):
    """File name to text of every source file."""
    files = {}
    for module in range(MODULES):
        name = f"zdas_large_m{module}"
        parts = [f"options gen2\nmodule {name}\n",
                 f"struct public State{module} {{\n    low : uint\n    high : uint\n}}\n"]
        calls = []
        for function in range(FUNCTIONS):
            shape = SHAPES[function % len(SHAPES)]
            body = BODIES[shape].format(module=module, **constants(module, function, edit))
            parts.append(f"[hint(noinline)]\ndef public m{module}_f{function}(seed : uint; n : int) : uint {{\n{body}}}\n")
            calls.append(f"    acc = m{module}_f{function}(acc, n)\n")
        parts.append(f"[hint(noinline)]\ndef public m{module}_all(seed : uint; n : int) : uint {{\n"
                     f"    var acc = seed\n{''.join(calls)}    return acc\n}}\n")
        files[name + ".das"] = "\n".join(parts)
    requires = "".join(f"require zdas_large_m{m}\n" for m in range(MODULES))
    passes = "".join(f"""        let start{m} = ref_time_ticks()
        let value{m} = m{m}_all(uint(batch + 1), {STEPS})
        let elapsed{m} = get_time_nsec(start{m})
        print("ZDAS_LARGE|{m}|{{batch}}|{{elapsed{m}}}|{{value{m}}}\\n")
""" for m in range(MODULES))
    files[MAIN] = f"""options gen2
require daslib/fio
{requires}
[export]
def main() {{
    print("ZDAS_TIER|{{is_jit_function(@@m0_all)}}|{{is_jit_function(@@m{MODULES - 1}_all)}}\\n")
    for (batch in range({BATCHES})) {{
{passes}    }}
}}
"""
    return files


def evaluate(shape, seed, mul, add, limit):
    acc = seed
    if shape == "recurrence":
        for i in range(STEPS):
            acc = ((acc + i) * mul + add) & MASK
    elif shape == "branch":
        for i in range(STEPS):
            acc = (acc * mul + add if acc < limit else (acc ^ i) * mul + 1) & MASK
    elif shape == "array":
        values = [0] * 64
        for i in range(STEPS):
            values[i & 63] = (values[i & 63] + acc) & MASK
            acc = (acc * mul + add) & MASK
        for value in values:
            acc = ((acc ^ value) * mul) & MASK
    else:
        high = add
        for _ in range(STEPS):
            acc = (acc * mul + high) & MASK
            high ^= acc >> 7
        acc = (acc + high) & MASK
    return acc


@functools.lru_cache(maxsize=None)
def expected(edit=False):
    """(module, batch) to checksum."""
    table = {}
    for module in range(MODULES):
        for batch in range(BATCHES):
            acc = batch + 1
            for function in range(FUNCTIONS):
                acc = evaluate(SHAPES[function % len(SHAPES)], acc, **constants(module, function, edit))
            table[module, batch] = acc
    return table


def validate(text, required_tier=None, edit=False):
    """Per-batch time of all modules; refuses a wrong, missing, duplicate or malformed row."""
    lines = text.splitlines()
    if required_tier is not None and [x for x in lines if x.startswith("ZDAS_TIER|")] != [required_tier]:
        raise ValueError(f"tier dispatch not demonstrated, expected {required_tier}")
    table, elapsed = expected(edit), {}
    for line in lines:
        if not line.startswith("ZDAS_LARGE|"):
            continue
        match = PATTERN.fullmatch(line)
        if not match:
            raise ValueError(f"malformed large workload row: {line}")
        module, batch, nanoseconds, checksum = (int(field, 0) for field in match.groups())
        if (module, batch) in elapsed or table.get((module, batch)) != checksum:
            raise ValueError(f"invalid/duplicate checksum: {line}; expected {table.get((module, batch))}")
        elapsed[module, batch] = nanoseconds
    if set(elapsed) != set(table):
        raise ValueError(f"missing rows: {sorted(set(table) - set(elapsed))}")
    passes = [sum(elapsed[m, b] for m in range(MODULES)) for b in range(BATCHES)]
    return {"first_ns": passes[0], "warm_ns": passes[1:], "warm_median_ns": statistics.median(passes[1:])}


def write(directory, edit=False):
    """Write the sources, leaving files whose text stays the same untouched."""
    for name, text in sources(edit).items():
        path = Path(directory) / name
        if not path.is_file() or path.read_text() != text:
            path.write_text(text)
    return Path(directory) / MAIN


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="existing directory for the generated sources")
    parser.add_argument("--edit", action="store_true")
    options = parser.parse_args()
    print(write(options.directory, options.edit))
