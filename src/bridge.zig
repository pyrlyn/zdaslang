//! Validate and own the restricted, versioned C ABI snapshot before LLVM sees it.
const std = @import("std");
const c = @import("bridge_c");

pub const Type = enum { u32 };
pub const Op = enum { param, constant, add_wrap, sub_wrap, mul_wrap };
pub const Node = struct {
    op: Op,
    ty: Type,
    lhs: u32,
    rhs: u32,
    immediate: u32,
    line: u32,
    column: u32,
};
pub const Function = struct {
    id: u64,
    result: Type,
    parameters: []const Type,
    nodes: []const Node,
    return_node: u32,

    pub fn deinit(self: *Function, allocator: std.mem.Allocator) void {
        allocator.free(self.parameters);
        allocator.free(self.nodes);
        self.* = undefined;
    }
};

fn decodeType(tag: u32) !Type {
    return switch (tag) {
        c.ZDAS_TYPE_U32 => .u32,
        else => error.UnsupportedType,
    };
}

fn decodeNode(raw: c.zdas_expr_v1, index: usize, parameters: []const Type, previous: []const Node) !Node {
    const ty = try decodeType(raw.type_tag);
    const op: Op = switch (raw.op) {
        c.ZDAS_OP_PARAM => .param,
        c.ZDAS_OP_CONST_U32 => .constant,
        c.ZDAS_OP_ADD_WRAP => .add_wrap,
        c.ZDAS_OP_SUB_WRAP => .sub_wrap,
        c.ZDAS_OP_MUL_WRAP => .mul_wrap,
        else => return error.UnsupportedOperation,
    };
    switch (op) {
        .param => {
            if (raw.lhs >= parameters.len) return error.BadParameter;
            if (raw.rhs != 0 or raw.immediate != 0) return error.NonCanonicalNode;
            if (parameters[raw.lhs] != ty) return error.TypeMismatch;
        },
        .constant => {
            if (raw.lhs != 0 or raw.rhs != 0) return error.NonCanonicalNode;
            if (raw.immediate > std.math.maxInt(u32)) return error.ConstantOutOfRange;
        },
        .add_wrap, .sub_wrap, .mul_wrap => {
            if (raw.lhs >= index or raw.rhs >= index) return error.BadOperand;
            if (raw.immediate != 0) return error.NonCanonicalNode;
            if (previous[raw.lhs].ty != ty or previous[raw.rhs].ty != ty) return error.TypeMismatch;
        },
    }
    return .{
        .op = op,
        .ty = ty,
        .lhs = raw.lhs,
        .rhs = raw.rhs,
        .immediate = @intCast(raw.immediate),
        .line = raw.line,
        .column = raw.column,
    };
}

/// Borrowed arrays are read only during this call, then the result owns its data.
/// This checks decoded records, not pointer validity; the trusted producer must
/// keep pointers aligned, readable and stable for their declared ranges.
pub fn ingest(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    if (raw.abi_version != c.ZDAS_BRIDGE_V1) return error.UnsupportedVersion;
    if (raw.struct_size != @sizeOf(c.zdas_function_v1)) return error.InvalidHeaderSize;
    if (raw.flags != 0 or raw.reserved != 0) return error.UnsupportedFlags;
    if (raw.parameter_count > c.ZDAS_MAX_PARAMS_V1 or raw.node_count == 0 or raw.node_count > c.ZDAS_MAX_NODES_V1) return error.InvalidCount;
    if (raw.return_node >= raw.node_count) return error.BadReturn;
    if ((raw.parameter_count != 0 and raw.parameter_types == null) or raw.nodes == null) return error.NullArray;
    const result = try decodeType(raw.result_type);
    const parameters = try allocator.alloc(Type, raw.parameter_count);
    errdefer allocator.free(parameters);
    for (parameters, 0..) |*parameter, i| parameter.* = try decodeType(raw.parameter_types[i]);
    const nodes = try allocator.alloc(Node, raw.node_count);
    errdefer allocator.free(nodes);
    for (nodes, 0..) |*node, i| node.* = try decodeNode(raw.nodes[i], i, parameters, nodes[0..i]);
    if (nodes[raw.return_node].ty != result) return error.TypeMismatch;
    return .{
        .id = raw.function_id,
        .result = result,
        .parameters = parameters,
        .nodes = nodes,
        .return_node = raw.return_node,
    };
}

pub fn fixture(allocator: std.mem.Allocator, kind: u32) !Function {
    var raw: c.zdas_function_v1 = std.mem.zeroes(c.zdas_function_v1);
    if (c.zdas_fixture_v1(kind, &raw) != 0) return error.UnknownFixture;
    return ingest(allocator, &raw);
}

fn rawFixture() c.zdas_function_v1 {
    var raw: c.zdas_function_v1 = std.mem.zeroes(c.zdas_function_v1);
    std.debug.assert(c.zdas_fixture_v1(c.ZDAS_FIXTURE_ADD, &raw) == 0);
    return raw;
}

const testing = std.testing;

test "C producer has expected function and node ABI" {
    const raw = rawFixture();
    try testing.expectEqual(@as(u32, 1), raw.abi_version);
    try testing.expectEqual(@as(u32, @sizeOf(c.zdas_function_v1)), raw.struct_size);
    try testing.expectEqual(@as(usize, 32), @sizeOf(c.zdas_expr_v1));
    var fun = try fixture(testing.allocator, c.ZDAS_FIXTURE_AFFINE);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), fun.parameters.len);
    try testing.expectEqual(@as(usize, 6), fun.nodes.len);
    try testing.expectEqual(Op.constant, fun.nodes[3].op);
    try testing.expectEqual(@as(u32, 3), fun.nodes[3].immediate);
    try testing.expectEqual(Op.sub_wrap, fun.nodes[fun.return_node].op);
}

test "owned snapshot survives producer mutations" {
    var raw = rawFixture();
    var args = [_]u32{ c.ZDAS_TYPE_U32, c.ZDAS_TYPE_U32 };
    var borrowed: [3]c.zdas_expr_v1 = undefined;
    @memcpy(&borrowed, raw.nodes[0..3]);
    raw.parameter_types = &args;
    raw.nodes = &borrowed;
    var fun = try ingest(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    raw.function_id = 999;
    args[0] = 999;
    borrowed[2].op = 999;
    try testing.expectEqual(@as(u64, c.ZDAS_FIXTURE_ADD), fun.id);
    try testing.expectEqual(Type.u32, fun.parameters[0]);
    try testing.expectEqual(Op.add_wrap, fun.nodes[2].op);
}

test "fail closed on ABI version flags and header size" {
    var raw = rawFixture();
    raw.abi_version = 2;
    try testing.expectError(error.UnsupportedVersion, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.struct_size -= 1;
    try testing.expectError(error.InvalidHeaderSize, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.flags = 1;
    try testing.expectError(error.UnsupportedFlags, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.reserved = 1;
    try testing.expectError(error.UnsupportedFlags, ingest(testing.allocator, &raw));
}

test "bounds and null arrays rejected before arrays are read" {
    var raw = rawFixture();
    raw.node_count = c.ZDAS_MAX_NODES_V1 + 1;
    raw.nodes = null;
    try testing.expectError(error.InvalidCount, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.parameter_count = c.ZDAS_MAX_PARAMS_V1 + 1;
    raw.parameter_types = null;
    try testing.expectError(error.InvalidCount, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.node_count = 0;
    try testing.expectError(error.InvalidCount, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.return_node = raw.node_count;
    try testing.expectError(error.BadReturn, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.parameter_types = null;
    try testing.expectError(error.NullArray, ingest(testing.allocator, &raw));
    raw = rawFixture();
    raw.nodes = null;
    try testing.expectError(error.NullArray, ingest(testing.allocator, &raw));
}

test "unsupported result parameter and node types" {
    var raw = rawFixture();
    raw.result_type = 999;
    try testing.expectError(error.UnsupportedType, ingest(testing.allocator, &raw));
    raw = rawFixture();
    const args = [_]u32{ c.ZDAS_TYPE_U32, 999 };
    raw.parameter_types = &args;
    try testing.expectError(error.UnsupportedType, ingest(testing.allocator, &raw));
    raw = rawFixture();
    var nodes: [3]c.zdas_expr_v1 = undefined;
    @memcpy(&nodes, raw.nodes[0..3]);
    raw.nodes = &nodes;
    nodes[1].type_tag = 999;
    try testing.expectError(error.UnsupportedType, ingest(testing.allocator, &raw));
}

test "unsupported operation, malformed operands and constants rejected" {
    var raw = rawFixture();
    var nodes: [3]c.zdas_expr_v1 = undefined;
    @memcpy(&nodes, raw.nodes[0..3]);
    raw.nodes = &nodes;
    const good = nodes;
    nodes[2].op = 999;
    try testing.expectError(error.UnsupportedOperation, ingest(testing.allocator, &raw));
    nodes = good;
    nodes[2].lhs = 2;
    try testing.expectError(error.BadOperand, ingest(testing.allocator, &raw));
    nodes = good;
    nodes[2].rhs = 99;
    try testing.expectError(error.BadOperand, ingest(testing.allocator, &raw));
    nodes = good;
    nodes[0].lhs = 2;
    try testing.expectError(error.BadParameter, ingest(testing.allocator, &raw));
    nodes = good;
    nodes[0].rhs = 1;
    try testing.expectError(error.NonCanonicalNode, ingest(testing.allocator, &raw));
    nodes = good;
    nodes[2].immediate = 1;
    try testing.expectError(error.NonCanonicalNode, ingest(testing.allocator, &raw));
    nodes = good;
    nodes[0].op = c.ZDAS_OP_CONST_U32;
    nodes[0].immediate = @as(u64, std.math.maxInt(u32)) + 1;
    try testing.expectError(error.ConstantOutOfRange, ingest(testing.allocator, &raw));
}

test "zero parameter constant accepted without a parameter array" {
    var raw = rawFixture();
    const nodes = [_]c.zdas_expr_v1{.{
        .op = c.ZDAS_OP_CONST_U32,
        .type_tag = c.ZDAS_TYPE_U32,
        .lhs = 0,
        .rhs = 0,
        .line = 0,
        .column = 0,
        .immediate = 42,
    }};
    raw.parameter_count = 0;
    raw.parameter_types = null;
    raw.node_count = 1;
    raw.nodes = &nodes;
    raw.return_node = 0;
    var fun = try ingest(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), fun.parameters.len);
    try testing.expectEqual(@as(u32, 42), fun.nodes[0].immediate);
}
