options gen2
// Force actual heap allocations for this stock-runtime semantics probe.
options force_allocate_on_stack = false

struct ZdasCell {
    value : uint
}

def inscope_value(b : uint) : uint {
    var inscope owned = new ZdasCell(value = b)
    owned.value += 1u
    return owned.value
}

[export]
def zdas_memory_checksum(a, b : uint) : uint {
    var ptr = new ZdasCell(value = a)
    let borrowed = ptr
    ptr.value += b
    // Aliases must observe the same live payload before explicit deletion.
    let first = borrowed.value
    unsafe {
        delete ptr
    }
    // Explicit delete clears the owning pointer; never read the old alias.
    if (ptr != null) {
        panic("delete did not null the pointer")
    }
    return first + inscope_value(b)
}
