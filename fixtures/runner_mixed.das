options gen2
require daslib/fio

[export, hint(noinline)]
def sum_pair(a, b : uint) : uint {
    return a + b
}

[export, hint(noinline)]
def choose_pair(a, b : uint) : uint {
    return a < b ? a + b * 3u : (a - b) * 5u
}

[export, hint(noinline)]
def roll_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = (acc + uint(i)) * 3u + 1u
    }
    return acc
}

[export, hint(noinline)]
def xor_pair(a, b : uint) : uint {
    return a ^ b
}

[export, hint(noinline)]
def offset_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(1,n)) {
        acc = acc + uint(i)
    }
    return acc
}

[export, hint(noinline)]
def effect_pair(a, b : uint) : uint {
    print("must not run during export preflight\n")
    return a + b
}

[export, hint(noinline)]
def exercise(a, b : uint; n : int) {
    print("RUN_TIER|{is_jit_function(@@sum_pair)}|{is_jit_function(@@choose_pair)}|{is_jit_function(@@roll_loop)}|{is_jit_function(@@xor_pair)}|{is_jit_function(@@offset_loop)}|{is_jit_function(@@main)}\n")
    print("RUN_VALUE|{sum_pair(a,b)}|{choose_pair(a,b)}|{roll_loop(a,n)}|{xor_pair(a,b)}|{offset_loop(a,n)}\n")
}

[export]
def main() {
    exercise(7u,3u,4)
}
