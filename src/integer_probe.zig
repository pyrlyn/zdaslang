//! V9 and V10 real-source differential checks: results, raise kinds and raise positions of the stock
//! interpreter against an independent oracle and both strict providers.
const std = @import("std");
const c = @import("bridge_c");
const llvm = @import("llvm_c");
const bridge = @import("bridge_integer.zig");
const lowering = @import("lowering.zig");
const options = @import("provider_options");
const zjit = if (options.zjit_enabled) @import("zjit_provider.zig") else struct {};
const division = [_][*c]const u8{ "int_div", "int_mod", "int_order", "int_lazy", "int_arms", "int_const", "uint_div", "uint_mod" };
const bits = [_][*c]const u8{ "int_shl", "int_shr", "int_shift_mix", "uint_shl", "uint_shr", "uint_sum", "uint_less", "uint_const" };
const nested = [_][*c]const u8{ "nest_arm", "nest_operand", "nest_condition", "nest_early", "nest_chain", "nest_uint", "nest_deep", "nest_guard" };
const State = struct { allocator: std.mem.Allocator, consumed: usize = 0, checks: usize = 0, raises: usize = 0 };

const RaiseError = error{ DivZero, DivOverflow, ModZero };

fn div(a: i32, b: i32) RaiseError!i32 {
    if (b == 0) return error.DivZero;
    if (a == std.math.minInt(i32) and b == -1) return error.DivOverflow;
    return @divTrunc(a, b);
}
fn mod(a: i32, b: i32) RaiseError!i32 {
    if (b == 0) return error.ModZero;
    return if (b == -1) 0 else @rem(a, b);
}
fn shl(a: u32, b: i32) i32 {
    return @bitCast(a << @truncate(@as(u32, @bitCast(b))));
}
fn shr(a: i32, b: i32) i32 {
    return a >> @truncate(@as(u32, @bitCast(b)));
}
fn oracle(name: []const u8, a: i32, b: i32) (RaiseError || error{UnknownName})!i32 {
    const ua: u32 = @bitCast(a);
    const ub: u32 = @bitCast(b);
    const Name = enum { int_div, int_mod, int_order, int_lazy, int_arms, int_const, uint_div, uint_mod, int_shl, int_shr, int_shift_mix, uint_shl, uint_shr, uint_sum, uint_less, uint_const, nest_arm, nest_operand, nest_condition, nest_early, nest_chain, nest_uint, nest_deep, nest_guard };
    return switch (std.meta.stringToEnum(Name, name) orelse return error.UnknownName) {
        .int_div => div(a, b),
        .int_mod => mod(a, b),
        .int_order => (try div(a, b)) +% (try mod(b, a)),
        .int_lazy => if (b != 0) div(a, b) else a,
        .int_arms => if (try div(a, 3) > try mod(b, 7)) mod(a, b +% 1) else div(b, a -% 5),
        .int_const => (try div(a, -3)) +% (try mod(b, 5)),
        .uint_div => if (ub == 0) error.DivZero else @bitCast(ua / ub),
        .uint_mod => if (ub == 0) error.ModZero else @bitCast(ua % ub),
        .int_shl, .uint_shl => shl(ua, b),
        .int_shr => shr(a, b),
        .int_shift_mix => shr(shl(ua, b), b +% 1) *% 3 -% a,
        .uint_shr => @bitCast(ua >> @truncate(ub)),
        .uint_sum => @bitCast(ua +% ub *% 4000000000),
        .uint_less => if (ua < ub) a -% 1 else shr(b, 1),
        .uint_const => @as(i32, @bitCast(ua *% 3 / 7)) +% shl(ub, 35 - 32),
        .nest_arm => if (a < b and a < 0) div(a, b) else b,
        .nest_operand => @min(a, b) *% 3 +% (if (b != 0) try mod(a, b) else 7),
        .nest_condition => if ((if (a < 0) 0 -% a else a) > (if (b < 0) try div(100, b) else b)) div(a, b -% 5) else b,
        .nest_early => if (b == 0) a else if (a == b) 1 else (try div(a, b)) +% (try mod(b, a)),
        .nest_chain => if (a > 0) shl(ua, b) else if (a == 0) div(b, a) else if (b < 0) div(a, b) else mod(a, b),
        .nest_uint => blk: {
            const divisor = if (a != 0) 3 else ub;
            break :blk if (divisor == 0) error.DivZero else @bitCast(@min(ua, ub) / divisor);
        },
        .nest_deep => {
            if (a < -30) return 1;
            if (a < -5) return div(b, a + 7);
            if (a < 0) return if (b >= 0) 3 else if (a == -1) div(b, a) else 2;
            if (a < 5) return if (b < a) 4 else mod(b, a);
            if (a <= 30) return 6;
            return if (b > 0) div(a, b) else 5;
        },
        .nest_guard => if (b == 0) a >> 1 else if (a == 0) 0 -% b else (try div(b, a)) +% (try div(a, b)),
    };
}
fn expectedRaise(err: RaiseError) bridge.Raise {
    return switch (err) {
        error.DivZero => .div_zero,
        error.DivOverflow => .div_overflow,
        error.ModZero => .mod_zero,
    };
}

fn check(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailure;
}

/// Compare one stock outcome with the independent oracle and with a native outcome. The native
/// raise names a node; its recorded position must be the one the interpreter reported.
fn compareOutcome(function: *const bridge.Function, sample: c.zdas_eval_pair_i32_v9, expected: RaiseError!i32, native: bridge.Outcome) !void {
    if (expected) |value| {
        if (sample.raise != c.ZDAS_RAISE_NONE or sample.result != value) return error.StockOracleMismatch;
        if (native != .value or native.value != value) return error.NativeResultMismatch;
    } else |err| {
        const kind = expectedRaise(err);
        if (sample.raise != @backingInt(kind)) return error.StockOracleMismatch;
        if (native != .raised or native.raised.kind != kind) return error.NativeRaiseMismatch;
        const node = function.nodes[native.raised.node];
        if (node.line != sample.line or node.column != sample.column) return error.RaisePositionMismatch;
    }
}

fn compare(state: *State, name: []const u8, raw: *const c.zdas_function_v1, cases: []const c.zdas_eval_pair_i32_v9) !void {
    var fun = try bridge.ingest(state.allocator, raw);
    defer fun.deinit(state.allocator);
    var jit: llvm.LLVMOrcLLJITRef = null;
    try check(llvm.LLVMOrcCreateLLJIT(&jit, null));
    defer check(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var owned = true;
    defer if (owned) llvm.LLVMContextDispose(ctx);
    const mod_ref = llvm.LLVMModuleCreateWithNameInContext("integer_v9", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(mod_ref);
    llvm.LLVMSetTarget(mod_ref, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod_ref, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    const shape: []const u8 = if (fun.nested) "V10" else "V9";
    try lowering.addInteger(state.allocator, ctx, mod_ref, "integer", &fun);
    var msg: [*c]u8 = null;
    defer if (msg != null) llvm.LLVMDisposeMessage(msg);
    if (llvm.LLVMVerifyModule(mod_ref, llvm.LLVMReturnStatusAction, &msg) != 0) return error.InvalidModule;
    const tc = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    owned = false;
    defer llvm.LLVMOrcDisposeThreadSafeContext(tc);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod_ref, tc);
    mod_owned = false;
    try check(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    var address: llvm.LLVMOrcExecutorAddress = 0;
    try check(llvm.LLVMOrcLLJITLookup(jit, &address, "integer"));
    if (address == 0) return error.InvalidAddress;
    const call: *const fn (i64, i64) callconv(.c) u64 = @ptrFromInt(@as(usize, @intCast(address)));
    const native = if (options.zjit_enabled) try zjit.compileIntegerPair(state.allocator, &fun) else {};
    defer if (options.zjit_enabled) native.deinit();
    var raises: usize = 0;
    for (cases) |sample| {
        const expected: RaiseError!i32 = oracle(name, sample.a, sample.b) catch |err| switch (err) {
            error.UnknownName => return error.UnknownName,
            else => |raise| raise,
        };
        errdefer std.debug.print("{s}({d}, {d})\n", .{ name, sample.a, sample.b });
        try compareOutcome(&fun, sample, expected, try fun.unpack(call(sample.a, sample.b)));
        if (options.zjit_enabled) try compareOutcome(&fun, sample, expected, try fun.unpack(native.evalPacked(sample.a, sample.b)));
        if (sample.raise != c.ZDAS_RAISE_NONE) raises += 1;
    }
    if (fun.nested != std.mem.startsWith(u8, name, "nest_")) return error.UnexpectedRecordVersion;
    state.consumed += 1;
    state.checks += cases.len;
    state.raises += raises;
    std.debug.print("{s}: {d} stock/independent/LLVM{s} integer {s} cases PASS, {d} of them raise\n", .{ name, cases.len, if (options.zjit_enabled) "/ZJIT" else "", shape, raises });
}
fn consume(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_function_v1, cases: [*c]const c.zdas_eval_pair_i32_v9, count: u32) callconv(.c) c_int {
    if (user == null or name == null or raw == null or cases == null or count != c.ZDAS_INTEGER_CASES_V9) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    compare(state, std.mem.span(name), @ptrCast(raw), cases[0..count]) catch |err| {
        std.debug.print("integer consumer: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedModeRootScript;
    const divides = std.mem.eql(u8, args[1], "division");
    const nests = std.mem.eql(u8, args[1], "nested");
    const valid = divides or nests or std.mem.eql(u8, args[1], "bits");
    const refused = [2][*c]const u8{ "int_ok", args[1].ptr };
    const chosen: []const [*c]const u8 = if (divides) &division else if (nests) &nested else if (valid) &bits else &refused;
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    var state: State = .{ .allocator = init.arena.allocator() };
    var diag: [1024]u8 = @splat(0);
    const status = c.zdas_frontend_integer_probe_v9(args[2].ptr, args[3].ptr, chosen.ptr, @intCast(chosen.len), consume, &state, &diag, diag.len);
    std.debug.print("integer V9 status {d}: {s}\n", .{ status, std.mem.sliceTo(&diag, 0) });
    if (valid) {
        if (status != c.ZDAS_FRONTEND_OK or state.consumed != chosen.len or state.checks != chosen.len * c.ZDAS_INTEGER_CASES_V9) return error.IntegerProofFailed;
        if ((state.raises != 0) != (divides or nests)) return error.IntegerRaiseCoverage;
    } else if (status != c.ZDAS_FRONTEND_EXPORT_REFUSED or state.consumed != 0) return error.IntegerRefusalFailed;
}
