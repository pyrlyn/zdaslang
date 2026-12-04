//! Release benchmark host for two exact source-derived V3 kernels. The timed
//! path does not run the stock interpreter or an arithmetic oracle; the Python
//! driver validates every checksum independently after each process.
const std = @import("std");
const c = @import("bridge_c");
const loop = @import("bridge_loop.zig");
const options = @import("benchmark_options");
const llvm = if (options.use_llvm) @import("llvm_c") else struct {};
const lowering = if (options.use_llvm) @import("lowering.zig") else struct {};
const zjit = if (!options.use_llvm) @import("zjit_provider.zig") else struct {};
const provider = if (options.use_llvm) "llvm" else "zjit";

const State = struct {
    allocator: std.mem.Allocator,
    slots: [2]?loop.Loop = .{ null, null },
    fn deinit(self: *State) void {
        for (&self.slots) |*slot| if (slot.*) |*item| item.deinit(self.allocator);
    }
};
const names = [_][*c]const u8{ "scalar_loop", "branch_loop" };
const labels = [_][]const u8{ "scalar", "branch" };
const symbols = [_][*:0]const u8{ "zdas_bench_scalar", "zdas_bench_branch" };
fn now() u64 {
    return c.zdas_loop_now_ns_v3();
}

fn consume(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_loop_v3) callconv(.c) c_int {
    if (user == null or name == null or raw == null) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    const text = std.mem.span(name);
    const idx: usize = if (std.mem.eql(u8, text, "scalar_loop")) 0 else if (std.mem.eql(u8, text, "branch_loop")) 1 else return 1;
    if (state.slots[idx] != null) return 1;
    var owned = loop.ingest(state.allocator, @ptrCast(raw)) catch return 1;
    if (owned.block_count != @as(u32, if (idx == 0) c.ZDAS_LOOP_SCALAR_BLOCKS else c.ZDAS_LOOP_BRANCH_BLOCKS)) {
        owned.deinit(state.allocator);
        return 1;
    }
    state.slots[idx] = owned;
    return 0;
}

fn phase(name: []const u8, nanos: u64) void {
    std.debug.print("ZDAS_OWN_PHASE|{s}|{d}\n", .{ name, nanos });
}
fn output(kind: []const u8, batch: u32, elapsed: u64, result: u32) void {
    std.debug.print("ZDAS_BENCH|{s}|{d}|{d}|{d}\n", .{ kind, batch, elapsed, result });
}
fn orcError(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("LLVM: {s}\n", .{msg});
    return error.LlvmFailure;
}
fn verify(mod: llvm.LLVMModuleRef) !void {
    var msg: [*c]u8 = null;
    defer if (msg != null) llvm.LLVMDisposeMessage(msg);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &msg) != 0) {
        std.debug.print("LLVM verifier: {s}\n", .{msg});
        return error.InvalidModule;
    }
}
fn runLlvm(state: *State) !void {
    const setup = now();
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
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
    const codegen_tm = llvm.LLVMCreateTargetMachine(target, triple, cpu, features, llvm.LLVMCodeGenLevelAggressive, llvm.LLVMRelocPIC, llvm.LLVMCodeModelDefault);
    if (codegen_tm == null) return error.TargetMachine;
    const builder = llvm.LLVMOrcCreateLLJITBuilder();
    llvm.LLVMOrcLLJITBuilderSetJITTargetMachineBuilder(builder, llvm.LLVMOrcJITTargetMachineBuilderCreateFromTargetMachine(codegen_tm));
    var jit: llvm.LLVMOrcLLJITRef = null;
    try orcError(llvm.LLVMOrcCreateLLJIT(&jit, builder));
    var dispose_jit = true;
    defer if (dispose_jit) orcError(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var ctx_owned = true;
    defer if (ctx_owned) llvm.LLVMContextDispose(ctx);
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdas_loop_bench", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    const setup_ns = now() - setup;
    const ir_start = now();
    for (&state.slots, symbols) |*slot, symbol| try lowering.addLoop(state.allocator, ctx, mod, symbol, &slot.*.?);
    try verify(mod);
    const ir_ns = now() - ir_start;
    const pass_start = now();
    const pb = llvm.LLVMCreatePassBuilderOptions();
    defer llvm.LLVMDisposePassBuilderOptions(pb);
    llvm.LLVMPassBuilderOptionsSetLoopVectorization(pb, 1);
    llvm.LLVMPassBuilderOptionsSetSLPVectorization(pb, 1);
    llvm.LLVMPassBuilderOptionsSetLoopUnrolling(pb, 1);
    try orcError(llvm.LLVMRunPasses(mod, "default<O3>", tm, pb));
    try verify(mod);
    const opt_ns = now() - pass_start;
    const install_start = now();
    const thread_ctx = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    ctx_owned = false;
    defer llvm.LLVMOrcDisposeThreadSafeContext(thread_ctx);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, thread_ctx);
    mod_owned = false;
    try orcError(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    const Call = *const fn (u32, i32) callconv(.c) u32;
    var calls: [2]Call = undefined;
    for (&calls, symbols) |*call, symbol| {
        var address: llvm.LLVMOrcExecutorAddress = 0;
        try orcError(llvm.LLVMOrcLLJITLookup(jit, &address, symbol));
        if (address == 0) return error.InvalidAddress;
        call.* = @ptrFromInt(@as(usize, @intCast(address)));
    }
    const install_ns = now() - install_start;
    const ready_ns = now() - setup;
    phase("provider_setup_ns", setup_ns);
    phase("lower_ns", ir_ns);
    phase("optimize_ns", opt_ns);
    phase("install_ns", install_ns);
    phase("provider_ready_ns", ready_ns);
    std.debug.print("ZDAS_OWN_TIER|llvm|2\n", .{});
    for (0..8) |r| {
        const seed = 123456789 + @as(u32, @intCast(r));
        for (calls, labels) |call, kind| {
            const t = now();
            const result = call(seed, 100000);
            const elapsed = now() - t;
            output(kind, @intCast(r), elapsed, result);
        }
    }
    dispose_jit = false;
    try orcError(llvm.LLVMOrcDisposeLLJIT(jit));
}
// AOT feasibility only: exact same verified source-derived V3 pair; do not
// include stock runtime/Context wrappers in this pure C-callable object.
fn emitAot(state: *State, path: [*c]const u8) !void {
    var start = now();
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    const triple = llvm.LLVMGetDefaultTargetTriple();
    defer llvm.LLVMDisposeMessage(triple);
    const cpu = llvm.LLVMGetHostCPUName();
    defer llvm.LLVMDisposeMessage(cpu);
    const features = llvm.LLVMGetHostCPUFeatures();
    defer llvm.LLVMDisposeMessage(features);
    var target: llvm.LLVMTargetRef = null;
    var msg: [*c]u8 = null;
    defer if (msg != null) llvm.LLVMDisposeMessage(msg);
    if (llvm.LLVMGetTargetFromTriple(triple, &target, &msg) != 0 or target == null) return error.UnsupportedTarget;
    const tm = llvm.LLVMCreateTargetMachine(target, triple, cpu, features, llvm.LLVMCodeGenLevelAggressive, llvm.LLVMRelocPIC, llvm.LLVMCodeModelDefault);
    if (tm == null) return error.TargetMachine;
    defer llvm.LLVMDisposeTargetMachine(tm);
    const layout = llvm.LLVMCreateTargetDataLayout(tm);
    defer llvm.LLVMDisposeTargetData(layout);
    const layout_text = llvm.LLVMCopyStringRepOfTargetData(layout);
    defer llvm.LLVMDisposeMessage(layout_text);
    const ctx = llvm.LLVMContextCreate();
    defer llvm.LLVMContextDispose(ctx);
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdas_source_aot_probe", ctx);
    defer llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, triple);
    llvm.LLVMSetDataLayout(mod, layout_text);
    phase("aot_target_ns", now() - start);
    start = now();
    for (&state.slots, symbols) |*slot, symbol| try lowering.addLoop(state.allocator, ctx, mod, symbol, &slot.*.?);
    try verify(mod);
    phase("aot_lower_ns", now() - start);
    start = now();
    const pb = llvm.LLVMCreatePassBuilderOptions();
    defer llvm.LLVMDisposePassBuilderOptions(pb);
    llvm.LLVMPassBuilderOptionsSetLoopVectorization(pb, 1);
    llvm.LLVMPassBuilderOptionsSetSLPVectorization(pb, 1);
    llvm.LLVMPassBuilderOptionsSetLoopUnrolling(pb, 1);
    try orcError(llvm.LLVMRunPasses(mod, "default<O3>", tm, pb));
    try verify(mod);
    phase("aot_optimize_ns", now() - start);
    start = now();
    var emit_msg: [*c]u8 = null;
    defer if (emit_msg != null) llvm.LLVMDisposeMessage(emit_msg);
    if (llvm.LLVMTargetMachineEmitToFile(tm, mod, path, llvm.LLVMObjectFile, &emit_msg) != 0) {
        if (emit_msg != null) std.debug.print("AOT object: {s}\n", .{emit_msg});
        return error.ObjectEmission;
    }
    phase("aot_emit_ns", now() - start);
    std.debug.print("ZDAS_AOT_OBJECT|2\n", .{});
}

fn runZjit(state: *State, mode: []const u8) !void {
    const dumping = std.mem.startsWith(u8, mode, "dump-");
    const label = if (dumping) mode[5..] else mode;
    const policy: zjit.MaskPolicy = if (std.mem.eql(u8, label, "every-op")) .every_op else if (std.mem.eql(u8, label, "observation-only")) .observation_only else if (std.mem.eql(u8, label, "observation-hoisted")) .observation_hoisted else return error.UnknownMaskPolicy;
    const start = now();
    const scalar = try zjit.compileLoopWithPolicy(state.allocator, &state.slots[0].?, policy);
    defer scalar.deinit();
    const branch = try zjit.compileLoopWithPolicy(state.allocator, &state.slots[1].?, policy);
    defer branch.deinit();
    const ready_ns = now() - start;
    phase("provider_ready_ns", ready_ns);
    const Call = *const fn (i64, i64) callconv(.c) i64;
    const calls = [_]Call{ scalar.native.mapping.ptr(Call), branch.native.mapping.ptr(Call) };
    std.debug.print("ZDAS_OWN_CODE|{d}|{d}\nZDAS_OWN_TIER|zjit|2\n", .{ scalar.native.code_bytes, branch.native.code_bytes });
    std.debug.print("ZDAS_MASK_POLICY|{s}\n", .{@tagName(policy)});
    if (dumping) {
        // Exact initialized code prefix; no addresses or unrelated memory.
        for ([_]zjit.Executable{ scalar.native, branch.native }, labels) |item, name| {
            std.debug.print("ZDAS_NATIVE_HEX|{s}|", .{name});
            for (item.mapping.mem[0..item.code_bytes]) |byte| std.debug.print("{x:0>2}", .{byte});
            std.debug.print("\n", .{});
        }
    }

    for (0..8) |r| {
        const seed = 123456789 + @as(u32, @intCast(r));
        for (calls, labels) |call, kind| {
            const t = now();
            const result = call(seed, 100000);
            const elapsed = now() - t;
            if (result < 0 or result > std.math.maxInt(u32)) return error.NonCanonicalResult;
            output(kind, @intCast(r), elapsed, @intCast(result));
        }
    }
}
pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const aot = options.use_llvm and args.len == 5 and std.mem.eql(u8, args[3], "--emit-object");
    if (!aot and args.len != 3 and (options.use_llvm or args.len != 4)) return error.ExpectedRootScript;
    var state: State = .{ .allocator = allocator };
    defer state.deinit();
    var timing: c.zdas_loop_prepare_times_v3 = std.mem.zeroes(c.zdas_loop_prepare_times_v3);
    var diag: [1024]u8 = @splat(0);
    const t = now();
    const status = c.zdas_frontend_loop_prepare_v3(args[1].ptr, args[2].ptr, &names, names.len, consume, &state, &timing, &diag, diag.len);
    const frontend_total = now() - t;
    if (status != c.ZDAS_FRONTEND_OK or state.slots[0] == null or state.slots[1] == null) {
        std.debug.print("{s}: prepare status {d}: {s}\n", .{ provider, status, std.mem.sliceTo(&diag, 0) });
        return error.FrontendPrepareFailed;
    }
    phase("frontend_total_ns", frontend_total);
    phase("frontend_init_ns", timing.initialize_ns);
    phase("frontend_compile_ns", timing.frontend_ns);
    phase("export_ns", timing.export_ns);
    phase("ingest_ns", timing.callback_ns);
    phase("frontend_shutdown_ns", timing.shutdown_ns);
    if (options.use_llvm) {
        if (aot) try emitAot(&state, args[4].ptr) else try runLlvm(&state);
    } else try runZjit(&state, if (args.len == 4) args[3] else "observation-only");
}
