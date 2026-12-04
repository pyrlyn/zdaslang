options gen2

// Stock tier workload: dependent U32 recurrence, then a data-dependent branch.
// Keep the timed work as a whole loop, rather than a host FFI call per step.
[export, hint(noinline)]
def scalar_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = (acc + uint(i)) * 1664525u + 1013904223u
    }
    return acc
}

[export, hint(noinline)]
def branch_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        if (acc < 2147483648u) {
            acc = (acc + uint(i)) * 1664525u + 1013904223u
        } else {
            acc = (acc - uint(i)) * 22695477u + 1u
        }
    }
    return acc
}
