options gen2
require daslib/fio
require daslib/math_bits

[export, hint(noinline)]
def dp_add(a,b : double) : double { return a+b; }
[export, hint(noinline)]
def dp_sub(a,b : double) : double { return a-b; }
[export, hint(noinline)]
def dp_mul(a,b : double) : double { return a*b; }
[export, hint(noinline)]
def dp_affine(a,b : double) : double { return a*b+b; }
[export, hint(noinline)]
def dp_eq(a,b : double) : double { return a==b ? 1.0lf : 2.0lf; }
[export, hint(noinline)]
def dp_ne(a,b : double) : double { return a!=b ? 1.0lf : 2.0lf; }
[export, hint(noinline)]
def dp_lt(a,b : double) : double { return a<b ? 1.0lf : 2.0lf; }
[export, hint(noinline)]
def dp_le(a,b : double) : double { return a<=b ? 1.0lf : 2.0lf; }
[export, hint(noinline)]
def dp_gt(a,b : double) : double { return a>b ? 1.0lf : 2.0lf; }
[export, hint(noinline)]
def dp_ge(a,b : double) : double { return a>=b ? 1.0lf : 2.0lf; }

[export, hint(noinline)]
def exercise_dp(x,y : uint64) {
    let a=uint64_bits_to_double(x)
    let b=uint64_bits_to_double(y)
    print("DP|{x}|{y}|{double_bits_to_uint64(dp_add(a,b))}|{double_bits_to_uint64(dp_sub(a,b))}|{double_bits_to_uint64(dp_mul(a,b))}|{double_bits_to_uint64(dp_affine(a,b))}|{dp_eq(a,b)}|{dp_ne(a,b)}|{dp_lt(a,b)}|{dp_le(a,b)}|{dp_gt(a,b)}|{dp_ge(a,b)}\n")
}

[export]
def main() {
    let edges = fixed_array(0x0000000000000000ul,0x8000000000000000ul,0x3ff0000000000000ul,0xbff0000000000000ul,0x7ff0000000000000ul,0xfff0000000000000ul,0x7ff8123456789abcul,0xfff854321fedcba9ul,0x7ff0000000000001ul,0x0000000000000001ul,0x8000000000000001ul,0x0010000000000000ul,0x7feffffffffffffful,0xffeffffffffffffful,0x3ff0000000000001ul,0xbff0000000000001ul)
    for (a in edges) {
        for (b in edges) { exercise_dp(a,b); }
    }
}
