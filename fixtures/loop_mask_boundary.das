options gen2

// Deliberately overflow wide residues, including both computed U32 operands
// of the branch comparison. Not a benchmark; independent oracle in loop_probe.
[export]
def scalar_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = (acc - 4294967295u) * 4294967291u + uint(i)
    }
    return acc
}

[export]
def branch_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        if ((acc * 4294967291u + uint(i)) < (uint(i) - 2147483648u)) {
            acc = (acc - uint(i)) * 22695477u + 1u
        } else {
            acc = (acc + uint(i)) * 1664525u + 1013904223u
        }
    }
    return acc
}
