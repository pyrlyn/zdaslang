//! Validate and own the restricted, versioned C ABI snapshot before LLVM sees it.
const std = @import("std");
const c = @import("bridge_c");

pub const Type = enum { u32, i32, f32, f64, boolean };
pub const Op = enum {
    param,
    constant,
    add_wrap,
    sub_wrap,
    mul_wrap,
    cmp_ult,
    cmp_ule,
    cmp_ugt,
    cmp_uge,
    cmp_slt,
    cmp_sle,
    cmp_sgt,
    cmp_sge,
    cmp_eq,
    cmp_ne,
    if_u32,
    if_i32,
    fadd,
    fsub,
    fmul,
    fcmp_oeq,
    fcmp_une,
    fcmp_olt,
    fcmp_ole,
    fcmp_ogt,
    fcmp_oge,
    if_f32,
    if_f64,
    pub fn isConditional(self: Op) bool {
        return self == .if_u32 or self == .if_i32 or self == .if_f32 or self == .if_f64;
    }
    pub fn isComparison(self: Op) bool {
        return switch (self) {
            .cmp_ult, .cmp_ule, .cmp_ugt, .cmp_uge, .cmp_slt, .cmp_sle, .cmp_sgt, .cmp_sge, .cmp_eq, .cmp_ne, .fcmp_oeq, .fcmp_une, .fcmp_olt, .fcmp_ole, .fcmp_ogt, .fcmp_oge => true,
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
    // Only V8 F64 constant records use this full-width field.
    bits64: u64 = 0,
    line: u32,
    column: u32,
};
pub const Function = struct {
    id: u64,
    version: u32,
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

fn decodeType(tag: u32, branch: bool, signed: bool, fp: ?Type) !Type {
    const float = fp != null;
    return switch (tag) {
        c.ZDAS_TYPE_U32 => if (!signed and !float) .u32 else error.UnsupportedType,
        c.ZDAS_TYPE_I32 => if (signed) .i32 else error.UnsupportedType,
        c.ZDAS_TYPE_F32 => if (fp == .f32) .f32 else error.UnsupportedType,
        c.ZDAS_TYPE_F64 => if (fp == .f64) .f64 else error.UnsupportedType,
        c.ZDAS_TYPE_BOOL => if (branch) .boolean else error.UnsupportedType,
        else => error.UnsupportedType,
    };
}

fn decodeNode(raw: c.zdas_expr_v1, index: usize, parameters: []const Type, previous: []const Node, v2: bool, signed: bool, fp: ?Type) !Node {
    const float = fp != null;
    const ty = try decodeType(raw.type_tag, v2 or signed or float, signed, fp);
    const scalar: Type = fp orelse if (signed) .i32 else .u32;
    const op: Op = switch (raw.op) {
        c.ZDAS_OP_PARAM => .param,
        c.ZDAS_OP_CONST_U32 => if (!signed and !float) .constant else return error.UnsupportedOperation,
        c.ZDAS_OP_CONST_I32 => if (signed) .constant else return error.UnsupportedOperation,
        c.ZDAS_OP_ADD_WRAP => if (!float) .add_wrap else return error.UnsupportedOperation,
        c.ZDAS_OP_SUB_WRAP => if (!float) .sub_wrap else return error.UnsupportedOperation,
        c.ZDAS_OP_MUL_WRAP => if (!float) .mul_wrap else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_ULT => if (v2) .cmp_ult else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_ULE => if (v2) .cmp_ule else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_UGT => if (v2) .cmp_ugt else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_UGE => if (v2) .cmp_uge else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_SLT => if (signed) .cmp_slt else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_SLE => if (signed) .cmp_sle else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_SGT => if (signed) .cmp_sgt else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_SGE => if (signed) .cmp_sge else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_EQ => if (v2 or signed) .cmp_eq else return error.UnsupportedOperation,
        c.ZDAS_OP_CMP_NE => if (v2 or signed) .cmp_ne else return error.UnsupportedOperation,
        c.ZDAS_OP_IF_U32 => if (v2) .if_u32 else return error.UnsupportedOperation,
        c.ZDAS_OP_IF_I32 => if (signed) .if_i32 else return error.UnsupportedOperation,
        c.ZDAS_OP_CONST_F32 => if (fp == .f32) .constant else return error.UnsupportedOperation,
        c.ZDAS_OP_FADD => if (float) .fadd else return error.UnsupportedOperation,
        c.ZDAS_OP_FSUB => if (float) .fsub else return error.UnsupportedOperation,
        c.ZDAS_OP_FMUL => if (float) .fmul else return error.UnsupportedOperation,
        c.ZDAS_OP_FCMP_OEQ => if (float) .fcmp_oeq else return error.UnsupportedOperation,
        c.ZDAS_OP_FCMP_UNE => if (float) .fcmp_une else return error.UnsupportedOperation,
        c.ZDAS_OP_FCMP_OLT => if (float) .fcmp_olt else return error.UnsupportedOperation,
        c.ZDAS_OP_FCMP_OLE => if (float) .fcmp_ole else return error.UnsupportedOperation,
        c.ZDAS_OP_FCMP_OGT => if (float) .fcmp_ogt else return error.UnsupportedOperation,
        c.ZDAS_OP_FCMP_OGE => if (float) .fcmp_oge else return error.UnsupportedOperation,
        c.ZDAS_OP_IF_F32 => if (fp == .f32) .if_f32 else return error.UnsupportedOperation,
        c.ZDAS_OP_CONST_F64 => if (fp == .f64) .constant else return error.UnsupportedOperation,
        c.ZDAS_OP_IF_F64 => if (fp == .f64) .if_f64 else return error.UnsupportedOperation,
        else => return error.UnsupportedOperation,
    };
    switch (op) {
        .param => {
            if (raw.lhs >= parameters.len) return error.BadParameter;
            if (raw.rhs != 0 or raw.immediate != 0) return error.NonCanonicalNode;
            if (ty != scalar or parameters[raw.lhs] != ty) return error.TypeMismatch;
        },
        .constant => {
            if (raw.lhs != 0 or raw.rhs != 0) return error.NonCanonicalNode;
            if (ty != scalar) return error.TypeMismatch;
            if (ty != .f64 and raw.immediate > std.math.maxInt(u32)) return error.ConstantOutOfRange;
        },
        .add_wrap, .sub_wrap, .mul_wrap, .fadd, .fsub, .fmul => {
            if (raw.lhs >= index or raw.rhs >= index) return error.BadOperand;
            if (raw.immediate != 0) return error.NonCanonicalNode;
            if (ty != scalar or previous[raw.lhs].ty != ty or previous[raw.rhs].ty != ty) return error.TypeMismatch;
        },
        .cmp_ult, .cmp_ule, .cmp_ugt, .cmp_uge, .cmp_slt, .cmp_sle, .cmp_sgt, .cmp_sge, .cmp_eq, .cmp_ne, .fcmp_oeq, .fcmp_une, .fcmp_olt, .fcmp_ole, .fcmp_ogt, .fcmp_oge => {
            if (raw.lhs >= index or raw.rhs >= index) return error.BadOperand;
            if (raw.immediate != 0) return error.NonCanonicalNode;
            if (ty != .boolean or previous[raw.lhs].ty != scalar or previous[raw.rhs].ty != scalar) return error.TypeMismatch;
        },
        .if_u32, .if_i32, .if_f32, .if_f64 => {
            if (raw.lhs >= index or raw.rhs >= index or raw.immediate >= index) return error.BadOperand;
            if (ty != scalar or previous[raw.lhs].ty != .boolean or previous[raw.rhs].ty != scalar or previous[@intCast(raw.immediate)].ty != scalar) return error.TypeMismatch;
        },
    }
    return .{
        .op = op,
        .ty = ty,
        .lhs = raw.lhs,
        .rhs = raw.rhs,
        .immediate = if (op == .constant and ty == .f64) 0 else @intCast(raw.immediate),
        .bits64 = if (op == .constant and ty == .f64) raw.immediate else 0,
        .line = raw.line,
        .column = raw.column,
    };
}

/// Borrowed arrays are read only during this call, then the result owns its data.
/// This checks decoded records, not pointer validity; the trusted producer must
/// keep pointers aligned, readable and stable for their declared ranges.
pub fn ingest(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    return ingestImpl(allocator, raw, false, false, null);
}

pub fn ingestVersioned(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    return ingestImpl(allocator, raw, true, false, null);
}

pub fn ingestSigned(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    return ingestImpl(allocator, raw, false, true, null);
}

pub fn ingestFloat(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    return ingestImpl(allocator, raw, false, false, .f32);
}

pub fn ingestDouble(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1) !Function {
    return ingestImpl(allocator, raw, false, false, .f64);
}

fn checkRegion(nodes: []const Node, start: u32, end: u32, comparison: bool, scalar: Type) !void {
    if (start > end) return error.InvalidRegion;
    for (nodes[start .. end + 1], start..) |node, i| {
        if (comparison and i == end) {
            if (!node.op.isComparison()) return error.InvalidRegion;
        } else if (node.ty != scalar or node.op.isConditional() or node.op.isComparison()) return error.InvalidRegion;
        switch (node.op) {
            .param, .constant => {},
            .if_u32, .if_i32, .if_f32, .if_f64 => return error.InvalidRegion,
            else => if (node.lhs < start or node.rhs < start) return error.CrossRegionOperand,
        }
    }
}

fn checkConditional(nodes: []const Node, root: u32, scalar: Type) !void {
    const branch = nodes[root];
    if (root != nodes.len - 1 or !branch.op.isConditional() or branch.lhs >= branch.rhs or branch.rhs >= branch.immediate or branch.immediate + 1 != root) return error.InvalidRegion;
    try checkRegion(nodes, 0, branch.lhs, true, scalar);
    try checkRegion(nodes, branch.lhs + 1, branch.rhs, false, scalar);
    try checkRegion(nodes, branch.rhs + 1, branch.immediate, false, scalar);
}

fn ingestImpl(allocator: std.mem.Allocator, raw: *const c.zdas_function_v1, allow_v2: bool, signed: bool, fp: ?Type) !Function {
    const float = fp != null;
    const v2 = allow_v2 and raw.abi_version == c.ZDAS_BRIDGE_V2;
    if (float) {
        if (raw.abi_version != (if (fp == .f32) @as(u32, c.ZDAS_BRIDGE_V7) else @as(u32, c.ZDAS_BRIDGE_V8))) return error.UnsupportedVersion;
    } else if (signed) {
        if (raw.abi_version != c.ZDAS_BRIDGE_V6) return error.UnsupportedVersion;
    } else if (raw.abi_version != c.ZDAS_BRIDGE_V1 and !v2) return error.UnsupportedVersion;
    if (raw.struct_size != @sizeOf(c.zdas_function_v1)) return error.InvalidHeaderSize;
    if (raw.flags != 0 or raw.reserved != 0) return error.UnsupportedFlags;
    if (raw.parameter_count > c.ZDAS_MAX_PARAMS_V1 or raw.node_count == 0 or raw.node_count > c.ZDAS_MAX_NODES_V1) return error.InvalidCount;
    if (raw.return_node >= raw.node_count) return error.BadReturn;
    if ((raw.parameter_count != 0 and raw.parameter_types == null) or raw.nodes == null) return error.NullArray;
    const result = try decodeType(raw.result_type, false, signed, fp);
    const parameters = try allocator.alloc(Type, raw.parameter_count);
    errdefer allocator.free(parameters);
    for (parameters, 0..) |*parameter, i| parameter.* = try decodeType(raw.parameter_types[i], false, signed, fp);
    const nodes = try allocator.alloc(Node, raw.node_count);
    errdefer allocator.free(nodes);
    for (nodes, 0..) |*node, i| node.* = try decodeNode(raw.nodes[i], i, parameters, nodes[0..i], v2, signed, fp);
    if (nodes[raw.return_node].ty != result) return error.TypeMismatch;
    if (v2) try checkConditional(nodes, raw.return_node, .u32);
    if (float) {
        if (parameters.len != 2 or result != fp.? or raw.return_node != nodes.len - 1) return error.InvalidFloatSignature;
        if (nodes[raw.return_node].op.isConditional()) try checkConditional(nodes, raw.return_node, fp.?) else try checkRegion(nodes, 0, raw.return_node, false, fp.?);
    }
    if (signed) {
        if (parameters.len != 2 or result != .i32 or raw.return_node != nodes.len - 1) return error.InvalidSignedSignature;
        if (nodes[raw.return_node].op == .if_i32) try checkConditional(nodes, raw.return_node, .i32) else try checkRegion(nodes, 0, raw.return_node, false, .i32);
    }
    return .{
        .id = raw.function_id,
        .version = raw.abi_version,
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

fn branchNode(op: u32, ty: u32, lhs: u32, rhs: u32, immediate: u64) c.zdas_expr_v1 {
    return .{ .op = op, .type_tag = ty, .lhs = lhs, .rhs = rhs, .immediate = immediate, .line = 0, .column = 0 };
}
const branch_nodes = [_]c.zdas_expr_v1{
    branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_U32, 0, 0, 0),
    branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_U32, 1, 0, 0),
    branchNode(c.ZDAS_OP_CMP_ULT, c.ZDAS_TYPE_BOOL, 0, 1, 0),
    branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_U32, 0, 0, 0),
    branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_U32, 1, 0, 0),
    branchNode(c.ZDAS_OP_ADD_WRAP, c.ZDAS_TYPE_U32, 3, 4, 0),
    branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_U32, 0, 0, 0),
    branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_U32, 1, 0, 0),
    branchNode(c.ZDAS_OP_SUB_WRAP, c.ZDAS_TYPE_U32, 6, 7, 0),
    branchNode(c.ZDAS_OP_IF_U32, c.ZDAS_TYPE_U32, 2, 5, 8),
};
fn rawBranch(nodes: *const [branch_nodes.len]c.zdas_expr_v1) c.zdas_function_v1 {
    var raw = rawFixture();
    raw.abi_version = c.ZDAS_BRIDGE_V2;
    raw.node_count = nodes.len;
    raw.nodes = nodes;
    raw.return_node = nodes.len - 1;
    return raw;
}

/// Synthetic test fixture only, independent of the real analyzed producer.
pub fn conditionalFixture(allocator: std.mem.Allocator) !Function {
    const raw = rawBranch(&branch_nodes);
    return ingestVersioned(allocator, &raw);
}

test "V2 canonical conditional decoded only by version-aware entry" {
    const raw = rawBranch(&branch_nodes);
    try testing.expectError(error.UnsupportedVersion, ingest(testing.allocator, &raw));
    var fun = try ingestVersioned(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, c.ZDAS_BRIDGE_V2), fun.version);
    try testing.expectEqual(Type.boolean, fun.nodes[2].ty);
    try testing.expectEqual(Op.cmp_ult, fun.nodes[2].op);
    try testing.expectEqual(Op.if_u32, fun.nodes[9].op);
    try testing.expectEqual(@as(u32, 8), fun.nodes[9].immediate);
}

test "V1 cannot reinterpret V2 nodes or BOOL ABI" {
    var raw = rawBranch(&branch_nodes);
    raw.abi_version = c.ZDAS_BRIDGE_V1;
    try testing.expectError(error.UnsupportedType, ingestVersioned(testing.allocator, &raw));
    raw = rawBranch(&branch_nodes);
    raw.result_type = c.ZDAS_TYPE_BOOL;
    try testing.expectError(error.UnsupportedType, ingestVersioned(testing.allocator, &raw));
    raw = rawBranch(&branch_nodes);
    const args = [_]u32{ c.ZDAS_TYPE_U32, c.ZDAS_TYPE_BOOL };
    raw.parameter_types = &args;
    try testing.expectError(error.UnsupportedType, ingestVersioned(testing.allocator, &raw));
}

test "V2 rejects cross-region references including condition values" {
    var nodes = branch_nodes;
    const raw = rawBranch(&nodes);
    nodes[5].lhs = 0; // condition value reused by true branch
    try testing.expectError(error.CrossRegionOperand, ingestVersioned(testing.allocator, &raw));
    nodes = branch_nodes;
    nodes[8].rhs = 5; // true branch value reused by false branch
    try testing.expectError(error.CrossRegionOperand, ingestVersioned(testing.allocator, &raw));
}

test "V2 rejects misplaced conditional root and malformed regions" {
    var nodes = branch_nodes;
    var raw = rawBranch(&nodes);
    raw.return_node = 5;
    try testing.expectError(error.InvalidRegion, ingestVersioned(testing.allocator, &raw));
    raw = rawBranch(&nodes);
    nodes[9].rhs = 8; // overlapping true/false regions
    try testing.expectError(error.InvalidRegion, ingestVersioned(testing.allocator, &raw));
    nodes = branch_nodes;
    nodes[9].immediate = 7; // orphan node outside false region
    try testing.expectError(error.InvalidRegion, ingestVersioned(testing.allocator, &raw));
    nodes = branch_nodes;
    nodes[9].immediate = 10;
    try testing.expectError(error.BadOperand, ingestVersioned(testing.allocator, &raw));
}

test "V2 comparison and branch type checks fail closed" {
    var nodes = branch_nodes;
    const raw = rawBranch(&nodes);
    nodes[2].type_tag = c.ZDAS_TYPE_U32;
    try testing.expectError(error.TypeMismatch, ingestVersioned(testing.allocator, &raw));
    nodes = branch_nodes;
    nodes[9].lhs = 1; // non-boolean condition
    try testing.expectError(error.TypeMismatch, ingestVersioned(testing.allocator, &raw));
    nodes = branch_nodes;
    nodes[5].op = c.ZDAS_OP_CMP_EQ;
    nodes[5].type_tag = c.ZDAS_TYPE_BOOL;
    try testing.expectError(error.TypeMismatch, ingestVersioned(testing.allocator, &raw));
}

test {
    _ = @import("bridge_loop.zig");
    _ = @import("bridge_integer.zig");
}

test "V6 signed branch tags and exact version isolation" {
    var nodes = branch_nodes;
    for (&nodes) |*node| if (node.type_tag == c.ZDAS_TYPE_U32) {
        node.type_tag = c.ZDAS_TYPE_I32;
    };
    nodes[2].op = c.ZDAS_OP_CMP_SLT;
    nodes[9].op = c.ZDAS_OP_IF_I32;
    const args = [_]u32{ c.ZDAS_TYPE_I32, c.ZDAS_TYPE_I32 };
    var raw = rawBranch(&nodes);
    raw.abi_version = c.ZDAS_BRIDGE_V6;
    raw.result_type = c.ZDAS_TYPE_I32;
    raw.parameter_types = &args;
    try testing.expectError(error.UnsupportedVersion, ingestVersioned(testing.allocator, &raw));
    var fun = try ingestSigned(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(Type.i32, fun.result);
    try testing.expectEqual(Op.cmp_slt, fun.nodes[2].op);
    try testing.expectEqual(Op.if_i32, fun.nodes[9].op);
    nodes[2].op = c.ZDAS_OP_CMP_ULT;
    try testing.expectError(error.UnsupportedOperation, ingestSigned(testing.allocator, &raw));
    nodes[2].op = c.ZDAS_OP_CMP_SLT;
    nodes[5].lhs = 0;
    try testing.expectError(error.CrossRegionOperand, ingestSigned(testing.allocator, &raw));
}

test "V6 signed negative constant canonical low32 and strict type/return gate" {
    var nodes = [_]c.zdas_expr_v1{
        branchNode(c.ZDAS_OP_PARAM, c.ZDAS_TYPE_I32, 0, 0, 0),
        branchNode(c.ZDAS_OP_CONST_I32, c.ZDAS_TYPE_I32, 0, 0, 0xfffffffd),
        branchNode(c.ZDAS_OP_MUL_WRAP, c.ZDAS_TYPE_I32, 0, 1, 0),
    };
    const args = [_]u32{ c.ZDAS_TYPE_I32, c.ZDAS_TYPE_I32 };
    var raw = rawFixture();
    raw.abi_version = c.ZDAS_BRIDGE_V6;
    raw.result_type = c.ZDAS_TYPE_I32;
    raw.parameter_types = &args;
    raw.nodes = &nodes;
    var fun = try ingestSigned(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 0xfffffffd), fun.nodes[1].immediate);
    nodes[1].immediate = 0xfffffffffffffffd;
    try testing.expectError(error.ConstantOutOfRange, ingestSigned(testing.allocator, &raw));
    nodes[1].immediate = 0xfffffffd;
    nodes[1].type_tag = c.ZDAS_TYPE_U32;
    try testing.expectError(error.UnsupportedType, ingestSigned(testing.allocator, &raw));
    nodes[1].type_tag = c.ZDAS_TYPE_I32;
    raw.return_node = 0;
    try testing.expectError(error.InvalidSignedSignature, ingestSigned(testing.allocator, &raw));
}

test "V7 raw float bits and version/operation isolation" {
    var nodes = [_]c.zdas_expr_v1{
        .{ .op = c.ZDAS_OP_PARAM, .type_tag = c.ZDAS_TYPE_F32, .lhs = 0, .rhs = 0, .line = 0, .column = 0, .immediate = 0 },
        .{ .op = c.ZDAS_OP_CONST_F32, .type_tag = c.ZDAS_TYPE_F32, .lhs = 0, .rhs = 0, .line = 0, .column = 0, .immediate = 0x80000000 },
        .{ .op = c.ZDAS_OP_FADD, .type_tag = c.ZDAS_TYPE_F32, .lhs = 0, .rhs = 1, .line = 0, .column = 0, .immediate = 0 },
    };
    const params = [_]u32{ c.ZDAS_TYPE_F32, c.ZDAS_TYPE_F32 };
    var raw = rawFixture();
    raw.abi_version = c.ZDAS_BRIDGE_V7;
    raw.result_type = c.ZDAS_TYPE_F32;
    raw.parameter_types = &params;
    raw.nodes = &nodes;
    try testing.expectError(error.UnsupportedVersion, ingestVersioned(testing.allocator, &raw));
    try testing.expectError(error.UnsupportedVersion, ingestSigned(testing.allocator, &raw));
    var f = try ingestFloat(testing.allocator, &raw);
    defer f.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 0x80000000), f.nodes[1].immediate);
    nodes[1].immediate = 0x1_80000000;
    try testing.expectError(error.ConstantOutOfRange, ingestFloat(testing.allocator, &raw));
    nodes[1].immediate = 0x80000000;
    nodes[2].op = c.ZDAS_OP_ADD_WRAP;
    try testing.expectError(error.UnsupportedOperation, ingestFloat(testing.allocator, &raw));
    nodes[2].op = c.ZDAS_OP_FADD;
    raw.return_node = 1;
    try testing.expectError(error.InvalidFloatSignature, ingestFloat(testing.allocator, &raw));
}

test "V7 refuses integer predicate and cross-region operand" {
    var nodes = branch_nodes;
    for (&nodes) |*node| {
        if (node.type_tag == c.ZDAS_TYPE_U32) node.type_tag = c.ZDAS_TYPE_F32;
        node.op = switch (node.op) {
            c.ZDAS_OP_CMP_ULT => c.ZDAS_OP_FCMP_OLT,
            c.ZDAS_OP_ADD_WRAP => c.ZDAS_OP_FADD,
            c.ZDAS_OP_SUB_WRAP => c.ZDAS_OP_FSUB,
            c.ZDAS_OP_MUL_WRAP => c.ZDAS_OP_FMUL,
            c.ZDAS_OP_CONST_U32 => c.ZDAS_OP_CONST_F32,
            c.ZDAS_OP_IF_U32 => c.ZDAS_OP_IF_F32,
            else => node.op,
        };
    }
    const params = [_]u32{ c.ZDAS_TYPE_F32, c.ZDAS_TYPE_F32 };
    var raw = rawBranch(&nodes);
    raw.abi_version = c.ZDAS_BRIDGE_V7;
    raw.result_type = c.ZDAS_TYPE_F32;
    raw.parameter_types = &params;
    var f = try ingestFloat(testing.allocator, &raw);
    defer f.deinit(testing.allocator);
    nodes[2].op = c.ZDAS_OP_CMP_EQ;
    try testing.expectError(error.UnsupportedOperation, ingestFloat(testing.allocator, &raw));
    nodes[2].op = c.ZDAS_OP_FCMP_OLT;
    nodes[5].lhs = 0;
    try testing.expectError(error.CrossRegionOperand, ingestFloat(testing.allocator, &raw));
}

test "V8 retains all binary64 constant bits without contaminating V7" {
    var nodes = [_]c.zdas_expr_v1{
        .{ .op = c.ZDAS_OP_PARAM, .type_tag = c.ZDAS_TYPE_F64, .lhs = 0, .rhs = 0, .line = 0, .column = 0, .immediate = 0 },
        .{ .op = c.ZDAS_OP_CONST_F64, .type_tag = c.ZDAS_TYPE_F64, .lhs = 0, .rhs = 0, .line = 0, .column = 0, .immediate = 0xfff854321fedcba9 },
        .{ .op = c.ZDAS_OP_FADD, .type_tag = c.ZDAS_TYPE_F64, .lhs = 0, .rhs = 1, .line = 0, .column = 0, .immediate = 0 },
    };
    const args = [_]u32{ c.ZDAS_TYPE_F64, c.ZDAS_TYPE_F64 };
    var raw = rawFixture();
    raw.abi_version = c.ZDAS_BRIDGE_V8;
    raw.result_type = c.ZDAS_TYPE_F64;
    raw.parameter_types = &args;
    raw.nodes = &nodes;
    try testing.expectError(error.UnsupportedVersion, ingestFloat(testing.allocator, &raw));
    var fun = try ingestDouble(testing.allocator, &raw);
    defer fun.deinit(testing.allocator);
    try testing.expectEqual(@as(u64, 0xfff854321fedcba9), fun.nodes[1].bits64);
    try testing.expectEqual(@as(u32, 0), fun.nodes[1].immediate);
    nodes[1].op = c.ZDAS_OP_CONST_F32;
    try testing.expectError(error.UnsupportedOperation, ingestDouble(testing.allocator, &raw));
    nodes[1].op = c.ZDAS_OP_CONST_F64;
    nodes[2].op = c.ZDAS_OP_MUL_WRAP;
    try testing.expectError(error.UnsupportedOperation, ingestDouble(testing.allocator, &raw));
}
