//! Release timing lane: actual stock Context-installed native kernels,
//! interpreted source main/driver. No warmup interpreter oracle in this
//! process; separate functional dispatch proof and independent Python checks.
const std = @import("std");
const c = @import("bridge_c");
const bridge_loop = @import("bridge_loop.zig");
const options = @import("benchmark_options");
const llvm = if (options.use_llvm) @import("llvm_c") else struct {};
const lowering = if (options.use_llvm) @import("lowering.zig") else struct {};
const zjit = if (!options.use_llvm) @import("zjit_provider.zig") else struct {};
const Native = if (options.use_llvm) llvm.LLVMOrcLLJITRef else ?zjit.LoopExecutable;

const State = struct {
    allocator: std.mem.Allocator,
    entries: [2]Native = @splat(null),
    count: usize = 0,
    fn deinit(self: *State) void {
        for (self.entries) |entry| if (entry != null) {
            if (options.use_llvm) check(llvm.LLVMOrcDisposeLLJIT(entry)) catch @panic("ORC release failed") else entry.?.deinit();
        };
    }
};
fn check(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const message = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(message);
    std.debug.print("ORC: {s}\n", .{message});
    return error.LlvmFailure;
}
fn validate(mod: llvm.LLVMModuleRef) !void {
    var message: [*c]u8 = null;
    defer if (message != null) llvm.LLVMDisposeMessage(message);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &message) != 0) return error.InvalidModule;
}
fn compileLlvm(state: *State, loop: *const bridge_loop.Loop) !c.zdas_dispatch_entry_v4 {
    const triple = llvm.LLVMGetDefaultTargetTriple();
    defer llvm.LLVMDisposeMessage(triple);
    const cpu = llvm.LLVMGetHostCPUName();
    defer llvm.LLVMDisposeMessage(cpu);
    const features = llvm.LLVMGetHostCPUFeatures();
    defer llvm.LLVMDisposeMessage(features);
    var target: llvm.LLVMTargetRef = null;
    var err: [*c]u8 = null;
    defer if (err != null) llvm.LLVMDisposeMessage(err);
    if (llvm.LLVMGetTargetFromTriple(triple, &target, &err) != 0 or target == null) return error.UnsupportedTarget;
    const tm = llvm.LLVMCreateTargetMachine(target, triple, cpu, features, llvm.LLVMCodeGenLevelAggressive, llvm.LLVMRelocPIC, llvm.LLVMCodeModelDefault);
    if (tm == null) return error.TargetMachine;
    defer llvm.LLVMDisposeTargetMachine(tm);
    const codegen = llvm.LLVMCreateTargetMachine(target, triple, cpu, features, llvm.LLVMCodeGenLevelAggressive, llvm.LLVMRelocPIC, llvm.LLVMCodeModelDefault);
    if (codegen == null) return error.TargetMachine;
    const builder = llvm.LLVMOrcCreateLLJITBuilder();
    llvm.LLVMOrcLLJITBuilderSetJITTargetMachineBuilder(builder, llvm.LLVMOrcJITTargetMachineBuilderCreateFromTargetMachine(codegen));
    var jit: llvm.LLVMOrcLLJITRef = null;
    try check(llvm.LLVMOrcCreateLLJIT(&jit, builder));
    errdefer check(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var ctx_owned = true;
    defer if (ctx_owned) llvm.LLVMContextDispose(ctx);
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdas_context_bench", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    try lowering.addLoop(state.allocator, ctx, mod, "zdas_native", loop);
    try validate(mod);
    const pb = llvm.LLVMCreatePassBuilderOptions();
    defer llvm.LLVMDisposePassBuilderOptions(pb);
    llvm.LLVMPassBuilderOptionsSetLoopVectorization(pb, 1);
    llvm.LLVMPassBuilderOptionsSetSLPVectorization(pb, 1);
    llvm.LLVMPassBuilderOptionsSetLoopUnrolling(pb, 1);
    try check(llvm.LLVMRunPasses(mod, "default<O3>", tm, pb));
    try validate(mod);
    const tctx = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    ctx_owned = false;
    defer llvm.LLVMOrcDisposeThreadSafeContext(tctx);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, tctx);
    mod_owned = false;
    try check(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    var address: llvm.LLVMOrcExecutorAddress = 0;
    try check(llvm.LLVMOrcLLJITLookup(jit, &address, "zdas_native"));
    if (address == 0) return error.InvalidAddress;
    state.entries[state.count] = jit;
    return .{ .abi_version = c.ZDAS_DISPATCH_V4, .entry_abi = c.ZDAS_NATIVE_LOOP_I32, .address = @intCast(address) };
}
fn buildUnit(state: *State, name: []const u8, raw: *const c.zdas_dispatch_unit_v4) !c.zdas_dispatch_entry_v4 {
    if (raw.abi_version != c.ZDAS_DISPATCH_V4 or raw.struct_size != @sizeOf(c.zdas_dispatch_unit_v4) or raw.signature != c.ZDAS_DISPATCH_LOOP or raw.reserved != 0 or raw.scalar != null or raw.loop == null or state.count >= 2) return error.InvalidUnit;
    const expected = if (state.count == 0) "scalar_loop" else "branch_loop";
    if (!std.mem.eql(u8, name, expected)) return error.WrongFunction;
    var loop = try bridge_loop.ingest(state.allocator, @ptrCast(raw.loop));
    defer loop.deinit(state.allocator);
    if (loop.id != raw.function_id) return error.InvalidIdentity;
    const entry = if (options.use_llvm) try compileLlvm(state, &loop) else blk: {
        const code = try zjit.compileLoop(state.allocator, &loop);
        const Call = *const fn (i64, i64) callconv(.c) i64;
        state.entries[state.count] = code;
        break :blk c.zdas_dispatch_entry_v4{ .abi_version = c.ZDAS_DISPATCH_V4, .entry_abi = c.ZDAS_NATIVE_WIDE_I64, .address = @intFromPtr(code.native.mapping.ptr(Call)) };
    };
    state.count += 1;
    return entry;
}
fn build(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_dispatch_unit_v4, out: [*c]c.zdas_dispatch_entry_v4) callconv(.c) c_int {
    if (user == null or name == null or raw == null or out == null) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    out.* = buildUnit(state, std.mem.span(name), @ptrCast(raw)) catch |err| {
        std.debug.print("context benchmark build: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}
pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 3) return error.ExpectedRootScript;
    if (options.use_llvm) {
        if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    }
    var state: State = .{ .allocator = allocator };
    defer state.deinit();
    var summary: c.zdas_dispatch_summary_v4 = std.mem.zeroes(c.zdas_dispatch_summary_v4);
    var times: c.zdas_dispatch_times_v4 = std.mem.zeroes(c.zdas_dispatch_times_v4);
    var diag: [1024]u8 = @splat(0);
    const status = c.zdas_frontend_dispatch_bench_v4(args[1].ptr, args[2].ptr, build, &state, &summary, &times, &diag, diag.len);
    if (status != c.ZDAS_FRONTEND_OK or state.count != 2 or summary.requested != 2 or summary.eligible != 2 or summary.fallback != 0 or summary.build_calls != 2 or summary.installed != 2 or summary.restored != 2 or summary.wrapper_calls != 16 or summary.caller_checks != 16 or summary.native_eval_checks != 0 or summary.native_invoke_checks != 0 or summary.restored_checks != 0 or summary.cmres_checks != 0) {
        std.debug.print("timed Context dispatch failed: {d}: {s}\n", .{ status, std.mem.sliceTo(&diag, 0) });
        return error.ContextBenchmarkFailed;
    }
    inline for (.{ "initialize_ns", "frontend_ns", "export_ns", "simulate_ns", "provider_ns", "install_ns", "caller_ns", "restore_ns", "shutdown_ns" }) |name| {
        std.debug.print("ZDAS_CONTEXT_PHASE|{s}|{d}\n", .{ name, @field(times, name) });
    }
    std.debug.print("ZDAS_CONTEXT_TIER|{s}|2|2|16\n", .{if (options.use_llvm) "llvm" else "zjit"});
}
