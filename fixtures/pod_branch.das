options gen2

// Real analyzed U32 predicates and tail-position branch expressions. Every
// branch uses distinct wrapping arithmetic; false-arm work is not hoisted.
[export]
def zdas_ult_u32(a, b : uint) : uint {
    return a < b ? a + b * 3u : (a - b) * 5u
}

[export]
def zdas_ule_u32(a, b : uint) : uint {
    if (a <= b) {
        return a + b * 3u
    } else {
        return (a - b) * 5u
    }
}

[export]
def zdas_ugt_u32(a, b : uint) : uint {
    return (a + 1u) > b ? a + b * 3u : (a - b) * 5u
}

[export]
def zdas_uge_u32(a, b : uint) : uint {
    return a >= b ? a + b * 3u : (a - b) * 5u
}

[export]
def zdas_eq_u32(a, b : uint) : uint {
    return a == b ? a + b * 3u : (a - b) * 5u
}

[export]
def zdas_ne_u32(a, b : uint) : uint {
    return a != b ? a + b * 3u : (a - b) * 5u
}
