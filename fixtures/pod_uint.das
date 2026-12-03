options gen2

// Proposed first real frontend fixture. Not run by the synthetic C bridge tests.
[export]
def zdas_add_u32(a, b : uint) : uint {
    return a + b
}

[export]
def zdas_affine_u32(a, b : uint) : uint {
    return (a + b) * 3u - b
}
