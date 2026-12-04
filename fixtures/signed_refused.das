options gen2
require daslib/fio
[export]
def signed_ok(a,b : int) : int { return a+b; }
[export]
def signed_div(a,b : int) : int { return a/b; }
[export]
def signed_mod(a,b : int) : int { return a%b; }
[export]
def signed_shift(a,b : int) : int { return a<<b; }
[export]
def signed_cast(a,b : int) : int { return int(uint(a)+uint(b)); }
[export]
def signed_effect(a,b : int) : int { print("must not execute\n"); return a+b; }
[export]
def signed_nested(a,b : int) : int { return a<b ? (a<0 ? a:b) : b; }
