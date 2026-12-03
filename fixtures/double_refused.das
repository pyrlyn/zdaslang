options gen2
require daslib/fio
[export, hint(noinline)]
def dp_ok(a,b : double) : double { return a+b; }
[export, hint(noinline)]
def dp_div(a,b : double) : double { return a/b; }
[export, hint(noinline)]
def dp_convert(a,b : double) : double { return double(int(a))+b; }
[export, hint(noinline)]
def dp_effect(a,b : double) : double { print("NO"); return a+b; }
[export, hint(noinline)]
def dp_float(a,b : float) : float { return a+b; }
[export, hint(noinline)]
def dp_mixed(a : float,b : double) : double { return double(a)+b; }
[export, hint(noinline)]
def dp_nested(a,b : double) : double { return a<b ? (a>b ? a : b) : a; }
[export]
def main() {}
