//! Strict native ZJIT provider for the existing owned scalar Bridge V1/V2.
//! ZJIT's verified scalar IR uses i64, so the provider ABI is deliberately
//! i64(i64, i64), not a presumed U32 calling convention. Every U32 value is
//! masked to low 32 bits; wrap arithmetic is independent of host widening.
const std = @import("std");
const builtin = @import("builtin");
const jit = @import("pyrlyn_jit");
const bridge = @import("bridge.zig");
const bridge_loop = @import("bridge_loop.zig");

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
    f.name = "zdas_scalar_u32_pair";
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
    const root = function.nodes[function.return_node];
    if (root.op == .if_u32) {
        const cond = function.nodes[root.lhs];
        // Unsigned U32 operands have been zero-extended/masked in this IR.
        try emitRange(&f, block, mask, &params, values, function, 0, root.lhs);
        const yes = try f.addBlock("if.true");
        const no = try f.addBlock("if.false");
        try f.emit(block, .{ .cbr = .{ .cond = comparison(cond.op), .a = values[cond.lhs], .b = values[cond.rhs], .then = yes, .@"else" = no } });
        try emitRange(&f, yes, mask, &params, values, function, root.lhs + 1, root.rhs + 1);
        try f.emit(yes, .{ .ret = values[root.rhs] });
        try emitRange(&f, no, mask, &params, values, function, root.rhs + 1, root.immediate + 1);
        try f.emit(no, .{ .ret = values[root.immediate] });
    } else {
        try emitRange(&f, block, mask, &params, values, function, 0, function.nodes.len);
        try f.emit(block, .{ .ret = values[function.return_node] });
    }
    return finish(allocator, &f);
}

fn finish(allocator: std.mem.Allocator, f: *jit.ir.Func) !Executable {
    try f.verifySsa(allocator);
    const types = try f.verifyTypeCheck(allocator);
    defer allocator.free(types);
    if (!f.isIntOnly()) return error.UnsupportedNativeIr;

    var buffer = jit.CodeBuffer.init(allocator);
    defer buffer.deinit();
    switch (builtin.cpu.arch) {
        .aarch64 => _ = try jit.aarch64_compiler.compile(allocator, f, &buffer, .{}),
        .x86_64 => _ = try jit.x86_64_compiler.compile(allocator, f, &buffer, .{}),
        else => return error.UnsupportedHost,
    }
    const size = buffer.code().len;
    if (size == 0) return error.EmptyNativeCode;
    const mapping = try jit.JitRuntime.add(&buffer);
    return .{ .mapping = mapping, .code_bytes = size };
}

fn comparison(op: bridge.Op) jit.ir.CondCode {
    return switch (op) {
        .cmp_ult => .ult,
        .cmp_ule => .ule,
        .cmp_ugt => .ugt,
        .cmp_uge => .uge,
        .cmp_eq => .eq,
        .cmp_ne => .ne,
        else => unreachable,
    };
}

fn emitRange(f: *jit.ir.Func, block: u32, mask: jit.ir.VReg, params: *const [2]jit.ir.VReg, values: []jit.ir.VReg, function: *const bridge.Function, start: usize, end: usize) !void {
    for (function.nodes[start..end], start..) |node, i| {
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
            else => return error.UnsupportedNativeIr,
        }
    }
}

pub const LoopExecutable = struct {
    native: Executable,
    pub fn eval(self: LoopExecutable, seed: u32, n: i32) !u32 {
        // Deliberately sign-extend n into the native i64 calling convention.
        const fn_ty = *const fn (i64, i64) callconv(.c) i64;
        const result = self.native.mapping.ptr(fn_ty)(seed, @as(i64, n));
        if (result < 0 or result > std.math.maxInt(u32)) return error.NonCanonicalU32Result;
        return @intCast(result);
    }
    pub fn deinit(self: LoopExecutable) void {
        self.native.deinit();
    }
};

pub fn compileLoop(allocator: std.mem.Allocator, loop: *const bridge_loop.Loop) !LoopExecutable {
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.UnsupportedHost;
    const function = &loop.body;
    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.name = "zdas_v3_range";
    f.params = 2;
    f.num_vregs = 2;
    const entry = try f.addBlock("entry");
    const header = try f.addBlock("loop.header");
    const body = try f.addBlock("loop.body");
    const exit = try f.addBlock("loop.exit");
    const mask = f.newVReg();
    const zero = f.newVReg();
    const one = f.newVReg();
    const seed = f.newVReg();
    try f.emit(entry, .{ .@"const" = .{ .dst = mask, .imm = std.math.maxInt(u32) } });
    try f.emit(entry, .{ .@"const" = .{ .dst = zero, .imm = 0 } });
    try f.emit(entry, .{ .@"const" = .{ .dst = one, .imm = 1 } });
    try f.emit(entry, .{ .arith = .{ .op = .@"and", .dst = seed, .a = 0, .b = mask } });
    const index = f.newVReg();
    const acc = f.newVReg();
    f.blocks.items[header].params = try f.alloc().dupe(jit.ir.VReg, &.{ index, acc });
    try f.emit(entry, .{ .bra = .{ .target = header, .args = try f.alloc().dupe(jit.ir.VReg, &.{ zero, seed }) } });
    // n lives in incoming signed i64 parameter 1. Header index is nonnegative.
    try f.emit(header, .{ .cbr = .{ .cond = .lt, .a = index, .b = 1, .then = body, .@"else" = exit } });
    const params = [_]jit.ir.VReg{ acc, index };
    const values = try allocator.alloc(jit.ir.VReg, function.nodes.len);
    defer allocator.free(values);
    const root = function.nodes[function.return_node];
    var latch = body;
    var next_acc: jit.ir.VReg = undefined;
    if (root.op == .if_u32) {
        const cond = function.nodes[root.lhs];
        try emitRange(&f, body, mask, &params, values, function, 0, root.lhs);
        const yes = try f.addBlock("loop.true");
        const no = try f.addBlock("loop.false");
        latch = try f.addBlock("loop.latch");
        next_acc = f.newVReg();
        f.blocks.items[latch].params = try f.alloc().dupe(jit.ir.VReg, &.{next_acc});
        try f.emit(body, .{ .cbr = .{ .cond = comparison(cond.op), .a = values[cond.lhs], .b = values[cond.rhs], .then = yes, .@"else" = no } });
        try emitRange(&f, yes, mask, &params, values, function, root.lhs + 1, root.rhs + 1);
        try f.emit(yes, .{ .bra = .{ .target = latch, .args = try f.alloc().dupe(jit.ir.VReg, &.{values[root.rhs]}) } });
        try emitRange(&f, no, mask, &params, values, function, root.rhs + 1, root.immediate + 1);
        try f.emit(no, .{ .bra = .{ .target = latch, .args = try f.alloc().dupe(jit.ir.VReg, &.{values[root.immediate]}) } });
    } else {
        try emitRange(&f, body, mask, &params, values, function, 0, function.nodes.len);
        next_acc = values[function.return_node];
    }
    const next_index = f.newVReg();
    try f.emit(latch, .{ .arith = .{ .op = .add, .dst = next_index, .a = index, .b = one } });
    try f.emit(latch, .{ .bra = .{ .target = header, .args = try f.alloc().dupe(jit.ir.VReg, &.{ next_index, next_acc }) } });
    try f.emit(exit, .{ .ret = acc });
    if (f.blocks.items.len != loop.block_count) return error.InvalidLoopCfg;
    return .{ .native = try finish(allocator, &f) };
}
