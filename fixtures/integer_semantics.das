options gen2
require daslib/fio

[export, hint(noinline)]
def int_div(a,b : int) : int { return a/b; }
[export, hint(noinline)]
def int_mod(a,b : int) : int { return a%b; }
[export, hint(noinline)]
def int_order(a,b : int) : int { return (a/b)+(b%a); }
[export, hint(noinline)]
def int_lazy(a,b : int) : int { return b!=0 ? a/b : a; }
[export, hint(noinline)]
def int_arms(a,b : int) : int {
    if ((a/3)>(b%7)) { return a%(b+1); } else { return b/(a-5); }
}
[export, hint(noinline)]
def int_const(a,b : int) : int { return a/(-3)+b%5; }
[export, hint(noinline)]
def uint_div(a,b : int) : int { return int(uint(a)/uint(b)); }
[export, hint(noinline)]
def uint_mod(a,b : int) : int { return int(uint(a)%uint(b)); }

[export, hint(noinline)]
def int_shl(a,b : int) : int { return a<<b; }
[export, hint(noinline)]
def int_shr(a,b : int) : int { return a>>b; }
[export, hint(noinline)]
def int_shift_mix(a,b : int) : int { return ((a<<b)>>(b+1))*3-a; }
[export, hint(noinline)]
def uint_shl(a,b : int) : int { return int(uint(a)<<uint(b)); }
[export, hint(noinline)]
def uint_shr(a,b : int) : int { return int(uint(a)>>uint(b)); }
[export, hint(noinline)]
def uint_sum(a,b : int) : int { return int(uint(a)+uint(b)*4000000000u); }
[export, hint(noinline)]
def uint_less(a,b : int) : int { return uint(a)<uint(b) ? a-1 : b>>1; }
// A constant count above 31 is masked as well: b<<35 is b<<3.
[export, hint(noinline)]
def uint_const(a,b : int) : int { return int(uint(a)*3u/7u)+(b<<35); }

[export, hint(noinline)]
def report(name : string; a,b : int; value : int) {
    print("INTEGER_VALUE|{name}|{a}|{b}|{value}\n")
}
[export, hint(noinline)]
def exercise_division(a,b : int) {
    print("INTEGER_TIER|{is_jit_function(@@int_div)}|{is_jit_function(@@int_mod)}|{is_jit_function(@@int_order)}|{is_jit_function(@@int_lazy)}|{is_jit_function(@@int_arms)}|{is_jit_function(@@uint_div)}|{is_jit_function(@@uint_mod)}|{is_jit_function(@@int_shr)}|{is_jit_function(@@main)}\n")
    try { report("int_div",a,b,int_div(a,b)); } recover { print("INTEGER_RAISED|int_div|{a}|{b}\n"); }
    try { report("int_mod",a,b,int_mod(a,b)); } recover { print("INTEGER_RAISED|int_mod|{a}|{b}\n"); }
    try { report("int_order",a,b,int_order(a,b)); } recover { print("INTEGER_RAISED|int_order|{a}|{b}\n"); }
    try { report("int_lazy",a,b,int_lazy(a,b)); } recover { print("INTEGER_RAISED|int_lazy|{a}|{b}\n"); }
    try { report("int_arms",a,b,int_arms(a,b)); } recover { print("INTEGER_RAISED|int_arms|{a}|{b}\n"); }
    try { report("uint_div",a,b,uint_div(a,b)); } recover { print("INTEGER_RAISED|uint_div|{a}|{b}\n"); }
    try { report("uint_mod",a,b,uint_mod(a,b)); } recover { print("INTEGER_RAISED|uint_mod|{a}|{b}\n"); }
    report("int_shr",a,b,int_shr(a,b))
}

[export]
def main() {
    exercise_division(-7,2)
    exercise_division(7,0)
    exercise_division(-2147483647-1,-1)
    exercise_division(0,5)
}
