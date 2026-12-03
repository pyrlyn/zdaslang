options gen2

// Proposed rejection fixture: the declared scalar result must not accept a string.
[export]
def zdas_invalid_u32(a : uint) : uint {
    return "not a uint"
}
