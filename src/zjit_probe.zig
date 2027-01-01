//! Standalone synthetic native-provider proof. Does not import LLVM.
const std = @import("std");
const c = @import("bridge_c");
const bridge = @import("bridge.zig");
const jit = @import("pyrlyn_jit");
const provider = @import("zjit_provider.zig");

fn node(op: bridge.Op, ty: bridge.Type, lhs: u32, rhs: u32, immediate: u32) bridge.Node {
    return .{ .op = op, .ty = ty, .lhs = lhs, .rhs = rhs, .immediate = immediate, .line = 0, .column = 0 };
}

/// `a < b ? a + b : a - b` as a V7 or V8 snapshot.
fn floatConditional(comptime Float: type) bridge.Function {
    const ty: bridge.Type = comptime if (Float == f32) .f32 else .f64;
    return .{
        .id = 0,
        .version = if (Float == f32) c.ZDAS_BRIDGE_V7 else c.ZDAS_BRIDGE_V8,
        .result = ty,
        .parameters = comptime &.{ ty, ty },
        .nodes = comptime &.{
            node(.param, ty, 0, 0, 0),
            node(.param, ty, 1, 0, 0),
            node(.fcmp_olt, .boolean, 0, 1, 0),
            node(.param, ty, 0, 0, 0),
            node(.param, ty, 1, 0, 0),
            node(.fadd, ty, 3, 4, 0),
            node(.param, ty, 0, 0, 0),
            node(.param, ty, 1, 0, 0),
            node(.fsub, ty, 6, 7, 0),
            node(if (Float == f32) .if_f32 else .if_f64, ty, 2, 5, 8),
        },
        .return_node = 9,
    };
}

/// Well typed, but defines the result twice: only the SSA check can refuse it.
fn refuseDoubleDefinition(allocator: std.mem.Allocator, ty: jit.ir.Type) !void {
    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.params = 2;
    f.num_vregs = 2;
    f.param_types = &.{ ty, ty };
    f.ret_ty = ty;
    const entry = try f.addBlock("entry");
    const dst = f.newVReg();
    try f.emit(entry, .{ .typed = .{ .op = .add, .ty = ty, .dst = dst, .a = 0, .b = 1 } });
    try f.emit(entry, .{ .typed = .{ .op = .sub, .ty = ty, .dst = dst, .a = 0, .b = 1 } });
    try f.emit(entry, .{ .ret = dst });
    if (provider.finishKind(allocator, &f, .float)) |unexpected| {
        unexpected.deinit();
        return error.InvalidSsaCompiled;
    } else |err| {
        if (err != error.MultipleDefs) return err;
    }
}

fn checkFloat(comptime Float: type, allocator: std.mem.Allocator) !usize {
    const Bits = if (Float == f32) u32 else u64;
    const name = if (Float == f32) "zdas_scalar_f32_pair" else "zdas_scalar_f64_pair";
    try refuseDoubleDefinition(allocator, if (Float == f32) .f32 else .f64);
    const function = floatConditional(Float);
    if (!std.mem.eql(u8, provider.floatPairName(function.result), name)) return error.WrongNativeName;
    const code = try provider.compileFloatPair(allocator, &function);
    defer code.deinit();
    const call = code.mapping.ptr(*const fn (Float, Float) callconv(.c) Float);
    // Finite values only: NaN payloads are compared by the real-source probes.
    const edges = [_]Float{ 0, -0.0, 1, -1.5, std.math.floatMin(Float), -std.math.floatMax(Float), std.math.floatTrueMin(Float) };
    for (edges) |a| for (edges) |b| {
        const expected: Float = if (a < b) a + b else a - b;
        if (@as(Bits, @bitCast(call(a, b))) != @as(Bits, @bitCast(expected))) return error.NativeResultMismatch;
    };
    return code.code_bytes;
}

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
    var conditional = try bridge.conditionalFixture(allocator);
    defer conditional.deinit(allocator);
    const branch_code = try provider.compilePair(allocator, &conditional);
    defer branch_code.deinit();
    const edges = [_]u32{ 0, 1, 2, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff };
    for (edges) |a| {
        for (edges) |b| {
            if (try add_code.eval(a, b) != (a +% b)) return error.NativeResultMismatch;
            if (try affine_code.eval(a, b) != (((a +% b) *% 3) -% b)) return error.NativeResultMismatch;
            if (try branch_code.eval(a, b) != (if (a < b) a +% b else a -% b)) return error.NativeResultMismatch;
        }
    }
    std.debug.print("ZJIT native-only: 147 boundary comparisons (V1+V2), unsupported signature refused; code {d}/{d}/{d} bytes (PASS)\n", .{ add_code.code_bytes, affine_code.code_bytes, branch_code.code_bytes });
    const f32_bytes = try checkFloat(f32, allocator);
    const f64_bytes = try checkFloat(f64, allocator);
    std.debug.print("ZJIT native-only: 98 float comparisons (V7+V8), invalid SSA refused; code {d}/{d} bytes (PASS)\n", .{ f32_bytes, f64_bytes });
}
