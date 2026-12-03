//! Proof-only FFI bridge for the diagnostic harness. No managed executor.
const managed = @import("bridge_managed.zig");
export fn zdas_verify_managed_v5(raw: *const managed.Raw, expected_id: u64, counts: *[3]u32) callconv(.c) c_int {
    counts.* = @splat(0);
    const result = managed.verify(raw, expected_id) catch return 1;
    counts.* = .{ result.allocations, result.drops, result.peak_live };
    return 0;
}
