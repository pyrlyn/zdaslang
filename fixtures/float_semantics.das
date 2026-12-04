options gen2
require daslib/fio
require daslib/math_bits

[export, hint(noinline)]
def fp_add(a,b : float) : float { return a+b; }
[export, hint(noinline)]
def fp_sub(a,b : float) : float { return a-b; }
[export, hint(noinline)]
def fp_mul(a,b : float) : float { return a*b; }
[export, hint(noinline)]
def fp_affine(a,b : float) : float { return a*b+b; }
[export, hint(noinline)]
def fp_eq(a,b : float) : float { return a==b ? 1.0 : 2.0; }
[export, hint(noinline)]
def fp_ne(a,b : float) : float { return a!=b ? 1.0 : 2.0; }
[export, hint(noinline)]
def fp_lt(a,b : float) : float { return a<b ? 1.0 : 2.0; }
[export, hint(noinline)]
def fp_le(a,b : float) : float { return a<=b ? 1.0 : 2.0; }
[export, hint(noinline)]
def fp_gt(a,b : float) : float { return a>b ? 1.0 : 2.0; }
[export, hint(noinline)]
def fp_ge(a,b : float) : float { return a>=b ? 1.0 : 2.0; }

[export, hint(noinline)]
def exercise_fp(x,y : uint) {
    let a=uint_bits_to_float(x)
    let b=uint_bits_to_float(y)
    print("FP|{x}|{y}|{float_bits_to_uint(fp_add(a,b))}|{float_bits_to_uint(fp_sub(a,b))}|{float_bits_to_uint(fp_mul(a,b))}|{float_bits_to_uint(fp_affine(a,b))}|{fp_eq(a,b)}|{fp_ne(a,b)}|{fp_lt(a,b)}|{fp_le(a,b)}|{fp_gt(a,b)}|{fp_ge(a,b)}\n")
}

[export]
def main() {
    let edges = fixed_array(0x00000000u,0x80000000u,0x3f800000u,0xbf800000u,0x7f800000u,0xff800000u,0x7fc12345u,0xffc54321u,0x7f800001u,0x00000001u,0x80000001u,0x00800000u,0x7f7fffffu,0xff7fffffu,0x3f800001u,0xbf800001u)
    for (a in edges) {
        for (b in edges) { exercise_fp(a,b); }
    }
}
