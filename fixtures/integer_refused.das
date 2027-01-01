options gen2
require daslib/fio

[export, hint(noinline)]
def int_ok(a,b : int) : int { return a/b; }
[export]
def int_and(a,b : int) : int { return a&b; }
[export]
def int_rotate(a,b : int) : int { return a<<<b; }
[export]
def int_narrow(a,b : int) : int { return int(int8(a))+b; }
[export]
def int_wide(a,b : int) : int { return int(int64(a)/int64(b)); }
[export]
def int_float(a,b : int) : int { return int(float(a))+b; }
[export]
def int_effect(a,b : int) : int { print("must not execute\n"); return a/b; }
[export]
def int_and_then(a,b : int) : int { return (a<b && b!=0) ? a/b : b; }
[export]
def int_local(a,b : int) : int { let c=a/b; return c<0 ? b : c; }
[export]
def int_loop(a,b : int) : int {
    while (a<b) { return a/b; }
    return b;
}
[export]
def int_after(a,b : int) : int {
    if (a<b) { if (b!=0) { return a/b; } }
    return b;
}
[export]
def int_call(a,b : int) : int { return int_ok(a,b)+1; }
[export]
def uint_pair(a,b : uint) : uint { return a/b; }
