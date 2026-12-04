options gen2

[export, hint(noinline)]
def supported_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = acc + uint(i)
    }
    return acc
}

[export]
def unsigned_bound(seed : uint; n : uint) : uint {
    var acc = seed
    for (i in urange(n)) {
        acc = acc + i
    }
    return acc
}

[export]
def nonzero_range(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(1, n)) {
        acc = acc + uint(i)
    }
    return acc
}

[export]
def arbitrary_signed_cast(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = acc + uint(i) + uint(n)
    }
    return acc
}

[export]
def other_local(seed : uint; n : int) : uint {
    var acc = seed
    var other = 3u
    for (i in range(n)) {
        other = other + uint(i)
        acc = acc + other
    }
    return acc
}

[export]
def effect_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = acc / (uint(i) + 1u)
    }
    return acc
}
