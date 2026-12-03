options gen2
options force_allocate_on_stack = false

struct ManagedCell {
    value : uint
}

[export]
def zdas_memory_checksum(a, b : uint) : uint {
    var owner = new ManagedCell(value = a)
    let alias = owner
    owner.value += b
    let first = alias.value
    unsafe {
        delete owner
    }
    return first
}
