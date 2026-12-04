//! Isolated V5 record executor; not a stock heap, interpreter or JIT provider.
//! Every execution validates a private copy before opening a managed store.
const std = @import("std");
const bridge = @import("bridge_managed.zig");
const managed = @import("managed_store.zig");

extern fn zdas_fault_arm(bytes: usize) void;
extern fn zdas_fault_disarm() c_uint;
const Fault = union(enum) { none, after: u32, oom_at: u32 };
pub const Status = enum(u32) { ok = 0, refused = 1, oom = 2, injected = 3, internal = 4 };
pub const Outcome = struct {
    status: Status = .internal,
    value: u32 = 0,
    allocations: i64 = 0,
    frees: i64 = 0,
    finalizations: u64 = 0,
    live: i64 = 0,
    fault_hits: u32 = 0,
};
const State = struct {
    store: managed.Store,
    owners: [8]?managed.Handle = @splat(null),
    aliases: [16]?managed.Handle = @splat(null),
    scalars: [bridge.capacity]u32 = @splat(0),
    allocations_visited: u32 = 0,
    fault_hits: u32 = 0,

    fn cleanup(self: *State) !void {
        var failed = false;
        // Borrow closures must precede owner release, even on an injected
        // interruption between any two verified operations.
        var i = self.aliases.len;
        while (i != 0) {
            i -= 1;
            if (self.aliases[i] != null) self.store.closeBorrow(&self.aliases[i]) catch {
                failed = true;
            };
        }
        i = self.owners.len;
        while (i != 0) {
            i -= 1;
            if (self.owners[i] != null) self.store.release(&self.owners[i]) catch {
                failed = true;
            };
        }
        self.store.close() catch {
            failed = true;
        };
        if (failed) return error.CleanupFailed;
    }

    fn after(fault: Fault, n: u32) !void {
        if (fault == .after and fault.after == n) return error.Injected;
    }

    fn run(self: *State, raw: *const bridge.Raw, a: u32, b: u32, fault: Fault) !u32 {
        self.scalars[0] = a;
        self.scalars[1] = b;
        try after(fault, 0);
        for (raw.records[0..raw.count], 0..) |r, i| {
            switch (@as(bridge.Op, @fromBackingInt(r.opcode))) {
                .alloc => {
                    self.allocations_visited += 1;
                    if (fault == .oom_at and fault.oom_at == self.allocations_visited) {
                        // The exact package is built with leakcheck; 24-byte
                        // managed payload plus its 16-byte region tag. No
                        // allocation-capable work occurs in this window
                        // apart from the real rt_rc_try_alloc call.
                        zdas_fault_arm(managed.allocation_size + 16);
                        const allocation = self.store.allocate(self.scalars[r.lhs]);
                        const hits = zdas_fault_disarm();
                        self.fault_hits += hits;
                        if (allocation) |h| {
                            self.owners[r.dst] = h;
                            return error.FaultDidNotFail;
                        } else |err| {
                            if (err != error.AllocFailed or hits != 1) return error.FaultDidNotFail;
                            return error.AllocFailed;
                        }
                    } else self.owners[r.dst] = try self.store.allocate(self.scalars[r.lhs]);
                },
                .borrow => self.aliases[r.dst] = try self.store.borrow(self.owners[r.lhs].?),
                .load_owner => self.scalars[r.dst] = try self.store.read(self.owners[r.lhs].?),
                .load_alias => self.scalars[r.dst] = try self.store.readBorrow(self.aliases[r.lhs].?),
                .const_u32 => self.scalars[r.dst] = r.lhs,
                .add_wrap => self.scalars[r.dst] = self.scalars[r.lhs] +% self.scalars[r.rhs],
                .store => try self.store.write(self.owners[r.dst].?, self.scalars[r.lhs]),
                .end_borrow => try self.store.closeBorrow(&self.aliases[r.dst]),
                .drop => try self.store.release(&self.owners[r.dst]),
                .assert_null => if (self.owners[r.dst] != null) return error.NotNull,
                .ret => {
                    try after(fault, @intCast(i + 1));
                    return self.scalars[r.lhs];
                },
                else => return error.UnverifiedOpcode,
            }
            try after(fault, @intCast(i + 1));
        }
        return error.MissingReturn;
    }
};

pub fn execute(raw: *const bridge.Raw, expected_id: u64, a: u32, b: u32, fault: Fault) Outcome {
    const snapshot = raw.*;
    const proof = bridge.verify(&snapshot, expected_id) catch return .{ .status = .refused };
    if (fault == .after and fault.after > snapshot.count or
        fault == .oom_at and (fault.oom_at == 0 or fault.oom_at > proof.allocations)) return .{ .status = .refused };
    const before = managed.counters();
    const f = managed.finalizations();
    var state: State = .{ .store = managed.Store.init() catch return .{ .status = .internal } };
    const result = state.run(&snapshot, a, b, fault);
    const cleaned = state.cleanup();
    const end = managed.counters();
    var out: Outcome = .{
        .allocations = end.allocated - before.allocated,
        .frees = end.freed - before.freed,
        .finalizations = managed.finalizations() - f,
        .live = end.live - before.live,
        .fault_hits = state.fault_hits,
    };
    cleaned catch return out;
    if (out.live != 0 or out.allocations < 0 or out.allocations != out.frees or
        out.finalizations != @as(u64, @intCast(out.frees)) or before.pauses != end.pauses) return out;
    if (result) |value| {
        if (fault != .none or out.allocations != proof.allocations) return out;
        out.status = .ok;
        out.value = value;
    } else |err| {
        out.status = switch (err) {
            error.AllocFailed => .oom,
            error.Injected => .injected,
            else => .internal,
        };
    }
    return out;
}

fn expect(ok: bool) !void {
    if (!ok) return error.ProbeMismatch;
}
fn overlap() bridge.Raw {
    const records = [_]bridge.Record{
        bridge.rec(.alloc, 0, 0, 0), bridge.rec(.borrow, 0, 0, 0),
        bridge.rec(.alloc, 1, 1, 0), bridge.rec(.end_borrow, 0, 0, 0),
        bridge.rec(.drop, 1, 0, 0),  bridge.rec(.drop, 0, 0, 0),
        bridge.rec(.ret, 0, 0, 0),
    };
    var raw: bridge.Raw = .{ .count = records.len, .function_id = 99 };
    @memcpy(raw.records[0..records.len], &records);
    return raw;
}

fn interruptedPrefixes(raw: *const bridge.Raw, id: u64) !void {
    var expected: u64 = 0;
    var n: u32 = 0;
    while (n <= raw.count) : (n += 1) {
        if (n > 0 and raw.records[n - 1].opcode == @backingInt(bridge.Op.alloc)) expected += 1;
        const out = execute(raw, id, 2, 5, .{ .after = n });
        try expect(out.status == .injected and out.value == 0 and out.live == 0 and
            out.allocations == @as(i64, @intCast(expected)) and out.frees == out.allocations and
            out.finalizations == expected and out.fault_hits == 0);
    }
}

pub fn verifySynthetic() !void {
    const raw = bridge.fixture();
    const normal = execute(&raw, 42, 0xffffffff, 7, .none);
    try expect(normal.status == .ok and normal.value == 14 and normal.allocations == 2 and normal.frees == 2 and normal.finalizations == 2);
    // Each completed record, including before entry and after terminal
    // return. Check exactly the allocation prefix actually executed.
    try interruptedPrefixes(&raw, 42);
    const overlapping = overlap();
    try interruptedPrefixes(&overlapping, 99);
    const complete = execute(&overlapping, 99, 123, 456, .none);
    try expect(complete.status == .ok and complete.value == 123 and complete.allocations == 2 and complete.frees == 2);
    const oom1 = execute(&overlapping, 99, 123, 456, .{ .oom_at = 1 });
    try expect(oom1.status == .oom and oom1.fault_hits == 1 and oom1.allocations == 0 and oom1.frees == 0 and oom1.finalizations == 0);
    // At second allocation, owner0 and its alias are both live. Real
    // malloc refusal must close alias first and release owner0 exactly once.
    const oom2 = execute(&overlapping, 99, 123, 456, .{ .oom_at = 2 });
    try expect(oom2.status == .oom and oom2.fault_hits == 1 and oom2.allocations == 1 and oom2.frees == 1 and oom2.finalizations == 1 and oom2.live == 0);
    try expect(execute(&overlapping, 99, 1, 2, .none).status == .ok);
    var malformed = raw;
    malformed.records[6].opcode = 999;
    const refused = execute(&malformed, 42, 1, 2, .{ .oom_at = 1 });
    try expect(refused.status == .refused and refused.allocations == 0 and refused.fault_hits == 0);
    std.debug.print("V5 synthetic: {d} transition interruptions, real malloc NULL before first and with live owner+borrow, exact cleanup; invalid record refused (PASS)\n", .{raw.count + overlapping.count + 2});
}
