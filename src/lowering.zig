//! Pure scalar Typed IR V1 -> LLVM. No C++ AST pointers or runtime ABI here.
const std = @import("std");
const llvm = @import("llvm_c");
const bridge = @import("bridge.zig");

fn llvmType(ctx: llvm.LLVMContextRef, ty: bridge.Type) llvm.LLVMTypeRef {
    return switch (ty) {
        .u32 => llvm.LLVMInt32TypeInContext(ctx),
    };
}

/// `function` is an owned validated bridge snapshot; `symbol` is chosen by the
/// trusted caller, not by source text. No in-place mutation of the snapshot.
pub fn addFunction(allocator: std.mem.Allocator, ctx: llvm.LLVMContextRef, mod: llvm.LLVMModuleRef, symbol: [*:0]const u8, function: *const bridge.Function) !void {
    if (llvm.LLVMGetNamedFunction(mod, symbol) != null) return error.DuplicateSymbol;
    const param_types = try allocator.alloc(llvm.LLVMTypeRef, function.parameters.len);
    defer allocator.free(param_types);
    for (param_types, function.parameters) |*item, ty| item.* = llvmType(ctx, ty);
    const values = try allocator.alloc(llvm.LLVMValueRef, function.nodes.len);
    defer allocator.free(values);
    // Allocation must have succeeded before mutating the LLVM module.
    const fn_ty = llvm.LLVMFunctionType(llvmType(ctx, function.result), param_types.ptr, @intCast(param_types.len), 0);
    const fn_value = llvm.LLVMAddFunction(mod, symbol, fn_ty);
    const builder = llvm.LLVMCreateBuilderInContext(ctx);
    defer llvm.LLVMDisposeBuilder(builder);
    llvm.LLVMPositionBuilderAtEnd(builder, llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "entry"));
    for (function.nodes, 0..) |node, i| {
        values[i] = switch (node.op) {
            .param => llvm.LLVMGetParam(fn_value, node.lhs),
            .constant => llvm.LLVMConstInt(llvmType(ctx, node.ty), node.immediate, 0),
            // Plain LLVM integer arithmetic is modulo; do not attach nsw/nuw.
            .add_wrap => llvm.LLVMBuildAdd(builder, values[node.lhs], values[node.rhs], "add"),
            .sub_wrap => llvm.LLVMBuildSub(builder, values[node.lhs], values[node.rhs], "sub"),
            .mul_wrap => llvm.LLVMBuildMul(builder, values[node.lhs], values[node.rhs], "mul"),
        };
    }
    _ = llvm.LLVMBuildRet(builder, values[function.return_node]);
}
