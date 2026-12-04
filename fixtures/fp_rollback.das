options gen2
require daslib/fio
require daslib/math_bits
[export,hint(noinline)]
def dp_add(a,b : double) : double { return a+b; }
[export,hint(noinline)]
def fp_add(a,b : float) : float { return a+b; }
[export,hint(noinline)]
def exercise(a,b : double; x,y : float) {
    print("ROLLBACK|{double_bits_to_uint64(dp_add(a,b))}|{float_bits_to_uint(fp_add(x,y))}\n")
}
[export]
def main() {
    exercise(1.0lf,2.0lf,1.0,2.0)
    panic("intentional FP rollback")
}
