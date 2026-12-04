//! V3 functional proof against the original pinned Program. No timing or
//! Context installation claim; public U32/I32 ABI is explicit.
const std = @import("std");
const builtin = @import("builtin");
const llvm = @import("llvm_c");
const c = @import("bridge_c");
const bridge_loop = @import("bridge_loop.zig");
const lowering = @import("lowering.zig");
const options = @import("provider_options");
const zjit = if (options.zjit_enabled) @import("zjit_provider.zig") else struct {};

const State = struct {
    allocator: std.mem.Allocator,
    consumed: usize = 0,
    checks: usize = 0,
    zjit_checks: usize = 0,
    mask_boundary: bool = false,
    constant_cap: bool = false,
};

fn checkOrc(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailed;
}

fn checkCfg(fun: llvm.LLVMValueRef, loop: *const bridge_loop.Loop) !void {
    if (llvm.LLVMCountBasicBlocks(fun) != loop.block_count) return error.InvalidLoopCfg;
    const entry = llvm.LLVMGetFirstBasicBlock(fun);
    if (entry == null) return error.InvalidLoopCfg;
    const header = llvm.LLVMGetNextBasicBlock(entry);
    if (header == null) return error.InvalidLoopCfg;
    const body = llvm.LLVMGetNextBasicBlock(header);
    if (body == null) return error.InvalidLoopCfg;
    const exit = llvm.LLVMGetNextBasicBlock(body);
    const latch = if (loop.block_count == c.ZDAS_LOOP_BRANCH_BLOCKS) llvm.LLVMGetLastBasicBlock(fun) else body;
    if (entry == null or header == null or body == null or exit == null or latch == null) return error.InvalidLoopCfg;
    const index = llvm.LLVMGetFirstInstruction(header);
    if (index == null) return error.InvalidLoopCfg;
    const acc = llvm.LLVMGetNextInstruction(index);
    if (acc == null) return error.InvalidLoopCfg;
    const cmp = llvm.LLVMGetNextInstruction(acc);
    if (index == null or acc == null or cmp == null) return error.InvalidLoopCfg;
    for ([_]llvm.LLVMValueRef{ index, acc }) |phi| {
        if (llvm.LLVMGetInstructionOpcode(phi) != llvm.LLVMPHI or llvm.LLVMCountIncoming(phi) != 2 or
            llvm.LLVMGetIncomingBlock(phi, 0) != entry or llvm.LLVMGetIncomingBlock(phi, 1) != latch) return error.InvalidLoopCfg;
    }
    if (llvm.LLVMGetInstructionOpcode(cmp) != llvm.LLVMICmp or llvm.LLVMGetICmpPredicate(cmp) != llvm.LLVMIntSLT) return error.InvalidLoopCfg;
    const cond = llvm.LLVMGetBasicBlockTerminator(header);
    const back = llvm.LLVMGetBasicBlockTerminator(latch);
    const done = llvm.LLVMGetBasicBlockTerminator(exit);
    if (cond == null or back == null or done == null) return error.InvalidLoopCfg;
    if (llvm.LLVMGetInstructionOpcode(cond) != llvm.LLVMBr or llvm.LLVMGetNumSuccessors(cond) != 2 or
        llvm.LLVMGetSuccessor(cond, 0) != body or llvm.LLVMGetSuccessor(cond, 1) != exit or
        llvm.LLVMGetInstructionOpcode(back) != llvm.LLVMBr or llvm.LLVMGetNumSuccessors(back) != 1 or llvm.LLVMGetSuccessor(back, 0) != header or
        llvm.LLVMGetInstructionOpcode(done) != llvm.LLVMRet) return error.InvalidLoopCfg;
    if (loop.block_count == c.ZDAS_LOOP_BRANCH_BLOCKS) {
        const branch = llvm.LLVMGetBasicBlockTerminator(body);
        const merged = llvm.LLVMGetFirstInstruction(latch);
        if (branch == null or merged == null or llvm.LLVMGetInstructionOpcode(branch) != llvm.LLVMBr or
            llvm.LLVMGetNumSuccessors(branch) != 2 or llvm.LLVMGetInstructionOpcode(merged) != llvm.LLVMPHI or llvm.LLVMCountIncoming(merged) != 2 or
            llvm.LLVMGetIncomingBlock(merged, 0) != llvm.LLVMGetSuccessor(branch, 0) or llvm.LLVMGetIncomingBlock(merged, 1) != llvm.LLVMGetSuccessor(branch, 1)) return error.InvalidLoopCfg;
    }
}

fn buildModule(allocator: std.mem.Allocator, jit: llvm.LLVMOrcLLJITRef, ctx: llvm.LLVMContextRef, loop: *const bridge_loop.Loop) !llvm.LLVMModuleRef {
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdaslang_loop_probe", ctx);
    errdefer llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, llvm.LLVMOrcLLJITGetTripleString(jit));
    llvm.LLVMSetDataLayout(mod, llvm.LLVMOrcLLJITGetDataLayoutStr(jit));
    try lowering.addLoop(allocator, ctx, mod, "zdas_loop_v3", loop);
    try checkCfg(llvm.LLVMGetNamedFunction(mod, "zdas_loop_v3"), loop);
    var message: [*c]u8 = null;
    defer if (message != null) llvm.LLVMDisposeMessage(message);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &message) != 0) {
        std.debug.print("IR verification: {s}\n", .{message});
        return error.InvalidModule;
    }
    return mod;
}

fn oracle(name: []const u8, seed: u32, n: i32, mask_boundary: bool, constant_cap: bool) !u32 {
    const scalar = std.mem.eql(u8, name, "scalar_loop");
    if (!scalar and !std.mem.eql(u8, name, "branch_loop")) return error.UnknownFixture;
    // The independent fixture oracle bounds test work, not compiled semantics.
    if (n > 100000) return error.UnboundedOracleCase;
    if (n <= 0) return seed;
    var acc = seed;
    for (0..@as(usize, @intCast(n))) |i| {
        const index: u32 = @intCast(i);
        if (constant_cap and scalar) {
            acc = ((((acc *% 123456789) +% 987654321) *% 3123456789) +% 3987654321) *% 2654435761 +% index;
            continue;
        }
        if (mask_boundary) {
            acc = if (scalar) ((acc -% 0xffffffff) *% 0xfffffffb) +% index else if ((acc *% 0xfffffffb) +% index < index -% 0x80000000) ((acc -% index) *% 22695477) +% 1 else ((acc +% index) *% 1664525) +% 1013904223;
            continue;
        }
        acc = if (scalar or acc < 0x80000000) ((acc +% index) *% 1664525) +% 1013904223 else ((acc -% index) *% 22695477) +% 1;
    }
    return acc;
}

fn compare(state: *State, name: []const u8, raw: *const c.zdas_loop_v3, cases: []const c.zdas_loop_eval_v3) !void {
    var loop = try bridge_loop.ingest(state.allocator, raw);
    defer loop.deinit(state.allocator);
    const scalar = std.mem.eql(u8, name, "scalar_loop");
    if (loop.block_count != @as(u32, if (scalar) c.ZDAS_LOOP_SCALAR_BLOCKS else c.ZDAS_LOOP_BRANCH_BLOCKS)) return error.InvalidLoopFixture;
    var jit: llvm.LLVMOrcLLJITRef = null;
    try checkOrc(llvm.LLVMOrcCreateLLJIT(&jit, null));
    defer checkOrc(llvm.LLVMOrcDisposeLLJIT(jit)) catch {};
    const ctx = llvm.LLVMContextCreate();
    const mod = buildModule(state.allocator, jit, ctx, &loop) catch |err| {
        llvm.LLVMContextDispose(ctx);
        return err;
    };
    const thread_ctx = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    defer llvm.LLVMOrcDisposeThreadSafeContext(thread_ctx);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, thread_ctx);
    try checkOrc(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm));
    var address: llvm.LLVMOrcExecutorAddress = 0;
    try checkOrc(llvm.LLVMOrcLLJITLookup(jit, &address, "zdas_loop_v3"));
    if (address == 0) return error.InvalidAddress;
    const call: *const fn (u32, i32) callconv(.c) u32 = @ptrFromInt(@as(usize, @intCast(address)));
    var negatives: usize = 0;
    var long_cases: usize = 0;
    for (cases) |sample| {
        const expected = try oracle(name, sample.seed, sample.n, state.mask_boundary, state.constant_cap);
        if (sample.n <= 0) negatives += 1;
        if (sample.n == 100000) long_cases += 1;
        const native = call(sample.seed, sample.n);
        if (sample.result != expected or native != expected) {
            std.debug.print("{s}({d},{d}): stock={d} LLVM={d} expected={d}\n", .{ name, sample.seed, sample.n, sample.result, native, expected });
            return error.LoopParityMismatch;
        }
    }
    if (negatives != 28 or long_cases != 10) return error.IncompleteLoopFixture;
    if (options.zjit_enabled) {
        const native = try zjit.compileLoopWithPolicy(state.allocator, &loop, .observation_only);
        defer native.deinit();
        const baseline = try zjit.compileLoopWithPolicy(state.allocator, &loop, .every_op);
        defer baseline.deinit();
        const hoisted: ?zjit.LoopExecutable = if (builtin.cpu.arch == .aarch64) try zjit.compileLoopWithPolicy(state.allocator, &loop, .observation_hoisted) else null;
        defer if (hoisted) |item| item.deinit();
        for (cases) |sample| {
            const optimized_value = try native.eval(sample.seed, sample.n);
            const baseline_value = try baseline.eval(sample.seed, sample.n);
            if (optimized_value != sample.result or baseline_value != sample.result) return error.ZjitLoopParityMismatch;
            if (hoisted) |item| {
                if (try item.eval(sample.seed, sample.n) != sample.result) return error.ZjitHoistParityMismatch;
            }
        }
        if (state.constant_cap and scalar and hoisted != null) {
            // Five unique extra literals exceed the cap: exact old code, no partial preheader.
            const a = native.native;
            const b = hoisted.?.native;
            if (a.code_bytes != b.code_bytes or !std.mem.eql(u8, a.mapping.mem[0..a.code_bytes], b.mapping.mem[0..b.code_bytes])) return error.ConstantCapDidNotPreserveBaseline;
        }
        state.zjit_checks += cases.len;
        std.debug.print("{s}: ZJIT eager/observed/hoisted {d}/{d}/{d} bytes, policies {d} interpreter/independent-oracle checks (PASS)\n", .{ name, baseline.native.code_bytes, native.native.code_bytes, if (hoisted) |h| h.native.code_bytes else 0, cases.len });
    }
    state.consumed += 1;
    state.checks += cases.len;
    std.debug.print("{s}: V3 {d} body nodes, {d} CFG blocks, {d} stock/LLVM checks ({d} nonpositive, {d} 100k) (PASS)\n", .{ name, loop.body.nodes.len, loop.block_count, cases.len, negatives, long_cases });
}

fn consume(user: ?*anyopaque, name: [*c]const u8, raw: [*c]const c.zdas_loop_v3, cases: [*c]const c.zdas_loop_eval_v3, count: u32) callconv(.c) c_int {
    if (user == null or name == null or raw == null or cases == null or count != c.ZDAS_FRONTEND_LOOP_CASES_V3) return 1;
    const state: *State = @ptrCast(@alignCast(user.?));
    compare(state, std.mem.span(name), @ptrCast(raw), cases[0..count]) catch |err| {
        std.debug.print("V3 consumer failed: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 4) return error.ExpectedModeRootScript;
    const mask_boundary = std.mem.eql(u8, args[1], "mask-boundary");
    const constant_cap = std.mem.eql(u8, args[1], "constant-cap");
    const valid = std.mem.eql(u8, args[1], "valid") or mask_boundary or constant_cap;
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    const valid_names = [_][*c]const u8{ "scalar_loop", "branch_loop" };
    const refused_names = [_][*c]const u8{ "supported_loop", args[1].ptr };
    if (!valid and !(std.mem.eql(u8, args[1], "unsigned_bound") or std.mem.eql(u8, args[1], "nonzero_range") or std.mem.eql(u8, args[1], "arbitrary_signed_cast") or std.mem.eql(u8, args[1], "other_local") or std.mem.eql(u8, args[1], "effect_loop"))) return error.UnknownMode;
    const names = if (valid) &valid_names else &refused_names;
    var state: State = .{ .allocator = allocator, .mask_boundary = mask_boundary, .constant_cap = constant_cap };
    var diagnostic: [1024]u8 = @splat(0);
    const status = c.zdas_frontend_loop_probe_v3(args[2].ptr, args[3].ptr, names.ptr, @intCast(names.len), consume, &state, &diagnostic, diagnostic.len);
    std.debug.print("V3 frontend status {d}: {s}\n", .{ status, std.mem.sliceTo(&diagnostic, 0) });
    if (valid) {
        if (status != c.ZDAS_FRONTEND_OK or state.consumed != 2 or state.checks != 2 * c.ZDAS_FRONTEND_LOOP_CASES_V3) return error.LoopParityFailed;
        if (options.zjit_enabled and state.zjit_checks != state.checks) return error.ZjitLoopParityFailed;
    } else {
        if (status != c.ZDAS_FRONTEND_EXPORT_REFUSED or state.consumed != 0) return error.RefusedLoopWasPublished;
        std.debug.print("{s}: no native consumer called (PASS)\n", .{args[1]});
    }
}
