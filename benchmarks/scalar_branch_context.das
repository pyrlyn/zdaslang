options gen2
require daslib/fio

// Stock tier workload: dependent U32 recurrence, then a data-dependent branch.
// Keep the timed work as a whole loop, rather than a host FFI call per step.
[export, hint(noinline)]
def scalar_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        acc = (acc + uint(i)) * 1664525u + 1013904223u
    }
    return acc
}

[export, hint(noinline)]
def branch_loop(seed : uint; n : int) : uint {
    var acc = seed
    for (i in range(n)) {
        if (acc < 2147483648u) {
            acc = (acc + uint(i)) * 1664525u + 1013904223u
        } else {
            acc = (acc - uint(i)) * 22695477u + 1u
        }
    }
    return acc
}

[export, no_jit]
def run_benchmark(seed : uint; n : int) {
    for (r in range(8)) {
        let start_scalar = ref_time_ticks()
        let scalar = scalar_loop(seed + uint(r), n)
        let scalar_ns = get_time_nsec(start_scalar)
        print("ZDAS_BENCH|scalar|{r}|{scalar_ns}|{scalar}\n")
        let start_branch = ref_time_ticks()
        let branch = branch_loop(seed + uint(r), n)
        let branch_ns = get_time_nsec(start_branch)
        print("ZDAS_BENCH|branch|{r}|{branch_ns}|{branch}\n")
    }
}

[export, no_jit]
def main() {
    print("ZDAS_TIER|{is_jit_function(@@scalar_loop)}|{is_jit_function(@@branch_loop)}\n")
    print("ZDAS_CALLER_TIER|{is_jit_function(@@main)}|{is_jit_function(@@run_benchmark)}\n")
    run_benchmark(123456789u, 100000)
}
