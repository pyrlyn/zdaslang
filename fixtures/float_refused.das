options gen2
require daslib/fio
[export, hint(noinline)]
def fp_ok(a,b : float) : float { return a+b; }
[export, hint(noinline)]
def fp_div(a,b : float) : float { return a/b; }
[export, hint(noinline)]
def fp_convert(a,b : float) : float { return float(int(a))+b; }
[export, hint(noinline)]
def fp_effect(a,b : float) : float { print("NO"); return a+b; }
[export, hint(noinline)]
def fp_double(a,b : double) : double { return a+b; }
[export, hint(noinline)]
def fp_mixed(a : float,b : double) : double { return double(a)+b; }
[export, hint(noinline)]
def fp_nested(a,b : float) : float { return a<b ? (a>b ? a : b) : a; }
[export]
def main() {}
