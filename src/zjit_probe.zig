//! Standalone synthetic native-provider proof. Does not import LLVM.
const std = @import("std");
const c = @import("bridge_c");
const bridge = @import("bridge.zig");
const provider = @import("zjit_provider.zig");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    var add = try bridge.fixture(allocator, c.ZDAS_FIXTURE_ADD);
    defer add.deinit(allocator);
    var affine = try bridge.fixture(allocator, c.ZDAS_FIXTURE_AFFINE);
    defer affine.deinit(allocator);
    var unsupported = add;
    unsupported.parameters = &.{};
    if (provider.compilePair(allocator, &unsupported)) |unexpected| {
        unexpected.deinit();
        return error.UnexpectedNativeSignatureSupport;
    } else |err| {
        if (err != error.UnsupportedSignature) return err;
    }
    const add_code = try provider.compilePair(allocator, &add);
    defer add_code.deinit();
    const affine_code = try provider.compilePair(allocator, &affine);
    defer affine_code.deinit();
    const edges = [_]u32{ 0, 1, 2, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff };
    for (edges) |a| {
        for (edges) |b| {
            if (try add_code.eval(a, b) != (a +% b)) return error.NativeResultMismatch;
            if (try affine_code.eval(a, b) != (((a +% b) *% 3) -% b)) return error.NativeResultMismatch;
        }
    }
    std.debug.print("ZJIT native-only: 98 boundary comparisons, unsupported signature refused; code {d}/{d} bytes (PASS)\n", .{ add_code.code_bytes, affine_code.code_bytes });
}
