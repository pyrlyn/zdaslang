options gen2

// Real pinned frontend fixture. Not run by the synthetic-only C bridge tests.
[export]
def zdas_add_u32(a, b : uint) : uint {
    return a + b
}

[export]
def zdas_affine_u32(a, b : uint) : uint {
    return (a + b) * 3u - b
}
