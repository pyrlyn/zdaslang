//! V7 real-source differential floating arithmetic checks; strict providers.
const std = @import("std");
const c = @import("bridge_c");
const llvm = @import("llvm_c");
const bridge = @import("bridge.zig");
const lowering = @import("lowering.zig");
const options = @import("provider_options");
const config = @import("float_options");
const FP = if (config.double) f64 else f32;
const Bits = if (config.double) u64 else u32;
const Case = if (config.double) c.zdas_eval_pair_f64_v8 else c.zdas_eval_pair_f32_v7;
const zjit = if (options.zjit_enabled) @import("zjit_provider.zig") else struct {};
const arithmetic = if (config.double) [_][*c]const u8{ "dp_add", "dp_sub", "dp_mul", "dp_affine" } else [_][*c]const u8{ "fp_add", "fp_sub", "fp_mul", "fp_affine" };
const predicates = if (config.double) [_][*c]const u8{ "dp_eq", "dp_ne", "dp_lt", "dp_le", "dp_gt", "dp_ge" } else [_][*c]const u8{ "fp_eq", "fp_ne", "fp_lt", "fp_le", "fp_gt", "fp_ge" };
const State = struct { allocator: std.mem.Allocator, consumed: usize = 0, checks: usize = 0 };

fn oracle(name: []const u8, a: FP, b: FP) !FP {
    if (name.len < 3) return error.UnknownName;
    const op = name[3..];
    if (std.mem.eql(u8, op, "add")) return a + b;
    if (std.mem.eql(u8, op, "sub")) return a - b;
    if (std.mem.eql(u8, op, "mul")) return a * b;
    if (std.mem.eql(u8, op, "affine")) {
        @setFloatMode(.strict);
        const product = a * b;
        return product + b;
    }
    const cond = if (std.mem.eql(u8, op, "eq")) a == b else if (std.mem.eql(u8, op, "ne")) a != b else if (std.mem.eql(u8, op, "lt")) a < b else if (std.mem.eql(u8, op, "le")) a <= b else if (std.mem.eql(u8, op, "gt")) a > b else if (std.mem.eql(u8, op, "ge")) a >= b else return error.UnknownName;
    return if (cond) 1 else 2;
}
fn same(a: Bits, b: Bits) bool {
    // Classification for independent language expression; actual stock/native
    // raw bit comparison is separate below, never silently accepted.
    return a == b or (std.math.isNan(@as(FP, @bitCast(a))) and std.math.isNan(@as(FP, @bitCast(b))));
}
fn check(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailure;
}
fn compare(state: *State, name: []const u8, raw: *const c.zdas_function_v1, cases: []const Case) !void {
    var fun = if (config.double) try bridge.ingestDouble(state.allocator, raw) else try bridge.ingestFloat(state.allocator, raw);
    defer fun.deinit(state.allocator);
    var jit: llvm.LLVMOrcLLJITRef = null;
    try check(llvm.LLVMOrcCreateLLJIT(&jit, null));
    defer check(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var owned = true;
    defer if (owned) llvm.LLVMContextDispose(ctx);
    const mod = llvm.LLVMModuleCreateWithNameInContext("float_v7", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    try lowering.addFunction(state.allocator, ctx, mod, "floatkernel", &fun);
    if (llvm.LLVMCountBasicBlocks(llvm.LLVMGetNamedFunction(mod, "floatkernel")) != @as(u32, if (fun.nodes[fun.return_node].op.isConditional()) 3 else 1)) return error.BadCfg;
    var msg: [*c]u8 = null;
    defer if (msg != null) llvm.LLVMDisposeMessage(msg);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &msg) != 0) return error.InvalidModule;
    const tc = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    owned = false;
    defer llvm.LLVMOrcDisposeThreadSafeContext(tc);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, tc);
    mod_owned = false;
    try check(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    var address: llvm.LLVMOrcExecutorAddress = 0;
    try check(llvm.LLVMOrcLLJITLookup(jit, &address, "floatkernel"));
    if (address == 0) return error.InvalidAddress;
    const call: *const fn (FP, FP) callconv(.c) FP = @ptrFromInt(@as(usize, @intCast(address)));
    const native = if (options.zjit_enabled) try zjit.compileFloatPair(state.allocator, &fun) else {};
    defer if (options.zjit_enabled) native.deinit();
    for (cases) |sample| {
        const a: FP = @bitCast(sample.a_bits);
        const b: FP = @bitCast(sample.b_bits);
        const expected: Bits = @bitCast(try oracle(name, a, b));
        if (!same(sample.result_bits, expected) or @as(Bits, @bitCast(call(a, b))) != sample.result_bits) return error.FloatParityMismatch;
        if (options.zjit_enabled and @as(Bits, @bitCast(native.mapping.ptr(@TypeOf(call))(a, b))) != sample.result_bits) return error.FloatZjitMismatch;
    }
    state.consumed += 1;
    state.checks += cases.len;
    std.debug.print("{s}: {d} stock/independent/LLVM{s} float raw-bit cases PASS\n", .{ name, cases.len, if (options.zjit_enabled) "/ZJIT" else "" });
}
fn consume(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_function_v1, cases: [*c]const Case, count: u32) callconv(.c) c_int {
    if (user == null or name == null or raw == null or cases == null or count != 256) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    compare(state, std.mem.span(name), @ptrCast(raw), cases[0..count]) catch |err| {
        std.debug.print("float consumer: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedModeRootScript;
    const arith = std.mem.eql(u8, args[1], "arithmetic");
    const cmp = std.mem.eql(u8, args[1], "predicates");
    const refused = [2][*c]const u8{ if (config.double) "dp_ok" else "fp_ok", args[1].ptr };
    const chosen: []const [*c]const u8 = if (arith) &arithmetic else if (cmp) &predicates else &refused;
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    var state: State = .{ .allocator = init.arena.allocator() };
    var diag: [1024]u8 = @splat(0);
    const status = if (config.double) c.zdas_frontend_double_probe_v8(args[2].ptr, args[3].ptr, chosen.ptr, @intCast(chosen.len), consume, &state, &diag, diag.len) else c.zdas_frontend_float_probe_v7(args[2].ptr, args[3].ptr, chosen.ptr, @intCast(chosen.len), consume, &state, &diag, diag.len);
    std.debug.print("float {s} status {d}: {s}\n", .{ if (config.double) "V8" else "V7", status, std.mem.sliceTo(&diag, 0) });
    if (arith or cmp) {
        if (status != c.ZDAS_FRONTEND_OK or state.consumed != chosen.len or state.checks != chosen.len * 256) return error.FloatProofFailed;
    } else if (status != c.ZDAS_FRONTEND_EXPORT_REFUSED or state.consumed != 0) return error.FloatRefusalFailed;
}
