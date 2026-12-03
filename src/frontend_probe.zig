//! Pinned frontend experiment: consume a genuine post-analysis snapshot and
//! compare a plain C-callable ORC function with the upstream interpreter.
const std = @import("std");
const llvm = @import("llvm_c");
const c = @import("bridge_c");
const bridge = @import("bridge.zig");
const lowering = @import("lowering.zig");
const options = @import("provider_options");
const zjit = if (options.zjit_enabled) @import("zjit_provider.zig") else struct {};

const State = struct {
    allocator: std.mem.Allocator,
    consumed: usize = 0,
    checks: usize = 0,
    zjit_checks: usize = 0,
    branch_mode: bool = false,
    comparators: u8 = 0,
};

fn checkOrc(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailed;
}

fn buildModule(state: *State, jit: llvm.LLVMOrcLLJITRef, ctx: llvm.LLVMContextRef, snapshot: *const bridge.Function) !llvm.LLVMModuleRef {
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdaslang_frontend_probe", ctx);
    errdefer llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    try lowering.addFunction(state.allocator, ctx, mod, "zdas_frontend_scalar_v1", snapshot);
    if (snapshot.version == c.ZDAS_BRIDGE_V2) {
        // Check emitted pre-optimization CFG shape, not just output parity:
        // three blocks, a real conditional branch and two separate returns.
        const fun = llvm.LLVMGetNamedFunction(mod, "zdas_frontend_scalar_v1");
        if (llvm.LLVMCountBasicBlocks(fun) != 3) return error.InvalidConditionalCfg;
        const entry = llvm.LLVMGetFirstBasicBlock(fun);
        const terminator = llvm.LLVMGetBasicBlockTerminator(entry);
        if (terminator == null or llvm.LLVMGetInstructionOpcode(terminator) != llvm.LLVMBr or llvm.LLVMGetNumSuccessors(terminator) != 2) return error.InvalidConditionalCfg;
        const yes = llvm.LLVMGetSuccessor(terminator, 0);
        const no = llvm.LLVMGetSuccessor(terminator, 1);
        if (yes == null or no == null or yes == no or yes == entry or no == entry) return error.InvalidConditionalCfg;
        const yes_term = llvm.LLVMGetBasicBlockTerminator(yes);
        const no_term = llvm.LLVMGetBasicBlockTerminator(no);
        if (yes_term == null or no_term == null or llvm.LLVMGetInstructionOpcode(yes_term) != llvm.LLVMRet or llvm.LLVMGetInstructionOpcode(no_term) != llvm.LLVMRet) return error.InvalidConditionalCfg;
    }
    var message: [*c]u8 = null;
    defer if (message != null) llvm.LLVMDisposeMessage(message);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &message) != 0) {
        std.debug.print("IR verification: {s}\n", .{message});
        return error.InvalidModule;
    }
    return mod;
}

fn expectedResult(name: []const u8, a: u32, b: u32) !u32 {
    if (std.mem.eql(u8, name, "zdas_add_u32")) return a +% b;
    if (std.mem.eql(u8, name, "zdas_affine_u32")) return ((a +% b) *% 3) -% b;
    const condition = if (std.mem.eql(u8, name, "zdas_ult_u32")) a < b else if (std.mem.eql(u8, name, "zdas_ule_u32")) a <= b else if (std.mem.eql(u8, name, "zdas_ugt_u32")) (a +% 1) > b else if (std.mem.eql(u8, name, "zdas_uge_u32")) a >= b else if (std.mem.eql(u8, name, "zdas_eq_u32")) a == b else if (std.mem.eql(u8, name, "zdas_ne_u32")) a != b else return error.UnknownFixture;
    return if (condition) a +% (b *% 3) else (a -% b) *% 5;
}

fn compare(state: *State, name: []const u8, raw: *const c.zdas_function_v1, cases: []const c.zdas_eval_pair_v1) !void {
    var snapshot = try bridge.ingestVersioned(state.allocator, raw);
    defer snapshot.deinit(state.allocator);
    if (snapshot.parameters.len != 2 or cases.len != c.ZDAS_FRONTEND_CASES_V1) return error.InvalidFrontendFixture;
    if (state.branch_mode) {
        if (snapshot.version != c.ZDAS_BRIDGE_V2) return error.ExpectedConditionalV2;
        const root = snapshot.nodes[snapshot.return_node];
        const op = snapshot.nodes[root.lhs].op;
        const bit: u3 = switch (op) {
            .cmp_ult => 0,
            .cmp_ule => 1,
            .cmp_ugt => 2,
            .cmp_uge => 3,
            .cmp_eq => 4,
            .cmp_ne => 5,
            else => return error.ExpectedComparison,
        };
        state.comparators |= @as(u8, 1) << bit;
    } else if (snapshot.version != c.ZDAS_BRIDGE_V1) return error.ExpectedV1;
    var jit: llvm.LLVMOrcLLJITRef = null;
    try checkOrc(llvm.LLVMOrcCreateLLJIT(&jit, null));
    var dispose_needed = true;
    defer if (dispose_needed) {
        checkOrc(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    };
    const ctx = llvm.LLVMContextCreate();
    const mod = buildModule(state, jit, ctx, &snapshot) catch |err| {
        llvm.LLVMContextDispose(ctx);
        return err;
    };
    const thread_ctx = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    defer llvm.LLVMOrcDisposeThreadSafeContext(thread_ctx);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, thread_ctx);
    try checkOrc(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    var address: llvm.LLVMOrcExecutorAddress = 0;
    try checkOrc(llvm.LLVMOrcLLJITLookup(jit, &address, "zdas_frontend_scalar_v1"));
    if (address == 0) return error.InvalidAddress;
    const call: *const fn (u32, u32) callconv(.c) u32 = @ptrFromInt(@as(usize, @intCast(address)));
    for (cases) |sample| {
        // Also check this particular fixture's arithmetic; a mutually wrong
        // interpretation in both paths must not silently pass the fixture.
        const expected = try expectedResult(name, sample.a, sample.b);
        const native = call(sample.a, sample.b);
        if (sample.result != expected or native != sample.result) {
            std.debug.print("{s}({d},{d}): interpreter={d} native={d} expected={d}\n", .{ name, sample.a, sample.b, sample.result, native, expected });
            return error.ParityMismatch;
        }
    }
    dispose_needed = false;
    try checkOrc(llvm.LLVMOrcDisposeLLJIT(jit));
    if (options.zjit_enabled) {
        // Independently compile this *same* analyzed snapshot with native ZJIT.
        // An opt-in native provider failure fails the probe, never falls back.
        const executable = try zjit.compilePair(state.allocator, &snapshot);
        defer executable.deinit();
        for (cases) |sample| {
            if (try executable.eval(sample.a, sample.b) != sample.result) return error.ZjitParityMismatch;
        }
        state.zjit_checks += cases.len;
        std.debug.print("{s}: ZJIT native {d} bytes, {d} interpreter parity checks (PASS)\n", .{ name, executable.code_bytes, cases.len });
    }
    state.consumed += 1;
    state.checks += cases.len;
    std.debug.print("{s}: {d} analyzed nodes, {d} interpreter/native comparisons (PASS)\n", .{ name, snapshot.nodes.len, cases.len });
}

fn consume(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_function_v1, cases: [*c]const c.zdas_eval_pair_v1, count: u32) callconv(.c) c_int {
    if (user == null or name == null or raw == null or cases == null or count != c.ZDAS_FRONTEND_CASES_V1) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    compare(state, std.mem.span(name), @ptrCast(raw), cases[0..count]) catch |err| {
        std.debug.print("frontend consumer: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 4) return error.ExpectedModeRootScript;
    const memory_linear = std.mem.eql(u8, args[1], "memory-linear");
    const memory_persistent = std.mem.eql(u8, args[1], "memory-persistent");
    if (memory_linear or memory_persistent) {
        var diagnostic: [1024]u8 = @splat(0);
        const status = c.zdas_frontend_memory_probe_v1(args[2].ptr, args[3].ptr, @intFromBool(memory_persistent), &diagnostic, diagnostic.len);
        std.debug.print("memory status {d}: {s}\n", .{ status, std.mem.sliceTo(&diagnostic, 0) });
        if (status != c.ZDAS_FRONTEND_OK) return error.MemoryOracleFailed;
        return;
    }
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    const valid = std.mem.eql(u8, args[1], "valid");
    const invalid = std.mem.eql(u8, args[1], "invalid");
    const unsupported = std.mem.eql(u8, args[1], "unsupported");
    const memory_refusal = std.mem.eql(u8, args[1], "memory-refusal");
    const branch = std.mem.eql(u8, args[1], "branch");
    const branch_v1_refusal = std.mem.eql(u8, args[1], "branch-v1-refusal");
    const nested_refusal = std.mem.eql(u8, args[1], "nested-refusal");
    const effect_refusal = std.mem.eql(u8, args[1], "effect-refusal");
    if (!valid and !invalid and !unsupported and !memory_refusal and !branch and !branch_v1_refusal and !nested_refusal and !effect_refusal) return error.UnknownMode;
    const valid_names = [_][*c]const u8{ "zdas_add_u32", "zdas_affine_u32" };
    const invalid_names = [_][*c]const u8{"zdas_invalid_u32"};
    const unsupported_names = [_][*c]const u8{"zdas_unsupported_u32"};
    const memory_names = [_][*c]const u8{"zdas_memory_checksum"};
    const branch_names = [_][*c]const u8{ "zdas_ult_u32", "zdas_ule_u32", "zdas_ugt_u32", "zdas_uge_u32", "zdas_eq_u32", "zdas_ne_u32" };
    const v1_refusal_names = [_][*c]const u8{"zdas_ult_u32"};
    const nested_names = [_][*c]const u8{ "zdas_supported_before_refusal", "zdas_nested_refusal" };
    const effect_names = [_][*c]const u8{ "zdas_supported_before_refusal", "zdas_effect_refusal" };
    const names: []const [*c]const u8 = if (valid) &valid_names else if (invalid) &invalid_names else if (memory_refusal) &memory_names else if (branch) &branch_names else if (branch_v1_refusal) &v1_refusal_names else if (nested_refusal) &nested_names else if (effect_refusal) &effect_names else &unsupported_names;
    var state: State = .{ .allocator = allocator, .branch_mode = branch };
    var diagnostic: [1024]u8 = @splat(0);
    const status = if (branch or nested_refusal or effect_refusal)
        c.zdas_frontend_probe_v2(args[2].ptr, args[3].ptr, names.ptr, @intCast(names.len), consume, &state, &diagnostic, diagnostic.len)
    else
        c.zdas_frontend_probe_v1(args[2].ptr, args[3].ptr, names.ptr, @intCast(names.len), consume, &state, &diagnostic, diagnostic.len);
    std.debug.print("frontend status {d}: {s}\n", .{ status, std.mem.sliceTo(&diagnostic, 0) });
    if (valid or branch) {
        if (status != c.ZDAS_FRONTEND_OK or state.consumed != names.len or state.checks != names.len * c.ZDAS_FRONTEND_CASES_V1) return error.FrontendParityFailed;
        if (options.zjit_enabled and state.zjit_checks != names.len * c.ZDAS_FRONTEND_CASES_V1) return error.ZjitParityFailed;
        if (branch) {
            if (state.comparators != 0x3f) return error.MissingComparisonCoverage;
            std.debug.print("V2: all six typed unsigned/equality predicates; conditional CFG gates and parity passed\n", .{});
        }
    } else {
        const expected = if (invalid) c.ZDAS_FRONTEND_COMPILE_FAILED else c.ZDAS_FRONTEND_EXPORT_REFUSED;
        if (status != expected or state.consumed != 0) return error.FrontendRefusalFailed;
        std.debug.print("{s}: no native consumer called (PASS)\n", .{args[1]});
    }
}
