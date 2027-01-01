//! Strict native ZJIT provider for the existing owned scalar Bridge V1/V2.
//! ZJIT's verified scalar IR uses i64, so the provider ABI is deliberately
//! i64(i64, i64), not a presumed U32 calling convention. Pair values are
//! canonically masked; V3 loops can defer low32 masks through modular arithmetic.
const std = @import("std");
const builtin = @import("builtin");
const jit = @import("pyrlyn_jit");
const bridge = @import("bridge.zig");
const bridge_loop = @import("bridge_loop.zig");
const bridge_integer = @import("bridge_integer.zig");

pub const Executable = struct {
    mapping: jit.JitRuntime.Function,
    code_bytes: usize,

    pub fn eval(self: Executable, a: u32, b: u32) !u32 {
        const fn_ty = *const fn (i64, i64) callconv(.c) i64;
        const result = self.mapping.ptr(fn_ty)(a, b);
        if (result < 0 or result > std.math.maxInt(u32)) return error.NonCanonicalU32Result;
        return @intCast(result);
    }

    pub fn evalSigned(self: Executable, a: i32, b: i32) !i32 {
        const fn_ty = *const fn (i64, i64) callconv(.c) i64;
        const result = self.mapping.ptr(fn_ty)(@as(i64, a), @as(i64, b));
        if (result < std.math.minInt(i32) or result > std.math.maxInt(i32)) return error.NonCanonicalI32Result;
        return @intCast(result);
    }

    /// V9 entries return the packed result of bridge_v9.h; decode it with `Function.unpack`.
    pub fn evalPacked(self: Executable, a: i32, b: i32) u64 {
        const fn_ty = *const fn (i64, i64) callconv(.c) u64;
        return self.mapping.ptr(fn_ty)(a, b);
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
        try emitRange(&f, block, mask, &params, values, function, 0, root.lhs, null, null);
        const yes = try f.addBlock("if.true");
        const no = try f.addBlock("if.false");
        try f.emit(block, .{ .cbr = .{ .cond = comparison(cond.op), .a = values[cond.lhs], .b = values[cond.rhs], .then = yes, .@"else" = no } });
        try emitRange(&f, yes, mask, &params, values, function, root.lhs + 1, root.rhs + 1, null, null);
        try f.emit(yes, .{ .ret = values[root.rhs] });
        try emitRange(&f, no, mask, &params, values, function, root.rhs + 1, root.immediate + 1, null, null);
        try f.emit(no, .{ .ret = values[root.immediate] });
    } else {
        try emitRange(&f, block, mask, &params, values, function, 0, function.nodes.len, null, null);
        try f.emit(block, .{ .ret = values[function.return_node] });
    }
    return finish(allocator, &f);
}

// Signed V6 uses an explicitly sign-extended i64 ABI. Every I32
// arithmetic result is truncated/sign-extended before another observation;
// do not reuse the unsigned residue or unsigned predicate paths.
fn sign32(f: *jit.ir.Func, block: u32, shift: jit.ir.VReg, value: jit.ir.VReg) !jit.ir.VReg {
    const top = f.newVReg();
    try f.emit(block, .{ .arith = .{ .op = .shl, .dst = top, .a = value, .b = shift } });
    const dst = f.newVReg();
    try f.emit(block, .{ .arith = .{ .op = .sar, .dst = dst, .a = top, .b = shift } });
    return dst;
}
fn emitSignedRange(f: *jit.ir.Func, block: u32, shift: jit.ir.VReg, params: *const [2]jit.ir.VReg, values: []jit.ir.VReg, function: *const bridge.Function, start: usize, end: usize) !void {
    for (function.nodes[start..end], start..) |node, i| {
        if (node.ty != .i32) return error.UnsupportedType;
        switch (node.op) {
            .param => values[i] = params[node.lhs],
            .constant => {
                const dst = f.newVReg();
                try f.emit(block, .{ .@"const" = .{ .dst = dst, .imm = @as(i32, @bitCast(node.immediate)) } });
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
                values[i] = try sign32(f, block, shift, wide);
            },
            else => return error.UnsupportedNativeIr,
        }
    }
}
pub fn compileSignedPair(allocator: std.mem.Allocator, function: *const bridge.Function) !Executable {
    if (function.version != 6 or function.parameters.len != 2 or function.parameters[0] != .i32 or function.parameters[1] != .i32 or function.result != .i32) return error.UnsupportedSignature;
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.UnsupportedHost;
    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.name = "zdas_scalar_i32_pair";
    f.params = 2;
    f.num_vregs = 2;
    const entry = try f.addBlock("entry");
    const shift = f.newVReg();
    try f.emit(entry, .{ .@"const" = .{ .dst = shift, .imm = 32 } });
    const params = [2]jit.ir.VReg{ try sign32(&f, entry, shift, 0), try sign32(&f, entry, shift, 1) };
    const values = try allocator.alloc(jit.ir.VReg, function.nodes.len);
    defer allocator.free(values);
    const root = function.nodes[function.return_node];
    if (root.op == .if_i32) {
        const cond = function.nodes[root.lhs];
        try emitSignedRange(&f, entry, shift, &params, values, function, 0, root.lhs);
        const yes = try f.addBlock("if.true");
        const no = try f.addBlock("if.false");
        try f.emit(entry, .{ .cbr = .{ .cond = comparison(cond.op), .a = values[cond.lhs], .b = values[cond.rhs], .then = yes, .@"else" = no } });
        try emitSignedRange(&f, yes, shift, &params, values, function, root.lhs + 1, root.rhs + 1);
        try f.emit(yes, .{ .ret = values[root.rhs] });
        try emitSignedRange(&f, no, shift, &params, values, function, root.rhs + 1, root.immediate + 1);
        try f.emit(no, .{ .ret = values[root.immediate] });
    } else {
        try emitSignedRange(&f, entry, shift, &params, values, function, 0, function.nodes.len);
        try f.emit(entry, .{ .ret = values[function.return_node] });
    }
    return finish(allocator, &f);
}

fn finish(allocator: std.mem.Allocator, f: *jit.ir.Func) !Executable {
    return finishKind(allocator, f, .integer);
}

pub const Kind = enum { integer, float };

/// Every compile path ends here, so no lowering reaches native code without the SSA and type
/// checks. `kind` keeps the integer and the float gates apart.
pub fn finishKind(allocator: std.mem.Allocator, f: *jit.ir.Func, kind: Kind) !Executable {
    try f.verifySsa(allocator);
    const types = try f.verifyTypeCheck(allocator);
    defer allocator.free(types);
    if (f.isIntOnly() != (kind == .integer)) return error.UnsupportedNativeIr;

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

fn emitFloatRange(f: *jit.ir.Func, block: u32, values: []jit.ir.VReg, function: *const bridge.Function, start: usize, end: usize, ty: jit.ir.Type) !void {
    for (function.nodes[start..end], start..) |node, i| {
        if (node.ty != function.result) return error.UnsupportedType;
        switch (node.op) {
            .param => values[i] = @intCast(node.lhs),
            .constant => {
                const dst = f.newVReg();
                try f.emit(block, .{ .fconst = .{ .dst = dst, .ty = ty, .bits = if (ty == .f64) node.bits64 else node.immediate } });
                values[i] = dst;
            },
            .fadd, .fsub, .fmul => {
                const dst = f.newVReg();
                const op: jit.ir.TArith = switch (node.op) {
                    .fadd => .add,
                    .fsub => .sub,
                    .fmul => .mul,
                    else => unreachable,
                };
                try f.emit(block, .{ .typed = .{ .op = op, .ty = ty, .dst = dst, .a = values[node.lhs], .b = values[node.rhs] } });
                values[i] = dst;
            },
            else => return error.UnsupportedOperation,
        }
    }
}
pub fn floatPairName(result: bridge.Type) []const u8 {
    return switch (result) {
        .f32 => "zdas_scalar_f32_pair",
        .f64 => "zdas_scalar_f64_pair",
        else => unreachable, // compileFloatPair refuses other types first
    };
}

pub fn compileFloatPair(allocator: std.mem.Allocator, function: *const bridge.Function) !Executable {
    if (function.parameters.len != 2 or function.parameters[0] != function.result or function.parameters[1] != function.result) return error.UnsupportedSignature;
    const ty: jit.ir.Type = if (function.version == 7 and function.result == .f32) .f32 else if (function.version == 8 and function.result == .f64) .f64 else return error.UnsupportedSignature;
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.UnsupportedHost;
    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.name = floatPairName(function.result);
    f.params = 2;
    f.num_vregs = 2;
    f.param_types = if (ty == .f32) &.{ .f32, .f32 } else &.{ .f64, .f64 };
    f.ret_ty = ty;
    const entry = try f.addBlock("entry");
    const values = try allocator.alloc(jit.ir.VReg, function.nodes.len);
    defer allocator.free(values);
    const root = function.nodes[function.return_node];
    if (root.op.isConditional()) {
        const cmp = function.nodes[root.lhs];
        try emitFloatRange(&f, entry, values, function, 0, root.lhs, ty);
        const dst = f.newVReg();
        const pred: jit.ir.FCond = switch (cmp.op) {
            .fcmp_oeq => .eq,
            .fcmp_une => .ne,
            .fcmp_olt => .lt,
            .fcmp_ole => .le,
            .fcmp_ogt => .gt,
            .fcmp_oge => .ge,
            else => return error.UnsupportedOperation,
        };
        try f.emit(entry, .{ .fcmp = .{ .cond = pred, .ty = ty, .dst = dst, .a = values[cmp.lhs], .b = values[cmp.rhs] } });
        const zero = f.newVReg();
        try f.emit(entry, .{ .@"const" = .{ .dst = zero, .imm = 0 } });
        const yes = try f.addBlock("yes");
        const no = try f.addBlock("no");
        try f.emit(entry, .{ .cbr = .{ .cond = .ne, .a = dst, .b = zero, .then = yes, .@"else" = no } });
        try emitFloatRange(&f, yes, values, function, root.lhs + 1, root.rhs + 1, ty);
        try f.emit(yes, .{ .ret = values[root.rhs] });
        try emitFloatRange(&f, no, values, function, root.rhs + 1, root.immediate + 1, ty);
        try f.emit(no, .{ .ret = values[root.immediate] });
    } else {
        try emitFloatRange(&f, entry, values, function, 0, function.nodes.len, ty);
        try f.emit(entry, .{ .ret = values[function.return_node] });
    }
    return finishKind(allocator, &f, .float);
}

fn comparison(op: bridge.Op) jit.ir.CondCode {
    return switch (op) {
        .cmp_ult => .ult,
        .cmp_ule => .ule,
        .cmp_ugt => .ugt,
        .cmp_uge => .uge,
        .cmp_slt => .lt,
        .cmp_sle => .le,
        .cmp_sgt => .gt,
        .cmp_sge => .ge,
        .cmp_eq => .eq,
        .cmp_ne => .ne,
        else => unreachable,
    };
}

fn emitRange(f: *jit.ir.Func, block: u32, mask: jit.ir.VReg, params: *const [2]jit.ir.VReg, values: []jit.ir.VReg, function: *const bridge.Function, start: usize, end: usize, canonical: ?[]bool, constants: ?*const HoistedConstants) !void {
    for (function.nodes[start..end], start..) |node, i| {
        if (node.ty != .u32) return error.UnsupportedType;
        switch (node.op) {
            .param => {
                values[i] = params[node.lhs];
                // V3 parameter 0 is carried residue, parameter 1 is bounded index.
                if (canonical) |known| known[i] = node.lhs == 1;
            },
            .constant => {
                if (constants) |pool| {
                    values[i] = pool.get(node.immediate) orelse return error.MissingHoistedConstant;
                } else {
                    const dst = f.newVReg();
                    try f.emit(block, .{ .@"const" = .{ .dst = dst, .imm = node.immediate } });
                    values[i] = dst;
                }
                if (canonical) |known| known[i] = true;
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
                if (canonical) |known| {
                    // Reduction mod 2^32 is a ring homomorphism from mod 2^64.
                    // Add/sub/mul do not inspect high bits; all observable
                    // comparisons/returns canonicalize first.
                    values[i] = wide;
                    known[i] = false;
                } else {
                    values[i] = try low32(f, block, mask, wide);
                }
            },
            else => return error.UnsupportedNativeIr,
        }
    }
}

fn low32(f: *jit.ir.Func, block: u32, mask: jit.ir.VReg, value: jit.ir.VReg) !jit.ir.VReg {
    const dst = f.newVReg();
    try f.emit(block, .{ .arith = .{ .op = .@"and", .dst = dst, .a = value, .b = mask } });
    return dst;
}

pub const MaskPolicy = enum { every_op, observation_only, observation_hoisted };

// Limit extra live-through-loop constants to four; existing entry zero/one/
// mask can be reused for free. No heuristic beyond this bounded pure V3 case.
// If over cap, retain observation-only placement, never another provider.
const HoistedConstants = struct {
    keys: [7]i64 = @splat(0),
    regs: [7]jit.ir.VReg = @splat(0),
    count: usize = 0,

    fn get(self: *const HoistedConstants, key: i64) ?jit.ir.VReg {
        for (self.keys[0..self.count], self.regs[0..self.count]) |k, r| if (k == key) return r;
        return null;
    }
    fn prepare(f: *jit.ir.Func, entry: u32, function: *const bridge.Function, zero: jit.ir.VReg, one: jit.ir.VReg, mask: jit.ir.VReg) !?HoistedConstants {
        var pool: HoistedConstants = .{};
        pool.keys[0..3].* = .{ 0, 1, std.math.maxInt(u32) };
        pool.regs[0..3].* = .{ zero, one, mask };
        pool.count = 3;
        // Preflight all unique literals before changing the entry block.
        for (function.nodes) |node| {
            if (node.op != .constant) continue;
            const key: i64 = node.immediate;
            var exists = false;
            for (pool.keys[0..pool.count]) |k| if (k == key) {
                exists = true;
                break;
            };
            if (exists) continue;
            if (pool.count == pool.keys.len) return null;
            pool.keys[pool.count] = key;
            pool.count += 1;
        }
        for (pool.keys[3..pool.count], pool.regs[3..pool.count]) |k, *r| {
            r.* = f.newVReg();
            try f.emit(entry, .{ .@"const" = .{ .dst = r.*, .imm = k } });
        }
        return pool;
    }
};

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
    return compileLoopWithPolicy(allocator, loop, .observation_only);
}

/// Explicit old policy remains available to the same-workload benchmark.
pub fn compileLoopWithPolicy(allocator: std.mem.Allocator, loop: *const bridge_loop.Loop, policy: MaskPolicy) !LoopExecutable {
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.UnsupportedHost;
    if (policy == .observation_hoisted and builtin.cpu.arch != .aarch64) return error.UnsupportedHost;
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
    try f.emit(entry, .{ .@"const" = .{ .dst = mask, .imm = std.math.maxInt(u32) } });
    try f.emit(entry, .{ .@"const" = .{ .dst = zero, .imm = 0 } });
    try f.emit(entry, .{ .@"const" = .{ .dst = one, .imm = 1 } });
    const seed = if (policy == .every_op) try low32(&f, entry, mask, 0) else 0;
    const pool = if (policy == .observation_hoisted) try HoistedConstants.prepare(&f, entry, function, zero, one, mask) else null;
    const hoisted: ?*const HoistedConstants = if (pool) |*item| item else null;

    const index = f.newVReg();
    const acc = f.newVReg();
    f.blocks.items[header].params = try f.alloc().dupe(jit.ir.VReg, &.{ index, acc });
    try f.emit(entry, .{ .bra = .{ .target = header, .args = try f.alloc().dupe(jit.ir.VReg, &.{ zero, seed }) } });
    // n lives in incoming signed i64 parameter 1. Header index is nonnegative.
    try f.emit(header, .{ .cbr = .{ .cond = .lt, .a = index, .b = 1, .then = body, .@"else" = exit } });
    const params = [_]jit.ir.VReg{ acc, index };
    const values = try allocator.alloc(jit.ir.VReg, function.nodes.len);
    defer allocator.free(values);
    const known: ?[]bool = if (policy != .every_op) try allocator.alloc(bool, function.nodes.len) else null;
    defer if (known) |items| allocator.free(items);
    const root = function.nodes[function.return_node];
    var latch = body;
    var next_acc: jit.ir.VReg = undefined;
    if (root.op == .if_u32) {
        const cond = function.nodes[root.lhs];
        try emitRange(&f, body, mask, &params, values, function, 0, root.lhs, known, hoisted);
        const yes = try f.addBlock("loop.true");
        const no = try f.addBlock("loop.false");
        latch = try f.addBlock("loop.latch");
        next_acc = f.newVReg();
        f.blocks.items[latch].params = try f.alloc().dupe(jit.ir.VReg, &.{next_acc});
        const lhs = if (known != null and !known.?[cond.lhs]) try low32(&f, body, mask, values[cond.lhs]) else values[cond.lhs];
        const rhs = if (known != null and !known.?[cond.rhs]) try low32(&f, body, mask, values[cond.rhs]) else values[cond.rhs];
        try f.emit(body, .{ .cbr = .{ .cond = comparison(cond.op), .a = lhs, .b = rhs, .then = yes, .@"else" = no } });
        try emitRange(&f, yes, mask, &params, values, function, root.lhs + 1, root.rhs + 1, known, hoisted);
        try f.emit(yes, .{ .bra = .{ .target = latch, .args = try f.alloc().dupe(jit.ir.VReg, &.{values[root.rhs]}) } });
        try emitRange(&f, no, mask, &params, values, function, root.rhs + 1, root.immediate + 1, known, hoisted);
        try f.emit(no, .{ .bra = .{ .target = latch, .args = try f.alloc().dupe(jit.ir.VReg, &.{values[root.immediate]}) } });
    } else {
        try emitRange(&f, body, mask, &params, values, function, 0, function.nodes.len, known, hoisted);
        next_acc = values[function.return_node];
    }
    const next_index = f.newVReg();
    try f.emit(latch, .{ .arith = .{ .op = .add, .dst = next_index, .a = index, .b = one } });
    try f.emit(latch, .{ .bra = .{ .target = header, .args = try f.alloc().dupe(jit.ir.VReg, &.{ next_index, next_acc }) } });
    const result = if (policy != .every_op) try low32(&f, exit, mask, acc) else acc;
    try f.emit(exit, .{ .ret = result });
    if (f.blocks.items.len != loop.block_count) return error.InvalidLoopCfg;
    return .{ .native = try finish(allocator, &f) };
}

/// V9 and V10 integer body on i64 registers. Every value is canonical: I32 sign-extended, U32
/// zero-extended. Signed 64-bit division and comparison are therefore exact for both types.
const IntegerEmitter = struct {
    f: *jit.ir.Func,
    block: u32,
    function: *const bridge_integer.Function,
    values: []jit.ir.VReg,

    fn constant(self: *IntegerEmitter, value: i64) !jit.ir.VReg {
        const dst = self.f.newVReg();
        try self.f.emit(self.block, .{ .@"const" = .{ .dst = dst, .imm = value } });
        return dst;
    }

    fn arith(self: *IntegerEmitter, op: jit.ir.Arith, a: jit.ir.VReg, b: jit.ir.VReg) !jit.ir.VReg {
        const dst = self.f.newVReg();
        try self.f.emit(self.block, .{ .arith = .{ .op = op, .dst = dst, .a = a, .b = b } });
        return dst;
    }

    fn canonical(self: *IntegerEmitter, ty: bridge_integer.Type, value: jit.ir.VReg) !jit.ir.VReg {
        if (ty == .u32) return self.arith(.@"and", value, try self.constant(std.math.maxInt(u32)));
        const shift = try self.constant(32);
        return self.arith(.sar, try self.arith(.shl, value, shift), shift);
    }

    /// Ends the current block. The body continues where `value != trap`.
    fn raiseIfEqual(self: *IntegerEmitter, value: jit.ir.VReg, trap: i64, kind: bridge_integer.Raise, node: usize) !void {
        const expected = try self.constant(trap);
        const raise = try self.f.addBlock("raise");
        const safe = try self.f.addBlock("safe");
        try self.f.emit(self.block, .{ .cbr = .{ .cond = .eq, .a = value, .b = expected, .then = raise, .@"else" = safe } });
        self.block = raise;
        const status = try self.constant(@bitCast(@as(u64, kind.status(node)) << 32));
        try self.f.emit(raise, .{ .ret = status });
        self.block = safe;
    }

    fn emit(self: *IntegerEmitter, start: usize, end: usize) !void {
        for (self.function.nodes[start..end], start..) |node, i| {
            self.values[i] = switch (node.op) {
                .param => try self.canonical(.i32, node.lhs),
                .constant => try self.constant(if (node.ty == .i32) @as(i32, @bitCast(node.immediate)) else node.immediate),
                .cast => try self.canonical(node.ty, self.values[node.lhs]),
                .add => try self.canonical(node.ty, try self.arith(.add, self.values[node.lhs], self.values[node.rhs])),
                .sub => try self.canonical(node.ty, try self.arith(.sub, self.values[node.lhs], self.values[node.rhs])),
                .mul => try self.canonical(node.ty, try self.arith(.mul, self.values[node.lhs], self.values[node.rhs])),
                .div => blk: {
                    try self.raiseIfEqual(self.values[node.rhs], 0, .div_zero, i);
                    const quotient = try self.arith(.sdiv, self.values[node.lhs], self.values[node.rhs]);
                    // INT_MIN / -1 is the only I32 quotient outside I32.
                    if (node.ty == .i32) try self.raiseIfEqual(quotient, 1 << 31, .div_overflow, i);
                    break :blk quotient;
                },
                .mod => blk: {
                    try self.raiseIfEqual(self.values[node.rhs], 0, .mod_zero, i);
                    break :blk try self.arith(.srem, self.values[node.lhs], self.values[node.rhs]);
                },
                .shl, .shr => blk: {
                    const count = try self.arith(.@"and", self.values[node.rhs], try self.constant(31));
                    if (node.op == .shl) break :blk try self.canonical(node.ty, try self.arith(.shl, self.values[node.lhs], count));
                    break :blk try self.arith(if (node.ty == .i32) .sar else .shr, self.values[node.lhs], count);
                },
                // `branch` consumes a comparison; compileIntegerPair and emitTree the arms.
                .lt, .le, .gt, .ge, .eq, .ne, .@"if" => return error.UnsupportedNativeIr,
            };
        }
    }

    /// Ends the current block with the comparison `condition`, whose operands are already emitted.
    /// The body continues in the true arm; the result is the block of the false arm.
    fn branch(self: *IntegerEmitter, condition: bridge_integer.Node) !u32 {
        const yes = try self.f.addBlock("if.true");
        const no = try self.f.addBlock("if.false");
        try self.f.emit(self.block, .{ .cbr = .{
            .cond = switch (condition.op) {
                .lt => .lt,
                .le => .le,
                .gt => .gt,
                .ge => .ge,
                .eq => .eq,
                .ne => .ne,
                else => return error.UnsupportedNativeIr,
            },
            .a = self.values[condition.lhs],
            .b = self.values[condition.rhs],
            .then = yes,
            .@"else" = no,
        } });
        self.block = yes;
        return no;
    }

    fn jump(self: *IntegerEmitter, target: u32, value: jit.ir.VReg) !void {
        try self.f.emit(self.block, .{ .bra = .{ .target = target, .args = try self.f.alloc().dupe(jit.ir.VReg, &.{value}) } });
    }

    /// V10: the subtree that ends at `index`. The arms of a conditional pass their value to the join
    /// block as its parameter, so it can be an operand.
    fn emitTree(self: *IntegerEmitter, index: u32) !void {
        const node = self.function.nodes[index];
        switch (node.op) {
            .param, .constant => {},
            .cast => try self.emitTree(node.lhs),
            .@"if" => {
                const condition = self.function.nodes[node.lhs];
                try self.emitTree(condition.lhs);
                try self.emitTree(condition.rhs);
                const no = try self.branch(condition);
                const join = try self.f.addBlock("if.join");
                self.values[index] = self.f.newVReg();
                self.f.blocks.items[join].params = try self.f.alloc().dupe(jit.ir.VReg, &.{self.values[index]});
                try self.emitTree(node.rhs);
                try self.jump(join, self.values[node.rhs]);
                self.block = no;
                try self.emitTree(node.immediate);
                try self.jump(join, self.values[node.immediate]);
                self.block = join;
                return;
            },
            else => {
                try self.emitTree(node.lhs);
                try self.emitTree(node.rhs);
            },
        }
        try self.emit(index, index + 1);
    }

    fn ret(self: *IntegerEmitter, node: u32) !void {
        const result = try self.canonical(.u32, self.values[node]);
        try self.f.emit(self.block, .{ .ret = result });
    }
};

/// V9 and V10 scalar. Call it with `Executable.evalPacked`.
pub fn compileIntegerPair(allocator: std.mem.Allocator, function: *const bridge_integer.Function) !Executable {
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.UnsupportedHost;
    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.name = "zdas_integer_i32_pair";
    f.params = 2;
    f.num_vregs = 2;
    const values = try allocator.alloc(jit.ir.VReg, function.nodes.len);
    defer allocator.free(values);
    var emitter: IntegerEmitter = .{ .f = &f, .block = try f.addBlock("entry"), .function = function, .values = values };
    const root = function.nodes[function.return_node];
    if (function.nested) {
        try emitter.emitTree(function.return_node);
        try emitter.ret(function.return_node);
    } else if (root.op == .@"if") {
        const condition = function.nodes[root.lhs];
        try emitter.emit(0, root.lhs);
        const no = try emitter.branch(condition);
        try emitter.emit(root.lhs + 1, root.rhs + 1);
        try emitter.ret(root.rhs);
        emitter.block = no;
        try emitter.emit(root.rhs + 1, root.immediate + 1);
        try emitter.ret(root.immediate);
    } else {
        try emitter.emit(0, function.nodes.len);
        try emitter.ret(function.return_node);
    }
    return finish(allocator, &f);
}
