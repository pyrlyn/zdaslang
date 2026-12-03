//! Strict native ZJIT provider for the existing owned scalar Bridge V1.
//! ZJIT's verified scalar IR uses i64, so the provider ABI is deliberately
//! i64(i64, i64), not a presumed U32 calling convention. Every U32 value is
//! masked to low 32 bits; wrap arithmetic is independent of host widening.
const std = @import("std");
const builtin = @import("builtin");
const jit = @import("pyrlyn_jit");
const bridge = @import("bridge.zig");

pub const Executable = struct {
    mapping: jit.JitRuntime.Function,
    code_bytes: usize,

    pub fn eval(self: Executable, a: u32, b: u32) !u32 {
        const fn_ty = *const fn (i64, i64) callconv(.c) i64;
        const result = self.mapping.ptr(fn_ty)(a, b);
        if (result < 0 or result > std.math.maxInt(u32)) return error.NonCanonicalU32Result;
        return @intCast(result);
    }

    pub fn deinit(self: Executable) void {
        self.mapping.release();
    }
};

/// Lower to the public ZJIT typed IR, not its text parser. A failure is a real
/// refusal: this provider never calls LLVM or the interpreter as fallback.
pub fn compilePair(allocator: std.mem.Allocator, function: *const bridge.Function) !Executable {
    if (function.parameters.len != 2 or function.parameters[0] != .u32 or
        function.parameters[1] != .u32 or function.result != .u32) return error.UnsupportedSignature;
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.UnsupportedHost;

    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.name = "zdas_v1_u32_pair";
    f.params = 2;
    f.num_vregs = 2;
    const block = try f.addBlock("entry");
    const mask = f.newVReg();
    try f.emit(block, .{ .@"const" = .{ .dst = mask, .imm = std.math.maxInt(u32) } });
    var params: [2]jit.ir.VReg = undefined;
    for (&params, 0..) |*param, i| {
        param.* = f.newVReg();
        try f.emit(block, .{ .arith = .{ .op = .@"and", .dst = param.*, .a = @intCast(i), .b = mask } });
    }

    const values = try allocator.alloc(jit.ir.VReg, function.nodes.len);
    defer allocator.free(values);
    for (function.nodes, 0..) |node, i| {
        if (node.ty != .u32) return error.UnsupportedType;
        switch (node.op) {
            .param => values[i] = params[node.lhs],
            .constant => {
                const dst = f.newVReg();
                try f.emit(block, .{ .@"const" = .{ .dst = dst, .imm = node.immediate } });
                values[i] = dst;
            },
            .add_wrap, .sub_wrap, .mul_wrap => {
                const op: jit.ir.Arith = switch (node.op) {
                    .add_wrap => .add,
                    .sub_wrap => .sub,
                    .mul_wrap => .mul,
                    else => unreachable,
                };
                const wide = f.newVReg();
                try f.emit(block, .{ .arith = .{ .op = op, .dst = wide, .a = values[node.lhs], .b = values[node.rhs] } });
                const dst = f.newVReg();
                try f.emit(block, .{ .arith = .{ .op = .@"and", .dst = dst, .a = wide, .b = mask } });
                values[i] = dst;
            },
        }
    }
    try f.emit(block, .{ .ret = values[function.return_node] });
    try f.verifySsa(allocator);
    const types = try f.verifyTypeCheck(allocator);
    defer allocator.free(types);
    if (!f.isIntOnly()) return error.UnsupportedNativeIr;

    var buffer = jit.CodeBuffer.init(allocator);
    defer buffer.deinit();
    switch (builtin.cpu.arch) {
        .aarch64 => _ = try jit.aarch64_compiler.compile(allocator, &f, &buffer, .{}),
        .x86_64 => _ = try jit.x86_64_compiler.compile(allocator, &f, &buffer, .{}),
        else => return error.UnsupportedHost,
    }
    const size = buffer.code().len;
    if (size == 0) return error.EmptyNativeCode;
    const mapping = try jit.JitRuntime.add(&buffer);
    return .{ .mapping = mapping, .code_bytes = size };
}
