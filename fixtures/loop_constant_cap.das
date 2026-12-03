options gen2

// Five distinct additional U32 literals: bounded preheader policy must
// preserve observation-only placement byte-for-byte; independent oracle.
[export]
def scalar_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = (((acc * 123456789u + 987654321u) * 3123456789u + 3987654321u) * 2654435761u) + uint(i)
    }
    return acc
}

[export]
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
