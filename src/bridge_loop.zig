//! Bounded structured CFG V3. Public mixed integer ABI and loop state are
//! explicit; the existing expression body decoder validates the virtual U32
//! dataflow regions. General CFG and arbitrary signed operations are refused.
const std = @import("std");
const c = @import("bridge_c");
const bridge = @import("bridge.zig");

pub const Loop = struct {
    id: u64,
    body: bridge.Function,
    block_count: u32,

    pub fn deinit(self: *Loop, allocator: std.mem.Allocator) void {
        self.body.deinit(allocator);
        self.* = undefined;
    }
};

pub fn ingest(allocator: std.mem.Allocator, raw: *const c.zdas_loop_v3) !Loop {
    if (raw.abi_version != c.ZDAS_BRIDGE_V3) return error.UnsupportedVersion;
    if (raw.struct_size != @sizeOf(c.zdas_loop_v3)) return error.InvalidHeaderSize;
    if (raw.flags != 0 or raw.loop_kind != c.ZDAS_LOOP_RANGE_I32_ACC_U32) return error.UnsupportedLoop;
    if (raw.result_type != c.ZDAS_TYPE_U32 or raw.seed_type != c.ZDAS_TYPE_U32 or
        raw.bound_type != c.ZDAS_TYPE_I32 or raw.index_type != c.ZDAS_TYPE_I32 or
        raw.accumulator_type != c.ZDAS_TYPE_U32) return error.TypeMismatch;
    if (raw.function_id != raw.body.function_id) return error.InvalidFunctionIdentity;
    var body = try bridge.ingestVersioned(allocator, &raw.body);
    errdefer body.deinit(allocator);
    if (body.parameters.len != 2 or body.parameters[0] != .u32 or body.parameters[1] != .u32 or body.result != .u32) return error.UnsupportedSignature;
    const block_count: u32 = if (body.version == c.ZDAS_BRIDGE_V2) c.ZDAS_LOOP_BRANCH_BLOCKS else c.ZDAS_LOOP_SCALAR_BLOCKS;
    if (raw.block_count != block_count) return error.InvalidBlockCount;
    return .{ .id = raw.function_id, .body = body, .block_count = block_count };
}

const testing = std.testing;
fn fixtureRaw() c.zdas_loop_v3 {
    var body: c.zdas_function_v1 = std.mem.zeroes(c.zdas_function_v1);
    std.debug.assert(c.zdas_fixture_v1(c.ZDAS_FIXTURE_ADD, &body) == 0);
    return .{ .abi_version = c.ZDAS_BRIDGE_V3, .struct_size = @sizeOf(c.zdas_loop_v3), .loop_kind = c.ZDAS_LOOP_RANGE_I32_ACC_U32, .result_type = c.ZDAS_TYPE_U32, .seed_type = c.ZDAS_TYPE_U32, .bound_type = c.ZDAS_TYPE_I32, .index_type = c.ZDAS_TYPE_I32, .accumulator_type = c.ZDAS_TYPE_U32, .block_count = c.ZDAS_LOOP_SCALAR_BLOCKS, .flags = 0, .function_id = body.function_id, .body = body };
}

test "V3 signed public bound, canonical virtual U32 body and block count" {
    const raw = fixtureRaw();
    var loop = try ingest(testing.allocator, &raw);
    defer loop.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 4), loop.block_count);
    try testing.expectEqual(@as(usize, 2), loop.body.parameters.len);
    try testing.expectEqual(bridge.Type.u32, loop.body.parameters[1]);
}

test "V3 rejects unknown version, shape, flags and signed type mismatches" {
    var raw = fixtureRaw();
    raw.abi_version = 2;
    try testing.expectError(error.UnsupportedVersion, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.struct_size -= 1;
    try testing.expectError(error.InvalidHeaderSize, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.flags = 1;
    try testing.expectError(error.UnsupportedLoop, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.loop_kind = 99;
    try testing.expectError(error.UnsupportedLoop, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.bound_type = c.ZDAS_TYPE_U32;
    try testing.expectError(error.TypeMismatch, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.index_type = c.ZDAS_TYPE_U32;
    try testing.expectError(error.TypeMismatch, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.function_id += 1;
    try testing.expectError(error.InvalidFunctionIdentity, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    raw.block_count = c.ZDAS_LOOP_BRANCH_BLOCKS;
    try testing.expectError(error.InvalidBlockCount, ingest(testing.allocator, &raw));
}

test "V3 refuses unsupported body ABI and malformed operands" {
    var raw = fixtureRaw();
    const params = [_]u32{ c.ZDAS_TYPE_U32, c.ZDAS_TYPE_I32 };
    raw.body.parameter_types = &params;
    try testing.expectError(error.UnsupportedType, ingest(testing.allocator, &raw));
    raw = fixtureRaw();
    var nodes: [3]c.zdas_expr_v1 = undefined;
    @memcpy(&nodes, raw.body.nodes[0..3]);
    raw.body.nodes = &nodes;
    nodes[2].lhs = 2;
    try testing.expectError(error.BadOperand, ingest(testing.allocator, &raw));
}
