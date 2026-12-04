//! V5 allocation-free abstract-state verifier for managed records.
//! Independent of frontend, no runtime/collector link. Callers must verify once before
//! any execution; successful verification is not proof of source equivalence.
const std = @import("std");

pub const capacity = 32;
pub const Record = extern struct { opcode: u32 = 0, dst: u32 = 0, lhs: u32 = 0, rhs: u32 = 0 };
pub const Raw = extern struct {
    abi_version: u32 = 5,
    struct_size: u32 = @sizeOf(Raw),
    signature: u32 = 1,
    object_kind: u32 = 1,
    count: u32 = 0,
    flags: u32 = 0,
    function_id: u64 = 0,
    records: [capacity]Record = @splat(.{}),
};
comptime {
    if (@sizeOf(Record) != 16 or @offsetOf(Raw, "function_id") != 24 or @offsetOf(Raw, "records") != 32 or @sizeOf(Raw) != 544)
        @compileError("wrong managed V5 layout");
}
pub const Op = enum(u32) {
    alloc = 1,
    borrow = 2,
    load_owner = 3,
    load_alias = 4,
    const_u32 = 5,
    add_wrap = 6,
    store = 7,
    end_borrow = 8,
    drop = 9,
    assert_null = 10,
    ret = 11,
    _,
};
const State = enum { fresh, live, dead };
const Owner = struct { state: State = .fresh, aliases: u32 = 0 };
const Alias = struct { state: State = .fresh, owner: u32 = 0 };
pub const Summary = struct { allocations: u32 = 0, drops: u32 = 0, peak_live: u32 = 0 };
const Verifier = struct {
    owners: [8]Owner = @splat(.{}),
    aliases: [16]Alias = @splat(.{}),
    scalars: [capacity]bool = @splat(false),
    live: u32 = 0,
    summary: Summary = .{},
    fn owner(self: *Verifier, i: u32, expected: State) !*Owner {
        if (i >= self.owners.len) return error.BadIdentity;
        const result = &self.owners[i];
        if (result.state != expected) return error.OwnerState;
        return result;
    }
    fn alias(self: *Verifier, i: u32, expected: State) !*Alias {
        if (i >= self.aliases.len) return error.BadIdentity;
        const result = &self.aliases[i];
        if (result.state != expected) return error.AliasState;
        return result;
    }
    fn readScalar(self: *const Verifier, i: u32) !void {
        if (i >= self.scalars.len) return error.BadIdentity;
        if (!self.scalars[i]) return error.UndefinedScalar;
    }
    fn defineScalar(self: *Verifier, i: u32) !void {
        if (i >= self.scalars.len) return error.BadIdentity;
        if (self.scalars[i]) return error.DuplicateScalar;
        self.scalars[i] = true;
    }
};
fn zeroFields(operands: []const u32) !void {
    for (operands) |operand| if (operand != 0) return error.NoncanonicalOperand;
}

/// Validates the entire fixed-size snapshot with no allocator or side effects.
/// expected_function_id belongs to the surrounding trusted dispatch request,
/// not an assertion copied from the record itself. No speculative execution.
pub fn verify(raw: *const Raw, expected_function_id: u64) !Summary {
    if (raw.abi_version != 5 or raw.struct_size != @sizeOf(Raw)) return error.UnsupportedVersion;
    if (raw.signature != 1 or raw.object_kind != 1 or raw.flags != 0) return error.UnsupportedShape;
    if (expected_function_id == 0 or raw.function_id != expected_function_id) return error.BadIdentity;
    if (raw.count == 0 or raw.count > capacity) return error.RecordCount;
    for (raw.records[raw.count..]) |r| try zeroFields(&.{ r.opcode, r.dst, r.lhs, r.rhs });
    var v: Verifier = .{};
    v.scalars[0] = true;
    v.scalars[1] = true;
    for (raw.records[0..raw.count], 0..) |r, i| {
        switch (@as(Op, @fromBackingInt(@intCast(r.opcode)))) {
            .alloc => {
                try zeroFields(&.{r.rhs});
                try v.readScalar(r.lhs);
                (try v.owner(r.dst, .fresh)).state = .live;
                v.live += 1;
                v.summary.allocations += 1;
                v.summary.peak_live = @max(v.summary.peak_live, v.live);
            },
            .borrow => {
                try zeroFields(&.{r.rhs});
                const owner = try v.owner(r.lhs, .live);
                const alias = try v.alias(r.dst, .fresh);
                alias.* = .{ .state = .live, .owner = r.lhs };
                owner.aliases += 1;
            },
            .load_owner => {
                try zeroFields(&.{r.rhs});
                _ = try v.owner(r.lhs, .live);
                try v.defineScalar(r.dst);
            },
            .load_alias => {
                try zeroFields(&.{r.rhs});
                const alias = try v.alias(r.lhs, .live);
                _ = try v.owner(alias.owner, .live);
                try v.defineScalar(r.dst);
            },
            .const_u32 => {
                try zeroFields(&.{r.rhs});
                try v.defineScalar(r.dst);
            },
            .add_wrap => {
                try v.readScalar(r.lhs);
                try v.readScalar(r.rhs);
                try v.defineScalar(r.dst);
            },
            .store => {
                try zeroFields(&.{r.rhs});
                _ = try v.owner(r.dst, .live);
                try v.readScalar(r.lhs);
            },
            .end_borrow => {
                try zeroFields(&.{ r.lhs, r.rhs });
                const alias = try v.alias(r.dst, .live);
                const owner = try v.owner(alias.owner, .live);
                if (owner.aliases == 0) return error.AliasState;
                owner.aliases -= 1;
                alias.state = .dead;
            },
            .drop => {
                try zeroFields(&.{ r.lhs, r.rhs });
                const owner = try v.owner(r.dst, .live);
                if (owner.aliases != 0) return error.OutstandingBorrow;
                owner.state = .dead;
                v.live -= 1;
                v.summary.drops += 1;
            },
            .assert_null => {
                try zeroFields(&.{ r.lhs, r.rhs });
                _ = try v.owner(r.dst, .dead);
            },
            .ret => {
                try zeroFields(&.{ r.dst, r.rhs });
                try v.readScalar(r.lhs);
                if (i + 1 != raw.count) return error.EarlyReturn;
                if (v.live != 0) return error.LiveOwnership;
                for (v.aliases) |alias| if (alias.state == .live) return error.OutstandingBorrow;
                return v.summary;
            },
            else => return error.UnsupportedOpcode,
        }
    }
    return error.MissingReturn;
}

pub fn rec(op: Op, dst: u32, lhs: u32, rhs: u32) Record {
    return .{ .opcode = @backingInt(op), .dst = dst, .lhs = lhs, .rhs = rhs };
}
pub fn fixture() Raw {
    // Mirrors inventoried operations, not a translation of the actual AST.
    // Borrow is ended at the proven last read; scope cleanup after scalar read.
    const records = [_]Record{
        rec(.alloc, 0, 0, 0),
        rec(.borrow, 0, 0, 0),
        rec(.load_owner, 2, 0, 0),
        rec(.add_wrap, 3, 2, 1),
        rec(.store, 0, 3, 0),
        rec(.load_alias, 4, 0, 0),
        rec(.end_borrow, 0, 0, 0),
        rec(.drop, 0, 0, 0),
        rec(.assert_null, 0, 0, 0),
        rec(.alloc, 1, 1, 0),
        rec(.load_owner, 5, 1, 0),
        rec(.const_u32, 6, 1, 0),
        rec(.add_wrap, 7, 5, 6),
        rec(.store, 1, 7, 0),
        rec(.load_owner, 8, 1, 0),
        rec(.drop, 1, 0, 0),
        rec(.add_wrap, 9, 4, 8),
        rec(.ret, 0, 9, 0),
    };
    var raw: Raw = .{ .function_id = 42, .count = records.len };
    @memcpy(raw.records[0..records.len], &records);
    return raw;
}

const testing = std.testing;
test "synthetic inventoried owner and scope cleanup records validate with two balanced lifetimes" {
    const raw = fixture();
    try testing.expectEqualDeep(Summary{ .allocations = 2, .drops = 2, .peak_live = 1 }, try verify(&raw, 42));
}
test "header, identity, bounds, trailing and reserved fields fail closed" {
    var raw = fixture();
    raw.abi_version = 4;
    try testing.expectError(error.UnsupportedVersion, verify(&raw, 42));
    raw = fixture();
    raw.struct_size -= 1;
    try testing.expectError(error.UnsupportedVersion, verify(&raw, 42));
    raw = fixture();
    raw.object_kind = 2;
    try testing.expectError(error.UnsupportedShape, verify(&raw, 42));
    raw = fixture();
    raw.flags = 1;
    try testing.expectError(error.UnsupportedShape, verify(&raw, 42));
    raw = fixture();
    try testing.expectError(error.BadIdentity, verify(&raw, 43));
    raw = fixture();
    raw.count = capacity + 1;
    try testing.expectError(error.RecordCount, verify(&raw, 42));
    raw = fixture();
    raw.records[capacity - 1].rhs = 1;
    try testing.expectError(error.NoncanonicalOperand, verify(&raw, 42));
    raw = fixture();
    raw.records[0].rhs = 1;
    try testing.expectError(error.NoncanonicalOperand, verify(&raw, 42));
}
test "owner, alias and scalar identities reject duplicate, stale, undefined or escaped lifetimes" {
    var raw = fixture();
    raw.records[1].lhs = 7;
    try testing.expectError(error.OwnerState, verify(&raw, 42));
    raw = fixture();
    raw.records[1].dst = 99;
    try testing.expectError(error.BadIdentity, verify(&raw, 42));
    raw = fixture();
    raw.records[2] = rec(.borrow, 0, 0, 0);
    try testing.expectError(error.AliasState, verify(&raw, 42));
    raw = fixture();
    raw.records[8] = rec(.end_borrow, 0, 0, 0);
    try testing.expectError(error.AliasState, verify(&raw, 42));
    raw = fixture();
    raw.records[6] = rec(.drop, 0, 0, 0);
    try testing.expectError(error.OutstandingBorrow, verify(&raw, 42));
    raw = fixture();
    raw.records[8] = rec(.load_alias, 10, 0, 0);
    try testing.expectError(error.AliasState, verify(&raw, 42));
    raw = fixture();
    raw.records[8] = rec(.drop, 0, 0, 0);
    try testing.expectError(error.OwnerState, verify(&raw, 42));
    raw = fixture();
    raw.records[9] = rec(.alloc, 0, 1, 0);
    try testing.expectError(error.OwnerState, verify(&raw, 42));
    raw = fixture();
    raw.records[3].rhs = 31;
    try testing.expectError(error.UndefinedScalar, verify(&raw, 42));
    raw = fixture();
    raw.records[3].dst = 2;
    try testing.expectError(error.DuplicateScalar, verify(&raw, 42));
    raw = fixture();
    raw.records[15] = rec(.load_owner, 10, 1, 0);
    try testing.expectError(error.LiveOwnership, verify(&raw, 42));
    raw = fixture();
    raw.records[8] = rec(.assert_null, 1, 0, 0);
    try testing.expectError(error.OwnerState, verify(&raw, 42));
}
test "unsupported effects and invalid control flow never reach even a synthetic execution hook" {
    var invocations: u32 = 0;
    const fake = struct {
        fn run(raw: *const Raw, calls: *u32) !void {
            _ = try verify(raw, 42);
            calls.* += 1;
        }
    };
    for ([_]u32{ 0, 12, 13, 14, 15, 0xffffffff }) |unsupported| {
        var raw = fixture();
        raw.records[8].opcode = unsupported; // arbitrary field, call, branch, escape have no opcode
        try testing.expectError(error.UnsupportedOpcode, fake.run(&raw, &invocations));
    }
    var raw = fixture();
    raw.records[8] = rec(.ret, 0, 4, 0);
    try testing.expectError(error.EarlyReturn, fake.run(&raw, &invocations));
    raw = fixture();
    raw.records[raw.count - 1] = rec(.const_u32, 10, 42, 0);
    try testing.expectError(error.MissingReturn, fake.run(&raw, &invocations));
    try testing.expectEqual(@as(u32, 0), invocations);
    raw = fixture();
    try fake.run(&raw, &invocations);
    try testing.expectEqual(@as(u32, 1), invocations);
}
