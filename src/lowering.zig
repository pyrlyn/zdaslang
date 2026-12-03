//! Validated typed scalar V1/V2 -> LLVM. No C++ AST pointers/runtime ABI.
const std = @import("std");
const llvm = @import("llvm_c");
const bridge = @import("bridge.zig");

fn llvmType(ctx: llvm.LLVMContextRef, ty: bridge.Type) llvm.LLVMTypeRef {
    return switch (ty) {
        .u32 => llvm.LLVMInt32TypeInContext(ctx),
        .boolean => llvm.LLVMInt1TypeInContext(ctx),
    };
}

fn comparison(op: bridge.Op) llvm.LLVMIntPredicate {
    return switch (op) {
        .cmp_ult => llvm.LLVMIntULT,
        .cmp_ule => llvm.LLVMIntULE,
        .cmp_ugt => llvm.LLVMIntUGT,
        .cmp_uge => llvm.LLVMIntUGE,
        .cmp_eq => llvm.LLVMIntEQ,
        .cmp_ne => llvm.LLVMIntNE,
        else => unreachable,
    };
}

fn emitRange(ctx: llvm.LLVMContextRef, builder: llvm.LLVMBuilderRef, fn_value: llvm.LLVMValueRef, function: *const bridge.Function, values: []llvm.LLVMValueRef, start: usize, end: usize) void {
    for (function.nodes[start..end], start..) |node, i| {
        values[i] = switch (node.op) {
            .param => llvm.LLVMGetParam(fn_value, node.lhs),
            .constant => llvm.LLVMConstInt(llvmType(ctx, node.ty), node.immediate, 0),
            .add_wrap => llvm.LLVMBuildAdd(builder, values[node.lhs], values[node.rhs], "add"),
            .sub_wrap => llvm.LLVMBuildSub(builder, values[node.lhs], values[node.rhs], "sub"),
            .mul_wrap => llvm.LLVMBuildMul(builder, values[node.lhs], values[node.rhs], "mul"),
            .cmp_ult, .cmp_ule, .cmp_ugt, .cmp_uge, .cmp_eq, .cmp_ne => llvm.LLVMBuildICmp(builder, comparison(node.op), values[node.lhs], values[node.rhs], "cond"),
            .if_u32 => unreachable, // handled as control flow, never eager value selection
        };
    }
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
    const fn_ty = llvm.LLVMFunctionType(llvmType(ctx, function.result), param_types.ptr, @intCast(param_types.len), 0);
    const fn_value = llvm.LLVMAddFunction(mod, symbol, fn_ty);
    const builder = llvm.LLVMCreateBuilderInContext(ctx);
    defer llvm.LLVMDisposeBuilder(builder);
    llvm.LLVMPositionBuilderAtEnd(builder, llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "entry"));
    const root = function.nodes[function.return_node];
    if (root.op == .if_u32) {
        // V2 validates three isolated regions. Only the condition is evaluated
        // before the branch; each selected arm evaluates its own expression.
        emitRange(ctx, builder, fn_value, function, values, 0, root.lhs + 1);
        const yes = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "if.true");
        const no = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "if.false");
        _ = llvm.LLVMBuildCondBr(builder, values[root.lhs], yes, no);
        llvm.LLVMPositionBuilderAtEnd(builder, yes);
        emitRange(ctx, builder, fn_value, function, values, root.lhs + 1, root.rhs + 1);
        _ = llvm.LLVMBuildRet(builder, values[root.rhs]);
        llvm.LLVMPositionBuilderAtEnd(builder, no);
        emitRange(ctx, builder, fn_value, function, values, root.rhs + 1, root.immediate + 1);
        _ = llvm.LLVMBuildRet(builder, values[root.immediate]);
    } else {
        emitRange(ctx, builder, fn_value, function, values, 0, function.nodes.len);
        _ = llvm.LLVMBuildRet(builder, values[function.return_node]);
    }
}
