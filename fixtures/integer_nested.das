options gen2
require daslib/fio

// V10: conditionals in arms, operands and conditions, and chains of early returns.
[export, hint(noinline)]
def nest_arm(a,b : int) : int { return a<b ? (a<0 ? a/b : b) : b; }
[export, hint(noinline)]
def nest_operand(a,b : int) : int { return (a<b ? a : b)*3+(b!=0 ? a%b : 7); }
[export, hint(noinline)]
def nest_condition(a,b : int) : int { return (a<0 ? 0-a : a)>(b<0 ? 100/b : b) ? a/(b-5) : b; }
[export, hint(noinline)]
def nest_early(a,b : int) : int {
    if (b==0) { return a; }
    if (a==b) { return 1; }
    return a/b+b%a;
}
[export, hint(noinline)]
def nest_chain(a,b : int) : int {
    if (a<0) {
        if (b<0) { return a/b; }
        return a%b;
    } elif (a==0) {
        return b/a;
    } else {
        return a<<b;
    }
}
[export, hint(noinline)]
def nest_uint(a,b : int) : int { return int((uint(a)<uint(b) ? uint(a) : uint(b))/(a!=0 ? 3u : uint(b))); }
[export, hint(noinline)]
def nest_deep(a,b : int) : int {
    return a < -30 ? 1 : a < -5 ? b/(a+7) : a<0 ? (b<0 ? (a==-1 ? b/a : 2) : 3) : a<5 ? (b<a ? 4 : b%a) : a>30 ? (b>0 ? a/b : 5) : 6;
}
[export, hint(noinline)]
def nest_guard(a,b : int) : int { return b!=0 ? (a!=0 ? b/a+a/b : 0-b) : a>>1; }

[export, hint(noinline)]
def report(name : string; a,b : int; value : int) {
    print("INTEGER_VALUE|{name}|{a}|{b}|{value}\n")
}
[export, hint(noinline)]
def exercise(a,b : int) {
    print("INTEGER_TIER|{is_jit_function(@@nest_arm)}|{is_jit_function(@@nest_operand)}|{is_jit_function(@@nest_condition)}|{is_jit_function(@@nest_early)}|{is_jit_function(@@nest_chain)}|{is_jit_function(@@nest_uint)}|{is_jit_function(@@nest_deep)}|{is_jit_function(@@nest_guard)}|{is_jit_function(@@main)}\n")
    try { report("nest_arm",a,b,nest_arm(a,b)); } recover { print("INTEGER_RAISED|nest_arm|{a}|{b}\n"); }
    try { report("nest_operand",a,b,nest_operand(a,b)); } recover { print("INTEGER_RAISED|nest_operand|{a}|{b}\n"); }
    try { report("nest_condition",a,b,nest_condition(a,b)); } recover { print("INTEGER_RAISED|nest_condition|{a}|{b}\n"); }
    try { report("nest_early",a,b,nest_early(a,b)); } recover { print("INTEGER_RAISED|nest_early|{a}|{b}\n"); }
    try { report("nest_chain",a,b,nest_chain(a,b)); } recover { print("INTEGER_RAISED|nest_chain|{a}|{b}\n"); }
    try { report("nest_uint",a,b,nest_uint(a,b)); } recover { print("INTEGER_RAISED|nest_uint|{a}|{b}\n"); }
    try { report("nest_deep",a,b,nest_deep(a,b)); } recover { print("INTEGER_RAISED|nest_deep|{a}|{b}\n"); }
    try { report("nest_guard",a,b,nest_guard(a,b)); } recover { print("INTEGER_RAISED|nest_guard|{a}|{b}\n"); }
}

[export]
def main() {
    exercise(-7,2)
    exercise(7,0)
    exercise(-2147483647-1,-1)
    exercise(0,5)
}
