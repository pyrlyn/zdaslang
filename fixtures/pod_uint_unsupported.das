options gen2

// Valid source, deliberately outside V1: division may raise and is not lowered.
[export]
def zdas_unsupported_u32(a, b : uint) : uint {
    return a / b
}
