//! Host toolchain and synthetic C ABI record proof: no upstream frontend imported.
const std = @import("std");
const llvm = @import("llvm_c");
const bridge_c = @import("bridge_c");
const bridge = @import("bridge.zig");
const lowering = @import("lowering.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) return error.ExpectedObjectPath;
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    try runJit(arena);
    try emitObject(arena, try arena.dupeSentinel(u8, args[1], 0));
}

fn newModule(allocator: std.mem.Allocator, ctx: llvm.LLVMContextRef, triple: [*c]const u8, layout: [*c]const u8) !llvm.LLVMModuleRef {
    const mod = llvm.LLVMModuleCreateWithNameInContext("zdaslang_toolchain_probe", ctx);
    errdefer llvm.LLVMDisposeModule(mod);
    llvm.LLVMSetTarget(mod, triple);
    llvm.LLVMSetDataLayout(mod, layout);
    var add = try bridge.fixture(allocator, bridge_c.ZDAS_FIXTURE_ADD);
    defer add.deinit(allocator);
    try lowering.addFunction(allocator, ctx, mod, "zdas_add_u32", &add);
    var affine = try bridge.fixture(allocator, bridge_c.ZDAS_FIXTURE_AFFINE);
    defer affine.deinit(allocator);
    try lowering.addFunction(allocator, ctx, mod, "zdas_affine_u32", &affine);
    var conditional = try bridge.conditionalFixture(allocator);
    defer conditional.deinit(allocator);
    try lowering.addFunction(allocator, ctx, mod, "zdas_branch_u32", &conditional);
    var message: [*c]u8 = null;
    defer if (message != null) llvm.LLVMDisposeMessage(message);
    if (llvm.LLVMVerifyModule(mod, llvm.LLVMReturnStatusAction, &message) != 0) {
        std.debug.print("IR verification: {s}\n", .{message});
        return error.InvalidModule;
    }
    return mod;
}

fn reportOrc(err: llvm.LLVMErrorRef) bool {
    if (err == null) return true;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return false;
}

fn runJit(allocator: std.mem.Allocator) !void {
    var jit: llvm.LLVMOrcLLJITRef = null;
    if (!reportOrc(llvm.LLVMOrcCreateLLJIT(&jit, null))) return error.JitCreate;
    var dispose_needed = true;
    defer if (dispose_needed) {
        _ = reportOrc(llvm.LLVMOrcDisposeLLJIT(jit));
    };
    const ctx = llvm.LLVMContextCreate();
    const mod = newModule(allocator, ctx, llvm.LLVMOrcLLJITGetTripleString(jit), llvm.LLVMOrcLLJITGetDataLayoutStr(jit)) catch |err| {
        llvm.LLVMContextDispose(ctx);
        return err;
    };
    // LLVM 22 exposes context ownership transfer; the ThreadSafeContext owns ctx.
    const thread_ctx = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    defer llvm.LLVMOrcDisposeThreadSafeContext(thread_ctx);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(mod, thread_ctx);
    // LLJIT takes TSM ownership on this call, including failure.
    if (!reportOrc(llvm.LLVMOrcLLJITAddLLVMIRModule(jit, llvm.LLVMOrcLLJITGetMainJITDylib(jit), tsm))) return error.JitAdd;
    var addr: llvm.LLVMOrcExecutorAddress = 0;
    if (!reportOrc(llvm.LLVMOrcLLJITLookup(jit, &addr, "zdas_add_u32"))) return error.JitLookup;
    if (addr == 0) return error.JitLookup;
    const add: *const fn (u32, u32) callconv(.c) u32 = @ptrFromInt(@as(usize, @intCast(addr)));
    if (add(40, 2) != 42 or add(0xffffffff, 1) != 0 or add(7, 13) != 20) return error.JitResultMismatch;
    var affine_addr: llvm.LLVMOrcExecutorAddress = 0;
    if (!reportOrc(llvm.LLVMOrcLLJITLookup(jit, &affine_addr, "zdas_affine_u32"))) return error.JitLookup;
    if (affine_addr == 0) return error.JitLookup;
    const affine: *const fn (u32, u32) callconv(.c) u32 = @ptrFromInt(@as(usize, @intCast(affine_addr)));
    if (affine(40, 2) != 124 or affine(0xffffffff, 1) != 0xffffffff or affine(7, 13) != 47) return error.JitResultMismatch;
    var branch_addr: llvm.LLVMOrcExecutorAddress = 0;
    if (!reportOrc(llvm.LLVMOrcLLJITLookup(jit, &branch_addr, "zdas_branch_u32"))) return error.JitLookup;
    if (branch_addr == 0) return error.JitLookup;
    const conditional: *const fn (u32, u32) callconv(.c) u32 = @ptrFromInt(@as(usize, @intCast(branch_addr)));
    const edges = [_]u32{ 0, 1, 2, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff };
    for (edges) |a| {
        for (edges) |b| {
            if (add(a, b) != (a +% b)) return error.JitResultMismatch;
            if (affine(a, b) != (((a +% b) *% 3) -% b)) return error.JitResultMismatch;
            if (conditional(a, b) != (if (a < b) a +% b else a -% b)) return error.JitResultMismatch;
        }
    }
    dispose_needed = false;
    if (!reportOrc(llvm.LLVMOrcDisposeLLJIT(jit))) return error.JitDispose;
    std.debug.print("ORC JIT: add 42, 0, 20; affine 124, 4294967295, 47; 49 boundary pairs each (V1 add/affine, V2 conditional) (PASS)\n", .{});
}

fn emitObject(allocator: std.mem.Allocator, path: [:0]u8) !void {
    const triple = llvm.LLVMGetDefaultTargetTriple();
    defer llvm.LLVMDisposeMessage(triple);
    var target: llvm.LLVMTargetRef = null;
    var target_message: [*c]u8 = null;
    defer if (target_message != null) llvm.LLVMDisposeMessage(target_message);
    if (llvm.LLVMGetTargetFromTriple(triple, &target, &target_message) != 0) {
        std.debug.print("target: {s}\n", .{target_message});
        return error.UnsupportedHost;
    }
    const tm = llvm.LLVMCreateTargetMachine(target, triple, "generic", "", llvm.LLVMCodeGenLevelDefault, llvm.LLVMRelocPIC, llvm.LLVMCodeModelDefault);
    if (tm == null) return error.TargetMachine;
    defer llvm.LLVMDisposeTargetMachine(tm);
    const dl = llvm.LLVMCreateTargetDataLayout(tm);
    defer llvm.LLVMDisposeTargetData(dl);
    const layout = llvm.LLVMCopyStringRepOfTargetData(dl);
    defer llvm.LLVMDisposeMessage(layout);
    const ctx = llvm.LLVMContextCreate();
    defer llvm.LLVMContextDispose(ctx);
    const mod = try newModule(allocator, ctx, triple, layout);
    defer llvm.LLVMDisposeModule(mod);
    var emit_message: [*c]u8 = null;
    defer if (emit_message != null) llvm.LLVMDisposeMessage(emit_message);
    if (llvm.LLVMTargetMachineEmitToFile(tm, mod, path.ptr, llvm.LLVMObjectFile, &emit_message) != 0) {
        std.debug.print("object emission: {s}\n", .{emit_message});
        return error.ObjectEmission;
    }
}
