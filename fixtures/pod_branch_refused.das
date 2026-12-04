options gen2

// Valid source, but V2 excludes nested conditions and may-raise operations.
[export]
def zdas_supported_before_refusal(a, b : uint) : uint {
    return a < b ? a + b : a - b
}

[export]
def zdas_nested_refusal(a, b : uint) : uint {
    return a < b ? (a == 0u ? b + 1u : a + b) : a - b
}

[export]
def zdas_effect_refusal(a, b : uint) : uint {
    return b == 0u ? a : a / b
}
