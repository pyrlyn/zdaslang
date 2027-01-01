//! Validate and own V9 and V10 records: I32(I32,I32) with raising division and modulo, masked
//! shifts and I32/U32 casts. V10 also nests conditionals. Separate from bridge.zig, whose decoders keep rejecting these operations.
const std = @import("std");
const c = @import("bridge_c");

pub const Type = enum { i32, u32, boolean };
/// Comparisons, `div`, `mod` and `shr` follow the type of their operands.
pub const Op = enum {
    param,
    constant,
    add,
    sub,
    mul,
    div,
    mod,
    shl,
    shr,
    cast,
    lt,
    le,
    gt,
    ge,
    eq,
    ne,
    @"if",

    pub fn isComparison(self: Op) bool {
        return switch (self) {
            .lt, .le, .gt, .ge, .eq, .ne => true,
            else => false,
        };
    }
};
pub const Node = struct {
    op: Op,
    ty: Type,
    lhs: u32,
    rhs: u32,
    immediate: u32,
    line: u32,
    column: u32,
};
pub const Raise = enum(u32) {
    div_zero = c.ZDAS_RAISE_DIV_ZERO,
    div_overflow = c.ZDAS_RAISE_DIV_OVERFLOW,
    mod_zero = c.ZDAS_RAISE_MOD_ZERO,

    /// The high half of the packed native result when node `node` raises.
    pub fn status(self: Raise, node: usize) u32 {
        return @as(u32, @intCast(node)) << c.ZDAS_RAISE_NODE_SHIFT | @backingInt(self);
    }
};
pub const Outcome = union(enum) {
    value: i32,
    raised: struct { kind: Raise, node: u32 },
};

pub const Function = struct {
    id: u64,
    nodes: []const Node,
    return_node: u32,
    /// V10: one expression tree in canonical postorder, with conditionals at any depth.
    nested: bool = false,

    pub fn deinit(self: *Function, allocator: std.mem.Allocator) void {
        allocator.free(self.nodes);
        self.* = undefined;
    }

    /// Decode a packed native result. A status that no node of this function can produce is an
    /// error, not an outcome.
    pub fn unpack(self: *const Function, bits: u64) !Outcome {
        const status: u32 = @intCast(bits >> 32);
        const low: u32 = @truncate(bits);
        if (status == c.ZDAS_RAISE_NONE) return .{ .value = @bitCast(low) };
        const kind: Raise = switch (status & ((1 << c.ZDAS_RAISE_NODE_SHIFT) - 1)) {
            c.ZDAS_RAISE_DIV_ZERO => .div_zero,
            c.ZDAS_RAISE_DIV_OVERFLOW => .div_overflow,
            c.ZDAS_RAISE_MOD_ZERO => .mod_zero,
            else => return error.InvalidRaiseStatus,
        };
        const index = status >> c.ZDAS_RAISE_NODE_SHIFT;
        if (low != 0 or index >= self.nodes.len) return error.InvalidRaiseStatus;
        const node = self.nodes[index];
        const possible = switch (kind) {
            .div_zero => node.op == .div,
            .div_overflow => node.op == .div and node.ty == .i32,
            .mod_zero => node.op == .mod,
        };
        if (!possible) return error.InvalidRaiseStatus;
        return .{ .raised = .{ .kind = kind, .node = index } };
    }
};

fn decodeNode(raw: c.zdas_expr_v1, index: usize, previous: []const Node, nested: bool) !Node {
    const ty: Type = switch (raw.type_tag) {
        c.ZDAS_TYPE_I32 => .i32,
        c.ZDAS_TYPE_U32 => .u32,
        c.ZDAS_TYPE_BOOL => .boolean,
        else => return error.UnsupportedType,
    };
    // Comparison tags name the signedness, so the operand type is checked against the tag.
    var operand: ?Type = null;
    const op: Op = switch (raw.op) {
        c.ZDAS_OP_PARAM => .param,
        c.ZDAS_OP_CONST_I32 => if (ty == .i32) .constant else return error.TypeMismatch,
        c.ZDAS_OP_CONST_U32 => if (ty == .u32) .constant else return error.TypeMismatch,
        c.ZDAS_OP_ADD_WRAP => .add,
        c.ZDAS_OP_SUB_WRAP => .sub,
        c.ZDAS_OP_MUL_WRAP => .mul,
        c.ZDAS_OP_DIV => .div,
        c.ZDAS_OP_MOD => .mod,
        c.ZDAS_OP_SHL => .shl,
        c.ZDAS_OP_SHR => .shr,
        c.ZDAS_OP_CAST => .cast,
        c.ZDAS_OP_CMP_SLT, c.ZDAS_OP_CMP_SLE, c.ZDAS_OP_CMP_SGT, c.ZDAS_OP_CMP_SGE => blk: {
            operand = .i32;
            break :blk switch (raw.op) {
                c.ZDAS_OP_CMP_SLT => .lt,
                c.ZDAS_OP_CMP_SLE => .le,
                c.ZDAS_OP_CMP_SGT => .gt,
                else => .ge,
            };
        },
        c.ZDAS_OP_CMP_ULT, c.ZDAS_OP_CMP_ULE, c.ZDAS_OP_CMP_UGT, c.ZDAS_OP_CMP_UGE => blk: {
            operand = .u32;
            break :blk switch (raw.op) {
                c.ZDAS_OP_CMP_ULT => .lt,
                c.ZDAS_OP_CMP_ULE => .le,
                c.ZDAS_OP_CMP_UGT => .gt,
                else => .ge,
            };
        },
        c.ZDAS_OP_CMP_EQ => .eq,
        c.ZDAS_OP_CMP_NE => .ne,
        c.ZDAS_OP_IF_I32 => if (ty == .i32) .@"if" else return error.TypeMismatch,
        c.ZDAS_OP_IF_U32 => if (!nested) return error.UnsupportedOperation else if (ty == .u32) .@"if" else return error.TypeMismatch,
        else => return error.UnsupportedOperation,
    };
    switch (op) {
        .param => {
            if (raw.lhs >= 2) return error.BadParameter;
            if (raw.rhs != 0 or raw.immediate != 0) return error.NonCanonicalNode;
            if (ty != .i32) return error.TypeMismatch;
        },
        .constant => {
            if (raw.lhs != 0 or raw.rhs != 0) return error.NonCanonicalNode;
            if (raw.immediate > std.math.maxInt(u32)) return error.ConstantOutOfRange;
        },
        .add, .sub, .mul, .div, .mod, .shl, .shr => {
            if (raw.lhs >= index or raw.rhs >= index) return error.BadOperand;
            if (raw.immediate != 0) return error.NonCanonicalNode;
            if (ty == .boolean or previous[raw.lhs].ty != ty or previous[raw.rhs].ty != ty) return error.TypeMismatch;
        },
        .cast => {
            if (raw.lhs >= index) return error.BadOperand;
            if (raw.rhs != 0 or raw.immediate != 0) return error.NonCanonicalNode;
            const from = previous[raw.lhs].ty;
            if (ty == .boolean or from == .boolean or from == ty) return error.TypeMismatch;
        },
        .lt, .le, .gt, .ge, .eq, .ne => {
            if (raw.lhs >= index or raw.rhs >= index) return error.BadOperand;
            if (raw.immediate != 0) return error.NonCanonicalNode;
            const left = previous[raw.lhs].ty;
            if (ty != .boolean or left == .boolean or previous[raw.rhs].ty != left) return error.TypeMismatch;
            if (operand) |expected| if (left != expected) return error.TypeMismatch;
        },
        .@"if" => {
            if (raw.lhs >= index or raw.rhs >= index or raw.immediate >= index) return error.BadOperand;
            if (previous[raw.lhs].ty != .boolean or previous[raw.rhs].ty != ty or
                previous[@intCast(raw.immediate)].ty != ty) return error.TypeMismatch;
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

fn checkRegion(nodes: []const Node, start: u32, end: u32, comparison: bool) !void {
    if (start > end) return error.InvalidRegion;
    for (nodes[start .. end + 1], start..) |node, i| {
        if (node.op == .@"if") return error.InvalidRegion;
        if (node.op.isComparison() != (comparison and i == end)) return error.InvalidRegion;
        switch (node.op) {
            .param, .constant => {},
            .cast => if (node.lhs < start) return error.CrossRegionOperand,
            else => if (node.lhs < start or node.rhs < start) return error.CrossRegionOperand,
        }
    }
}

/// The record must be one tree in canonical postorder. `firsts[i]` is the first node of the subtree
/// that ends at node `i`; a node's operands are the subtrees directly before it, without gaps.
fn checkTree(allocator: std.mem.Allocator, nodes: []const Node) !void {
    const firsts = try allocator.alloc(u32, nodes.len);
    defer allocator.free(firsts);
    for (nodes, firsts, 0..) |node, *first, i| {
        var next: u32 = @intCast(i);
        const operands: []const u32 = switch (node.op) {
            .param, .constant => &.{},
            .cast => &.{node.lhs},
            .@"if" => &.{ node.immediate, node.rhs, node.lhs },
            else => &.{ node.rhs, node.lhs },
        };
        for (operands) |operand| {
            if (next == 0 or operand != next - 1) return error.NonCanonicalOrder;
            next = firsts[operand];
        }
        first.* = next;
    }
    if (firsts[nodes.len - 1] != 0) return error.NonCanonicalOrder;
}

/// Same ownership and pointer contract as `bridge.ingest`.
pub fn ingest(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    const nested = raw.abi_version == c.ZDAS_BRIDGE_V10;
    if (!nested and raw.abi_version != c.ZDAS_BRIDGE_V9) return error.UnsupportedVersion;
    if (raw.struct_size != @sizeOf(c.zdas_function_v1)) return error.InvalidHeaderSize;
    if (raw.flags != 0 or raw.reserved != 0) return error.UnsupportedFlags;
    if (raw.node_count == 0 or raw.node_count > c.ZDAS_MAX_NODES_V1) return error.InvalidCount;
    if (raw.parameter_types == null or raw.nodes == null) return error.NullArray;
    if (raw.parameter_count != 2 or raw.result_type != c.ZDAS_TYPE_I32 or
        raw.parameter_types[0] != c.ZDAS_TYPE_I32 or raw.parameter_types[1] != c.ZDAS_TYPE_I32) return error.InvalidIntegerSignature;
    if (raw.return_node != raw.node_count - 1) return error.BadReturn;
    const nodes = try allocator.alloc(Node, raw.node_count);
    errdefer allocator.free(nodes);
    for (nodes, 0..) |*node, i| node.* = try decodeNode(raw.nodes[i], i, nodes[0..i], nested);
    const root = nodes[raw.return_node];
    if (root.ty != .i32) return error.TypeMismatch;
    if (nested) {
        try checkTree(allocator, nodes);
    } else if (root.op == .@"if") {
        if (root.lhs >= root.rhs or root.rhs >= root.immediate or root.immediate + 1 != raw.return_node) return error.InvalidRegion;
        try checkRegion(nodes, 0, root.lhs, true);
        try checkRegion(nodes, root.lhs + 1, root.rhs, false);
        try checkRegion(nodes, root.rhs + 1, root.immediate, false);
    } else try checkRegion(nodes, 0, raw.return_node, false);
    return .{ .id = raw.function_id, .nodes = nodes, .return_node = raw.return_node, .nested = nested };
}

const testing = std.testing;

fn record(op: u32, ty: u32, lhs: u32, rhs: u32, immediate: u64) c.zdas_expr_v1 {
    return .{ .op = op, .type_tag = ty, .lhs = lhs, .rhs = rhs, .immediate = immediate, .line = 0, .column = 0 };
}
const i32_args = [_]u32{ c.ZDAS_TYPE_I32, c.ZDAS_TYPE_I32 };
fn header(nodes: []const c.zdas_expr_v1) c.zdas_function_v1 {
    return .{
        .abi_version = c.ZDAS_BRIDGE_V9,
        .struct_size = @sizeOf(c.zdas_function_v1),
        .result_type = c.ZDAS_TYPE_I32,
        .parameter_count = 2,
        .node_count = @intCast(nodes.len),
        .return_node = @intCast(nodes.len - 1),
        .flags = 0,
        .reserved = 0,
        .function_id = 9,
        .parameter_types = &i32_args,
        .nodes = nodes.ptr,
    };
}
fn expectRefused(expected: anyerror, nodes: []const c.zdas_expr_v1) !void {
    const raw = header(nodes);
    try testing.expectError(expected, ingest(testing.allocator, &raw));
}

/// int(uint(a) / uint(b)) % b
const mixed = [_]c.zdas_expr_v1{
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
    record(c.ZDAS_OP_CAST, c.ZDAS_TYPE_U32, 0, 0, 0),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
    record(c.ZDAS_OP_CAST, c.ZDAS_TYPE_U32, 2, 0, 0),
    record(c.ZDAS_OP_DIV, c.ZDAS_TYPE_U32, 1, 3, 0),
    record(c.ZDAS_OP_CAST, c.ZDAS_TYPE_I32, 4, 0, 0),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
    record(c.ZDAS_OP_MOD, c.ZDAS_TYPE_I32, 5, 6, 0),
};

test "V9 mixed signed and unsigned body is owned and version isolated" {
    var raw = header(&mixed);
    var fun = try ingest(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, mixed.len), fun.nodes.len);
    try testing.expectEqual(Op.div, fun.nodes[4].op);
    try testing.expectEqual(Type.u32, fun.nodes[4].ty);
    try testing.expectEqual(Op.mod, fun.nodes[7].op);
    raw.abi_version = c.ZDAS_BRIDGE_V6;
    try testing.expectError(error.UnsupportedVersion, ingest(testing.allocator, &raw));
    const bridge = @import("bridge.zig");
    try testing.expectError(error.UnsupportedType, bridge.ingestSigned(testing.allocator, &raw));
    raw.abi_version = c.ZDAS_BRIDGE_V9;
    try testing.expectError(error.UnsupportedVersion, bridge.ingestSigned(testing.allocator, &raw));
    raw.result_type = c.ZDAS_TYPE_U32;
    try testing.expectError(error.InvalidIntegerSignature, ingest(testing.allocator, &raw));
}

test "V9 refuses mistyped operands, casts and constants" {
    var nodes = mixed;
    nodes[4].rhs = 2; // uint / int
    try expectRefused(error.TypeMismatch, &nodes);
    nodes = mixed;
    nodes[3].type_tag = c.ZDAS_TYPE_I32; // cast to the same type
    try expectRefused(error.TypeMismatch, &nodes);
    nodes = mixed;
    nodes[3].rhs = 1;
    try expectRefused(error.NonCanonicalNode, &nodes);
    nodes = mixed;
    nodes[3].lhs = 3;
    try expectRefused(error.BadOperand, &nodes);
    nodes = mixed;
    nodes[7].op = c.ZDAS_OP_FADD;
    try expectRefused(error.UnsupportedOperation, &nodes);
    nodes = mixed;
    nodes[6] = record(c.ZDAS_OP_CONST_U32, c.ZDAS_TYPE_I32, 0, 0, 1);
    try expectRefused(error.TypeMismatch, &nodes);
    nodes[6] = record(c.ZDAS_OP_CONST_I32, c.ZDAS_TYPE_I32, 0, 0, 1 << 32);
    try expectRefused(error.ConstantOutOfRange, &nodes);
    try expectRefused(error.TypeMismatch, mixed[0..5]); // U32 result
}

test "V9 conditional keeps comparison signedness and three regions" {
    const good = [_]c.zdas_expr_v1{
        record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
        record(c.ZDAS_OP_CONST_I32, c.ZDAS_TYPE_I32, 0, 0, 0xfffffffd),
        record(c.ZDAS_OP_CMP_SLT, c.ZDAS_TYPE_BOOL, 0, 1, 0),
        record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
        record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
        record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
        record(c.ZDAS_OP_SHR, c.ZDAS_TYPE_I32, 4, 5, 0),
        record(c.ZDAS_OP_IF_I32, c.ZDAS_TYPE_I32, 2, 3, 6),
    };
    const raw = header(&good);
    var fun = try ingest(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(Op.lt, fun.nodes[2].op);
    var nodes = good;
    nodes[2].op = c.ZDAS_OP_CMP_ULT;
    try expectRefused(error.TypeMismatch, &nodes);
    nodes = good;
    nodes[6].rhs = 3; // reads the true arm
    try expectRefused(error.CrossRegionOperand, &nodes);
    nodes = good;
    nodes[7].rhs = 5; // orphan nodes between the regions
    nodes[7].immediate = 6;
    try expectRefused(error.CrossRegionOperand, &nodes);
    nodes = good;
    nodes[7].immediate = 5;
    try expectRefused(error.InvalidRegion, &nodes);
}

test "V9 packed status names a node that can raise it" {
    const raw = header(&mixed);
    var fun = try ingest(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(i32, -1), (try fun.unpack(0xffffffff)).value);
    const raised = (try fun.unpack(@as(u64, Raise.mod_zero.status(7)) << 32)).raised;
    try testing.expectEqual(Raise.mod_zero, raised.kind);
    try testing.expectEqual(@as(u32, 7), raised.node);
    _ = try fun.unpack(@as(u64, Raise.div_zero.status(4)) << 32);
    for ([_]u64{
        @as(u64, Raise.div_overflow.status(4)) << 32, // unsigned division cannot overflow
        @as(u64, Raise.div_zero.status(7)) << 32, // node 7 is a modulo
        @as(u64, Raise.mod_zero.status(8)) << 32, // no such node
        @as(u64, Raise.mod_zero.status(7)) << 32 | 1, // result bits next to a raise
        @as(u64, 7 << 2) << 32, // no kind
    }) |bits| try testing.expectError(error.InvalidRaiseStatus, fun.unpack(bits));
}

/// (a < b ? a : 7) / (a != b ? b : 0)
const nested_operands = [_]c.zdas_expr_v1{
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
    record(c.ZDAS_OP_CMP_SLT, c.ZDAS_TYPE_BOOL, 0, 1, 0),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
    record(c.ZDAS_OP_CONST_I32, c.ZDAS_TYPE_I32, 0, 0, 7),
    record(c.ZDAS_OP_IF_I32, c.ZDAS_TYPE_I32, 2, 3, 4),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
    record(c.ZDAS_OP_CMP_NE, c.ZDAS_TYPE_BOOL, 6, 7, 0),
    record(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 1, 0, 0),
    record(c.ZDAS_OP_CONST_I32, c.ZDAS_TYPE_I32, 0, 0, 0),
    record(c.ZDAS_OP_IF_I32, c.ZDAS_TYPE_I32, 8, 9, 10),
    record(c.ZDAS_OP_DIV, c.ZDAS_TYPE_I32, 5, 11, 0),
};
fn expectNestedRefused(expected: anyerror, nodes: []const c.zdas_expr_v1) !void {
    var raw = header(nodes);
    raw.abi_version = c.ZDAS_BRIDGE_V10;
    try testing.expectError(expected, ingest(testing.allocator, &raw));
}

test "V10 takes conditionals as operands and V9 still refuses them" {
    var raw = header(&nested_operands);
    try testing.expectError(error.InvalidRegion, ingest(testing.allocator, &raw));
    raw.abi_version = c.ZDAS_BRIDGE_V10;
    var fun = try ingest(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expect(fun.nested);
    try testing.expectEqual(Raise.div_zero, (try fun.unpack(@as(u64, Raise.div_zero.status(12)) << 32)).raised.kind);
}

test "V10 refuses shared, unused, reordered and mistyped nodes" {
    var nodes = nested_operands;
    nodes[12].rhs = 9; // skips the conditional before the division
    try expectNestedRefused(error.NonCanonicalOrder, &nodes);
    nodes = nested_operands;
    nodes[12].lhs = 11; // one node used twice, the first conditional unused
    try expectNestedRefused(error.NonCanonicalOrder, &nodes);
    nodes = nested_operands;
    nodes[5].rhs = 4; // both arms are the same node
    try expectNestedRefused(error.NonCanonicalOrder, &nodes);
    nodes = nested_operands;
    nodes[11].rhs = 3; // an arm outside the conditional
    try expectNestedRefused(error.NonCanonicalOrder, &nodes);
    try expectNestedRefused(error.NonCanonicalOrder, nested_operands[6..8]); // two roots
    nodes = nested_operands;
    nodes[5].op = c.ZDAS_OP_IF_U32;
    try expectNestedRefused(error.TypeMismatch, &nodes);
    nodes = nested_operands;
    nodes[5].lhs = 1; // an integer is not a condition
    try expectNestedRefused(error.TypeMismatch, &nodes);
    nodes = nested_operands;
    nodes[12].lhs = 8; // a comparison is not an operand
    try expectNestedRefused(error.TypeMismatch, &nodes);
}
