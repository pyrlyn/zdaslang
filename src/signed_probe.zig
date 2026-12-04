//! V6 real-source differential signed arithmetic checks; strict providers.
const std = @import("std");
const c = @import("bridge_c");
const llvm = @import("llvm_c");
const bridge = @import("bridge.zig");
const lowering = @import("lowering.zig");
const options = @import("provider_options");
const zjit = if (options.zjit_enabled) @import("zjit_provider.zig") else struct {};
const names = [_][*c]const u8{ "signed_add", "signed_affine", "signed_lt", "signed_le", "signed_gt", "signed_ge", "signed_eq", "signed_ne" };
const State = struct { allocator: std.mem.Allocator, consumed: usize = 0, checks: usize = 0 };

fn oracle(name: []const u8, a: i32, b: i32) !i32 {
    if (std.mem.eql(u8, name, "signed_add")) return a +% b;
    if (std.mem.eql(u8, name, "signed_affine")) return ((a +% b) *% -3) -% b;
    const cond = if (std.mem.eql(u8, name, "signed_lt")) a < b else if (std.mem.eql(u8, name, "signed_le")) a <= b else if (std.mem.eql(u8, name, "signed_gt")) (a +% 1) > b else if (std.mem.eql(u8, name, "signed_ge")) a >= b else if (std.mem.eql(u8, name, "signed_eq")) a == b else if (std.mem.eql(u8, name, "signed_ne")) a != b else return error.UnknownName;
    return if (cond) a +% (b *% 3) else (a -% b) *% 5;
}
fn check(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailure;
}
fn compare(state: *State, name: []const u8, raw: *const c.zdas_function_v1, cases: []const c.zdas_eval_pair_i32_v6) !void {
    var fun = try bridge.ingestSigned(state.allocator, raw);
    defer fun.deinit(state.allocator);
    var jit: llvm.LLVMOrcLLJITRef = null;
    try check(llvm.LLVMOrcCreateLLJIT(&jit, null));
    defer check(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var owned = true;
    defer if (owned) llvm.LLVMContextDispose(ctx);
    const mod = llvm.LLVMModuleCreateWithNameInContext("signed_v6", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    try lowering.addFunction(state.allocator, ctx, mod, "signed", &fun);
    if (llvm.LLVMCountBasicBlocks(llvm.LLVMGetNamedFunction(mod, "signed")) != @as(u32, if (fun.nodes[fun.return_node].op == .if_i32) 3 else 1)) return error.BadCfg;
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
    try check(llvm.LLVMOrcLLJITLookup(jit, &address, "signed"));
    if (address == 0) return error.InvalidAddress;
    const call: *const fn (i32, i32) callconv(.c) i32 = @ptrFromInt(@as(usize, @intCast(address)));
    const native = if (options.zjit_enabled) try zjit.compileSignedPair(state.allocator, &fun) else {};
    defer if (options.zjit_enabled) native.deinit();
    for (cases) |sample| {
        const expected = try oracle(name, sample.a, sample.b);
        if (sample.result != expected or call(sample.a, sample.b) != expected) return error.SignedParityMismatch;
        if (options.zjit_enabled and try native.evalSigned(sample.a, sample.b) != expected) return error.SignedZjitMismatch;
    }
    state.consumed += 1;
    state.checks += cases.len;
    std.debug.print("{s}: {d} stock/independent/LLVM{s} signed cases PASS\n", .{ name, cases.len, if (options.zjit_enabled) "/ZJIT" else "" });
}
fn consume(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_function_v1, cases: [*c]const c.zdas_eval_pair_i32_v6, count: u32) callconv(.c) c_int {
    if (user == null or name == null or raw == null or cases == null or count != 52) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    compare(state, std.mem.span(name), @ptrCast(raw), cases[0..count]) catch |err| {
        std.debug.print("signed consumer: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedModeRootScript;
    const valid = std.mem.eql(u8, args[1], "valid");
    const refused = [2][*c]const u8{ "signed_ok", args[1].ptr };
    const chosen: []const [*c]const u8 = if (valid) &names else &refused;
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    var state: State = .{ .allocator = init.arena.allocator() };
    var diag: [1024]u8 = @splat(0);
    const status = c.zdas_frontend_signed_probe_v6(args[2].ptr, args[3].ptr, chosen.ptr, @intCast(chosen.len), consume, &state, &diag, diag.len);
    std.debug.print("signed V6 status {d}: {s}\n", .{ status, std.mem.sliceTo(&diag, 0) });
    if (valid) {
        if (status != c.ZDAS_FRONTEND_OK or state.consumed != names.len or state.checks != names.len * 52) return error.SignedProofFailed;
    } else if (status != c.ZDAS_FRONTEND_EXPORT_REFUSED or state.consumed != 0) return error.SignedRefusalFailed;
}
