options gen2
require daslib/fio

[export, hint(noinline)]
def signed_add(a,b : int) : int { return a+b; }
[export, hint(noinline)]
def signed_affine(a,b : int) : int { return (a+b)*(-3)-b; }
[export, hint(noinline)]
def signed_lt(a,b : int) : int { return a<b ? a+b*3 : (a-b)*5; }
[export, hint(noinline)]
def signed_le(a,b : int) : int { return a<=b ? a+b*3 : (a-b)*5; }
[export, hint(noinline)]
def signed_gt(a,b : int) : int { return (a+1)>b ? a+b*3 : (a-b)*5; }
[export, hint(noinline)]
def signed_ge(a,b : int) : int {
    if (a>=b) { return a+b*3; } else { return (a-b)*5; }
}
[export, hint(noinline)]
def signed_eq(a,b : int) : int { return a==b ? a+b*3 : (a-b)*5; }
[export, hint(noinline)]
def signed_ne(a,b : int) : int { return a!=b ? a+b*3 : (a-b)*5; }

[export, hint(noinline)]
def exercise_signed(a,b : int) {
    print("SIGNED_TIER|{is_jit_function(@@signed_add)}|{is_jit_function(@@signed_affine)}|{is_jit_function(@@signed_lt)}|{is_jit_function(@@signed_le)}|{is_jit_function(@@signed_gt)}|{is_jit_function(@@signed_ge)}|{is_jit_function(@@signed_eq)}|{is_jit_function(@@signed_ne)}|{is_jit_function(@@main)}\n")
    print("SIGNED_VALUE|{a}|{b}|{signed_add(a,b)}|{signed_affine(a,b)}|{signed_lt(a,b)}|{signed_le(a,b)}|{signed_gt(a,b)}|{signed_ge(a,b)}|{signed_eq(a,b)}|{signed_ne(a,b)}\n")
}

[export]
def main() {
    exercise_signed(2147483647,-1)
    exercise_signed(-2147483647-1,1)
    exercise_signed(-1,2147483647)
}
