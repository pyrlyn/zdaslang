//! Functional C++ Context installation rail. Zig owns native mappings until
//! the synchronous adapter returns (after restoring/destroying its Context).
const std = @import("std");
const c = @import("bridge_c");
const llvm = @import("llvm_c");
const bridge = @import("bridge.zig");
const bridge_loop = @import("bridge_loop.zig");
const lowering = @import("lowering.zig");
const options = @import("provider_options");
const zjit = if (options.zjit_enabled) @import("zjit_provider.zig") else struct {};
const Native = if (options.zjit_enabled) zjit.Executable else void;

const State = struct {
    allocator: std.mem.Allocator,
    use_zjit: bool,
    fail_second: bool,
    calls: usize = 0,
    owned: usize = 0,
    orc: [8]llvm.LLVMOrcLLJITRef = @splat(null),
    native: [8]?Native = @splat(null),

    fn deinit(self: *State) !void {
        // C++ already restored/destroyed its private Context. No published
        // function can point at these mappings now, including failure paths.
        var dispose_failed = false;
        for (self.orc) |jit| if (jit != null) {
            checkOrc(llvm.LLVMOrcDisposeLLJIT(jit)) catch {
                dispose_failed = true;
            };
        };
        if (options.zjit_enabled) for (&self.native) |*item| if (item.*) |code| code.deinit();
        if (dispose_failed) return error.OrcDisposeFailed;
    }
};

fn checkOrc(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailed;
}

fn compileOrc(state: *State, scalar: ?*const bridge.Function, loop: ?*const bridge_loop.Loop) !c.zdas_dispatch_entry_v4 {
    if ((scalar == null) == (loop == null)) return error.InvalidUnit;
    var jit: llvm.LLVMOrcLLJITRef = null;
    try checkOrc(llvm.LLVMOrcCreateLLJIT(&jit, null));
    errdefer checkOrc(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var ctx_owned = true;
    defer if (ctx_owned) llvm.LLVMContextDispose(ctx);
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdas_context_dispatch", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    if (scalar) |func| try lowering.addFunction(state.allocator, ctx, mod, "zdas_native", func) else try lowering.addLoop(state.allocator, ctx, mod, "zdas_native", loop.?);
    var message: [*c]u8 = null;
    defer if (message != null) llvm.LLVMDisposeMessage(message);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &message) != 0) return error.InvalidModule;
    const thread_ctx = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    ctx_owned = false;
    defer llvm.LLVMOrcDisposeThreadSafeContext(thread_ctx);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, thread_ctx);
    mod_owned = false;
    try checkOrc(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    var address: llvm.LLVMOrcExecutorAddress = 0;
    try checkOrc(llvm.LLVMOrcLLJITLookup(jit, &address, "zdas_native"));
    if (address == 0) return error.InvalidAddress;
    state.orc[state.owned] = jit;
    state.owned += 1;
    return .{ .abi_version = c.ZDAS_DISPATCH_V4, .entry_abi = if (scalar != null) c.ZDAS_NATIVE_PAIR_U32 else c.ZDAS_NATIVE_LOOP_I32, .address = @intCast(address) };
}

fn compileNative(state: *State, scalar: ?*const bridge.Function, loop: ?*const bridge_loop.Loop) !c.zdas_dispatch_entry_v4 {
    if (!state.use_zjit) return compileOrc(state, scalar, loop);
    if (options.zjit_enabled) {
        const executable = if (scalar) |func| try zjit.compilePair(state.allocator, func) else (try zjit.compileLoop(state.allocator, loop.?)).native;
        // Explicit i64 ABI; the C++ thunk handles either zero/sign extension.
        const Call = *const fn (i64, i64) callconv(.c) i64;
        const address = @intFromPtr(executable.mapping.ptr(Call));
        state.native[state.owned] = executable;
        state.owned += 1;
        return .{ .abi_version = c.ZDAS_DISPATCH_V4, .entry_abi = c.ZDAS_NATIVE_WIDE_I64, .address = address };
    }
    return error.ZjitNotBuilt;
}

fn buildUnit(state: *State, unit: *const c.zdas_dispatch_unit_v4) !c.zdas_dispatch_entry_v4 {
    if (unit.abi_version != c.ZDAS_DISPATCH_V4 or unit.struct_size != @sizeOf(c.zdas_dispatch_unit_v4) or unit.reserved != 0) return error.InvalidUnit;
    if (state.owned >= 8) return error.SlotLimit;
    state.calls += 1;
    if (state.fail_second and state.calls == 2) return error.IntentionalBuildFailure;
    if (unit.signature == c.ZDAS_DISPATCH_PAIR and unit.scalar != null and unit.loop == null) {
        const raw: *const c.zdas_function_v1 = @ptrCast(unit.scalar);
        var function = try bridge.ingestVersioned(state.allocator, raw);
        defer function.deinit(state.allocator);
        if (unit.function_id != function.id or function.parameters.len != 2) return error.InvalidUnit;
        return compileNative(state, &function, null);
    }
    if (unit.signature == c.ZDAS_DISPATCH_LOOP and unit.loop != null and unit.scalar == null) {
        const raw: *const c.zdas_loop_v3 = @ptrCast(unit.loop);
        var loop = try bridge_loop.ingest(state.allocator, raw);
        defer loop.deinit(state.allocator);
        if (unit.function_id != loop.id) return error.InvalidUnit;
        return compileNative(state, null, &loop);
    }
    return error.InvalidSignature;
}
fn build(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_dispatch_unit_v4, entry: [*c]c.zdas_dispatch_entry_v4) callconv(.c) c_int {
    if (user == null or name == null or raw == null or entry == null) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    entry.* = buildUnit(state, @ptrCast(raw)) catch |err| {
        std.debug.print("dispatch build {s}: {s}\n", .{ std.mem.span(name), @errorName(err) });
        return 1;
    };
    return 0;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 5) return error.ExpectedProviderModeRootScript;
    const use_zjit = std.mem.eql(u8, args[1], "zjit");
    if ((!use_zjit and !std.mem.eql(u8, args[1], "llvm")) or (use_zjit and !options.zjit_enabled)) return error.UnknownProvider;
    const loop = std.mem.eql(u8, args[2], "loop");
    const hybrid = std.mem.eql(u8, args[2], "hybrid");
    const strict_refusal = std.mem.eql(u8, args[2], "strict-refusal");
    const fail_second = std.mem.eql(u8, args[2], "build-failure");
    if (!loop and !hybrid and !strict_refusal and !fail_second) return error.UnknownMode;
    if (!use_zjit and (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0)) return error.UnsupportedHost;
    const pair_names = [_][*c]const u8{ "zdas_add_u32", "zdas_affine_u32", "zdas_runtime_branch", "zdas_runtime_fallback" };
    const loop_names = [_][*c]const u8{ "scalar_loop", "branch_loop" };
    const names: []const [*c]const u8 = if (loop) &loop_names else if (fail_second) pair_names[0..3] else &pair_names;
    var state: State = .{ .allocator = allocator, .use_zjit = use_zjit, .fail_second = fail_second };
    var dispose_needed = true;
    defer if (dispose_needed) state.deinit() catch {};
    var summary: c.zdas_dispatch_summary_v4 = std.mem.zeroes(c.zdas_dispatch_summary_v4);
    var diagnostic: [1024]u8 = @splat(0);
    const status = c.zdas_frontend_dispatch_probe_v4(args[3].ptr, args[4].ptr, if (loop) c.ZDAS_DISPATCH_LOOP else c.ZDAS_DISPATCH_PAIR, if (hybrid) c.ZDAS_DISPATCH_HYBRID else c.ZDAS_DISPATCH_STRICT, names.ptr, @intCast(names.len), build, &state, &summary, &diagnostic, diagnostic.len);
    std.debug.print("dispatch {s}/{s} status {d}: {s}\n", .{ args[1], args[2], status, std.mem.sliceTo(&diagnostic, 0) });
    if (strict_refusal) {
        if (status != c.ZDAS_FRONTEND_EXPORT_REFUSED or summary.build_calls != 0 or summary.installed != 0 or state.owned != 0) return error.PartialStrictPublication;
    } else if (fail_second) {
        if (status != c.ZDAS_FRONTEND_CONSUMER_FAILED or summary.build_calls != 2 or summary.installed != 0 or state.owned != 1) return error.PartialProviderPublication;
    } else {
        if (status != c.ZDAS_FRONTEND_OK or summary.requested != names.len or summary.eligible != state.owned or summary.build_calls != state.calls or summary.installed != state.owned or summary.restored != summary.installed) return error.DispatchProbeFailed;
        if (loop) {
            if (summary.installed != 2 or summary.fallback != 0 or summary.native_eval_checks != 132 or summary.native_invoke_checks != 132 or summary.fallback_checks != 0 or summary.cmres_checks != 2 or summary.caller_checks != 16 or summary.wrapper_calls != 282 or summary.restored_checks != 132) return error.LoopDispatchAccounting;
        } else if (summary.installed != 3 or summary.fallback != 1 or summary.native_eval_checks != 156 or summary.native_invoke_checks != 156 or summary.fallback_checks != 104 or summary.cmres_checks != 3 or summary.caller_checks != 52 or summary.wrapper_calls != 471 or summary.restored_checks != 208) return error.PairDispatchAccounting;
    }
    std.debug.print("dispatch counts: requested={d} eligible={d} fallback={d} builds={d} installed={d} eval={d} invoke={d} fallback_checks={d} cmres={d} caller={d} wrapper_calls={d} restored={d} restored_checks={d}\n", .{
        summary.requested, summary.eligible, summary.fallback, summary.build_calls, summary.installed, summary.native_eval_checks, summary.native_invoke_checks, summary.fallback_checks, summary.cmres_checks, summary.caller_checks, summary.wrapper_calls, summary.restored, summary.restored_checks,
    });
    dispose_needed = false;
    try state.deinit();
    std.debug.print("dispatch {s}/{s}: Context lifetime and result gates (PASS)\n", .{ args[1], args[2] });
}
