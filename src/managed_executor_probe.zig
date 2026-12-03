//! Dedicated opt-in managed source proof. Never linked into normal JIT runner.
const std = @import("std");
const c = @import("bridge_c");
const bridge = @import("bridge_managed.zig");
const managed = @import("managed_store.zig");
const executor = @import("managed_executor.zig");

const CallbackState = struct { calls: u32 = 0, success: u32 = 0, oom: u32 = 0, allocs: i64 = 0, frees: i64 = 0, finalized: u64 = 0 };
fn consume(user: ?*anyopaque, raw: [*c]const c.zdas_managed_v5, id: u64, a: u32, b: u32, fault: u32, result: [*c]u32) callconv(.c) u32 {
    if (user == null or raw == null or result == null or fault > 1) return c.ZDAS_MANAGED_EXEC_INTERNAL;
    result.* = 0;
    const state: *CallbackState = @ptrCast(@alignCast(user.?));
    state.calls += 1;
    const snapshot: *const bridge.Raw = @ptrCast(raw);
    const out = executor.execute(snapshot, id, a, b, if (fault == 0) .none else .{ .oom_at = 1 });
    if (out.live != 0) return c.ZDAS_MANAGED_EXEC_INTERNAL;
    state.allocs += out.allocations;
    state.frees += out.frees;
    state.finalized += out.finalizations;
    if (fault == 0 and out.status == .ok and out.value == a +% b and out.allocations == 1 and out.frees == 1 and out.finalizations == 1 and out.fault_hits == 0) {
        state.success += 1;
        result.* = out.value;
        return c.ZDAS_MANAGED_EXEC_OK;
    }
    if (fault == 1 and out.status == .oom and out.value == 0 and out.allocations == 0 and out.frees == 0 and out.finalizations == 0 and out.fault_hits == 1) {
        state.oom += 1;
        return c.ZDAS_MANAGED_EXEC_OOM;
    }
    return c.ZDAS_MANAGED_EXEC_INTERNAL;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "synthetic")) {
        try executor.verifySynthetic();
        const end = managed.counters();
        if (end.live != 0 or end.allocated != end.freed or managed.finalizations() != @as(u64, @intCast(end.freed))) return error.Leak;
        return;
    }
    if (args.len != 4) return error.ExpectedModeRootScript;
    const persistent = std.mem.eql(u8, args[1], "persistent");
    const positive = persistent or std.mem.eql(u8, args[1], "linear");
    const refused = std.mem.eql(u8, args[1], "refused");
    const compile_error = std.mem.eql(u8, args[1], "compile-error");
    if (!positive and !refused and !compile_error) return error.UnknownMode;
    var state: CallbackState = .{};
    var summary: c.zdas_managed_exec_summary_v5 = std.mem.zeroes(c.zdas_managed_exec_summary_v5);
    var diag: [2048]u8 = @splat(0);
    const status = c.zdas_frontend_managed_execute_probe_v5(args[2].ptr, args[3].ptr, @intFromBool(persistent), consume, &state, &summary, &diag, diag.len);
    std.debug.print("V5 managed source {s}: status={d} {s}\n", .{ args[1], status, std.mem.sliceTo(&diag, 0) });
    const end = managed.counters();
    if (positive) {
        if (status != c.ZDAS_FRONTEND_OK or summary.stock_cases != 52 or summary.managed_cases != 52 or
            summary.stock_oom != 1 or summary.managed_oom != 1 or summary.returned_before_throw != 1 or summary.retry_cases != 1 or
            summary.stock_allocations != 52 or summary.stock_frees != 52 or summary.stock_requested != 208 or summary.stock_deleted != 208 or
            state.calls != 54 or state.success != 53 or state.oom != 1 or state.allocs != 53 or state.frees != 53 or state.finalized != 53 or
            end.live != 0 or end.allocated != 53 or end.freed != 53 or managed.finalizations() != 53) return error.SourceMismatch;
        std.debug.print("V5 {s}: 52 real stock/managed/independent results; stock alloc/free 52/52, heap bytes 208/208; managed 53/53/final53 including explicit fresh retry; real NULL caught after callback return, live=0 (PASS)\n", .{args[1]});
    } else {
        if (status != (if (refused) @as(c_int, c.ZDAS_FRONTEND_EXPORT_REFUSED) else @as(c_int, c.ZDAS_FRONTEND_COMPILE_FAILED)) or state.calls != 0 or end.allocated != 0 or end.live != 0) return error.RefusalMismatch;
        std.debug.print("V5 refused before any managed callback or allocation (PASS)\n", .{});
    }
}
