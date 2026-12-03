#!/usr/bin/env python3
"""Independent binary32 oracle for the real stock semantic fixture, not native coverage."""
import struct
import sys

def f32(bits):
    return struct.unpack(">f", struct.pack(">I", bits))[0]

def bits(value):
    try:
        return struct.unpack(">I", struct.pack(">f", value))[0]
    except OverflowError:
        return 0xff800000 if value < 0 else 0x7f800000

def isnan_bits(value):
    return value & 0x7f800000 == 0x7f800000 and value & 0x007fffff != 0

def main(path, native_path=None):
    edges = set()
    cases = set()
    stock = {}
    checks = nan_class = nan_payload_noncanonical = 0
    with open(path) as lines:
        for line in lines:
            if not line.startswith("FP|"):
                continue
            row = line.strip().split("|")
            assert len(row) == 13, row
            a_bits,b_bits,*actual = [int(s,0) for s in row[1:]]
            assert (a_bits,b_bits) not in cases
            cases.add((a_bits,b_bits))
            stock[(a_bits,b_bits)] = actual
            edges.update((a_bits,b_bits))
            a,b = f32(a_bits), f32(b_bits)
            # f64 exactly covers two binary32 operands' product; each
            # operation rounds explicitly, not a fused mul-add.
            expected = [bits(a+b),bits(a-b),bits(a*b),bits(f32(bits(a*b))+b),
                        1 if a==b else 2,1 if a!=b else 2,
                        1 if a<b else 2,1 if a<=b else 2,
                        1 if a>b else 2,1 if a>=b else 2]
            for idx,(got,want) in enumerate(zip(actual,expected)):
                if idx<4 and isnan_bits(want):
                    assert isnan_bits(got), (a_bits,b_bits,idx,got,want)
                    nan_class+=1
                    nan_payload_noncanonical += got != want
                else:
                    assert got==want, (hex(a_bits),hex(b_bits),idx,hex(got),hex(want))
                    checks+=1
    assert len(edges)==16 and len(cases)==256
    assert cases == {(a,b) for a in edges for b in edges}
    print(f"stock rows={len(cases)} exact_non_nan_bits_or_predicates={checks} nan_class={nan_class} nan_payload_diff_from_python={nan_payload_noncanonical}")

    if native_path is None:
        return
    rows = {"LLVM": set(), "ZJIT": set()}
    raw_equal = dict.fromkeys(rows, 0)
    payload_diff = dict.fromkeys(rows, 0)
    with open(native_path) as lines:
        for line in lines:
            row = line.strip().split("|")
            if row[0] not in rows:
                continue
            provider = row[0]
            assert len(row) == 13, row
            a,b,*actual = [int(s,0) for s in row[1:]]
            key = (a,b)
            assert key in stock and key not in rows[provider]
            rows[provider].add(key)
            for idx,(got,want) in enumerate(zip(actual, stock[key])):
                if got==want:
                    raw_equal[provider]+=1
                elif idx<4 and isnan_bits(want) and isnan_bits(got):
                    payload_diff[provider]+=1
                else:
                    raise AssertionError((provider,hex(a),hex(b),idx,hex(got),hex(want)))
    for provider, keys in rows.items():
        assert keys == cases, (provider, len(keys))
        assert raw_equal[provider] + payload_diff[provider] == 2560
        print(f"{provider} synthetic typed IR: rows={len(keys)} exact_raw_matches={raw_equal[provider]} nan_payload_difference={payload_diff[provider]}")

if __name__=="__main__":
    main(*sys.argv[1:])
