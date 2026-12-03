//! V7 feasibility only: hand-authored typed IR, not a validated source exporter.
const std = @import("std");
const builtin = @import("builtin");
const jit = @import("pyrlyn_jit");
const llvm = @import("llvm_c");

const Kind = enum { add, sub, mul, affine, eq, ne, lt, le, gt, ge };
const kinds = std.enums.values(Kind);
const Call = *const fn (f32, f32) callconv(.c) f32;

fn native(allocator: std.mem.Allocator, kind: Kind) !jit.JitRuntime.Function {
    var f = jit.ir.Func.init(allocator);
    defer f.deinit();
    f.name = "f32_probe";
    f.params = 2;
    f.num_vregs = 2;
    f.param_types = &.{ .f32, .f32 };
    f.ret_ty = .f32;
    const entry = try f.addBlock("entry");
    const dst = f.newVReg();
    switch (kind) {
        .add, .sub, .mul, .affine => {
            const op: jit.ir.TArith = switch (kind) {
                .add => .add,
                .sub => .sub,
                .mul, .affine => .mul,
                else => unreachable,
            };
            try f.emit(entry, .{ .typed = .{ .op = op, .ty = .f32, .dst = dst, .a = 0, .b = 1 } });
            const ret = if (kind == .affine) blk: {
                const next = f.newVReg();
                try f.emit(entry, .{ .typed = .{ .op = .add, .ty = .f32, .dst = next, .a = dst, .b = 1 } });
                break :blk next;
            } else dst;
            try f.emit(entry, .{ .ret = ret });
        },
        else => {
            const op: jit.ir.FCond = switch (kind) {
                .eq => .eq,
                .ne => .ne,
                .lt => .lt,
                .le => .le,
                .gt => .gt,
                .ge => .ge,
                else => unreachable,
            };
            try f.emit(entry, .{ .fcmp = .{ .cond = op, .ty = .f32, .dst = dst, .a = 0, .b = 1 } });
            const zero = f.newVReg();
            try f.emit(entry, .{ .@"const" = .{ .dst = zero, .imm = 0 } });
            const yes = try f.addBlock("yes");
            const no = try f.addBlock("no");
            try f.emit(entry, .{ .cbr = .{ .cond = .ne, .a = dst, .b = zero, .then = yes, .@"else" = no } });
            const one = f.newVReg();
            const two = f.newVReg();
            try f.emit(yes, .{ .fconst = .{ .dst = one, .ty = .f32, .bits = 0x3f800000 } });
            try f.emit(yes, .{ .ret = one });
            try f.emit(no, .{ .fconst = .{ .dst = two, .ty = .f32, .bits = 0x40000000 } });
            try f.emit(no, .{ .ret = two });
        },
    }
    const types = try f.verifyTypeCheck(allocator);
    defer allocator.free(types);
    if (f.isIntOnly()) return error.ExpectedTypedFloat;
    var buffer = jit.CodeBuffer.init(allocator);
    defer buffer.deinit();
    switch (builtin.cpu.arch) {
        .aarch64 => _ = try jit.aarch64_compiler.compile(allocator, &f, &buffer, .{}),
        .x86_64 => _ = try jit.x86_64_compiler.compile(allocator, &f, &buffer, .{}),
        else => return error.UnsupportedHost,
    }
    return jit.JitRuntime.add(&buffer);
}

fn check(err: llvm.LLVMErrorRef) !void {
    if (err == null) return;
    const msg = llvm.LLVMGetErrorMessage(err);
    defer llvm.LLVMDisposeErrorMessage(msg);
    std.debug.print("ORC: {s}\n", .{msg});
    return error.OrcFailure;
}
fn lower(ctx: llvm.LLVMContextRef, module: llvm.LLVMModuleRef, kind: Kind) void {
    const ty = llvm.LLVMFloatTypeInContext(ctx);
    var params = [_]llvm.LLVMTypeRef{ ty, ty };
    const fun = llvm.LLVMAddFunction(module, @tagName(kind), llvm.LLVMFunctionType(ty, &params, 2, 0));
    const builder = llvm.LLVMCreateBuilderInContext(ctx);
    defer llvm.LLVMDisposeBuilder(builder);
    llvm.LLVMPositionBuilderAtEnd(builder, llvm.LLVMAppendBasicBlockInContext(ctx, fun, "entry"));
    const a = llvm.LLVMGetParam(fun, 0);
    const b = llvm.LLVMGetParam(fun, 1);
    const result = switch (kind) {
        .add => llvm.LLVMBuildFAdd(builder, a, b, "add"),
        .sub => llvm.LLVMBuildFSub(builder, a, b, "sub"),
        .mul => llvm.LLVMBuildFMul(builder, a, b, "mul"),
        .affine => llvm.LLVMBuildFAdd(builder, llvm.LLVMBuildFMul(builder, a, b, "mul"), b, "add"),
        else => blk: {
            const pred: llvm.LLVMRealPredicate = switch (kind) {
                .eq => llvm.LLVMRealOEQ,
                .ne => llvm.LLVMRealUNE,
                .lt => llvm.LLVMRealOLT,
                .le => llvm.LLVMRealOLE,
                .gt => llvm.LLVMRealOGT,
                .ge => llvm.LLVMRealOGE,
                else => unreachable,
            };
            const condition = llvm.LLVMBuildFCmp(builder, pred, a, b, "cond");
            const yes = llvm.LLVMAppendBasicBlockInContext(ctx, fun, "yes");
            const no = llvm.LLVMAppendBasicBlockInContext(ctx, fun, "no");
            _ = llvm.LLVMBuildCondBr(builder, condition, yes, no);
            llvm.LLVMPositionBuilderAtEnd(builder, yes);
            _ = llvm.LLVMBuildRet(builder, llvm.LLVMConstReal(ty, 1));
            llvm.LLVMPositionBuilderAtEnd(builder, no);
            break :blk llvm.LLVMConstReal(ty, 2);
        },
    };
    _ = llvm.LLVMBuildRet(builder, result);
}
pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    if (llvm.LLVMInitializeNativeTarget() != 0 or llvm.LLVMInitializeNativeAsmPrinter() != 0) return error.UnsupportedHost;
    var orc: llvm.LLVMOrcLLJITRef = null;
    try check(llvm.LLVMOrcCreateLLJIT(&orc, null));
    defer check(llvm.LLVMOrcDisposeLLJIT(orc)) catch {};
    const ctx = llvm.LLVMContextCreate();
    var owned = true;
    defer if (owned) llvm.LLVMContextDispose(ctx);
    const module = llvm.LLVMModuleCreateWithNameInContext("f32_probe", ctx);
    var mod_owned = true;
    defer if (mod_owned) llvm.LLVMDisposeModule(module);
    llvm.LLVMSetTarget(module, llvm.LLVMOrcLLJITGetTripleString(orc));
    llvm.LLVMSetDataLayout(module, llvm.LLVMOrcLLJITGetDataLayoutStr(orc));
    for (kinds) |kind| lower(ctx, module, kind);
    var msg: [*c]u8 = null;
    defer if (msg != null) llvm.LLVMDisposeMessage(msg);
    if (llvm.LLVMVerifyModule(module, llvm.LLVMReturnStatusAction, &msg) != 0) return error.InvalidModule;
    const tc = llvm.LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx);
    owned = false;
    defer llvm.LLVMOrcDisposeThreadSafeContext(tc);
    const tsm = llvm.LLVMOrcCreateNewThreadSafeModule(module, tc);
    mod_owned = false;
    try check(llvm.LLVMOrcLLJITAddLLVMIRModule(orc, llvm.LLVMOrcLLJITGetMainJITDylib(orc), tsm));
    var llvm_calls: [kinds.len]Call = undefined;
    var native_calls: [kinds.len]jit.JitRuntime.Function = undefined;
    var initialized: usize = 0;
    defer for (native_calls[0..initialized]) |mapping| mapping.release();
    for (kinds, 0..) |kind, i| {
        var address: llvm.LLVMOrcExecutorAddress = 0;
        try check(llvm.LLVMOrcLLJITLookup(orc, &address, @tagName(kind)));
        if (address == 0) return error.BadAddress;
        llvm_calls[i] = @ptrFromInt(@as(usize, @intCast(address)));
        native_calls[i] = try native(allocator, kind);
        initialized += 1;
    }
    const edges = [_]u32{ 0, 0x80000000, 0x3f800000, 0xbf800000, 0x7f800000, 0xff800000, 0x7fc12345, 0xffc54321, 0x7f800001, 1, 0x80000001, 0x00800000, 0x7f7fffff, 0xff7fffff, 0x3f800001, 0xbf800001 };
    for (edges) |x| for (edges) |y| {
        const a: f32 = @bitCast(x);
        const b: f32 = @bitCast(y);
        for ([_]bool{ true, false }) |is_llvm| {
            std.debug.print("{s}|0x{x}|0x{x}", .{ if (is_llvm) "LLVM" else "ZJIT", x, y });
            for (kinds, 0..) |_, i| {
                const call = if (is_llvm) llvm_calls[i] else native_calls[i].ptr(Call);
                const value = call(a, b);
                const raw: u32 = @bitCast(value);
                if (i < 4) {
                    std.debug.print("|0x{x}", .{raw});
                } else {
                    const branch: u32 = switch (raw) {
                        0x3f800000 => 1,
                        0x40000000 => 2,
                        else => return error.NonCanonicalBranchResult,
                    };
                    std.debug.print("|{d}", .{branch});
                }
            }
            std.debug.print("\n", .{});
        }
    };
}
