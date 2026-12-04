options gen2

[export, hint(noinline)]
def zdas_add_u32(a, b : uint) : uint {
    return a + b
}

[export, hint(noinline)]
def zdas_affine_u32(a, b : uint) : uint {
    return (a + b) * 3u - b
}

[export, hint(noinline)]
def zdas_runtime_branch(a, b : uint) : uint {
    return a < b ? a + b * 3u : (a - b) * 5u
}

// Valid pure source, not supported by V1/V2; must stay interpreted in hybrid.
[export, hint(noinline)]
def zdas_runtime_fallback(a, b : uint) : uint {
    return a ^ b
}

[export, hint(noinline)]
def zdas_runtime_caller(a, b : uint) : uint {
    return zdas_add_u32(a, b) + zdas_affine_u32(a, b) + zdas_runtime_branch(a, b) + zdas_runtime_fallback(a, b)
}
