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
def int_nested(a,b : int) : int { return a<b ? (a<0 ? a/b : b) : b; }
[export]
def int_call(a,b : int) : int { return int_ok(a,b)+1; }
[export]
def uint_pair(a,b : uint) : uint { return a/b; }
