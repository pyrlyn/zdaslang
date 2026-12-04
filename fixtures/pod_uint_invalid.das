options gen2
options no_unused_function_arguments = false

// Rejection fixture: the declared scalar result must not accept a string.
[export]
def zdas_invalid_u32(a : uint) : uint {
    return "not a uint"
}
