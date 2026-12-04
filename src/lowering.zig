//! Validated typed scalar V1/V2 -> LLVM. No C++ AST pointers/runtime ABI.
const std = @import("std");
const llvm = @import("llvm_c");
const bridge = @import("bridge.zig");
const bridge_loop = @import("bridge_loop.zig");

fn llvmType(ctx: llvm.LLVMContextRef, ty: bridge.Type) llvm.LLVMTypeRef {
    return switch (ty) {
        .u32, .i32 => llvm.LLVMInt32TypeInContext(ctx),
        .f32 => llvm.LLVMFloatTypeInContext(ctx),
        .f64 => llvm.LLVMDoubleTypeInContext(ctx),
        .boolean => llvm.LLVMInt1TypeInContext(ctx),
    };
}

fn comparison(op: bridge.Op) llvm.LLVMIntPredicate {
    return switch (op) {
        .cmp_ult => llvm.LLVMIntULT,
        .cmp_ule => llvm.LLVMIntULE,
        .cmp_ugt => llvm.LLVMIntUGT,
        .cmp_uge => llvm.LLVMIntUGE,
        .cmp_slt => llvm.LLVMIntSLT,
        .cmp_sle => llvm.LLVMIntSLE,
        .cmp_sgt => llvm.LLVMIntSGT,
        .cmp_sge => llvm.LLVMIntSGE,
        .cmp_eq => llvm.LLVMIntEQ,
        .cmp_ne => llvm.LLVMIntNE,
        else => unreachable,
    };
}

fn emitRange(ctx: llvm.LLVMContextRef, builder: llvm.LLVMBuilderRef, fn_value: llvm.LLVMValueRef, function: *const bridge.Function, values: []llvm.LLVMValueRef, start: usize, end: usize, virtual_params: ?[]const llvm.LLVMValueRef) void {
    for (function.nodes[start..end], start..) |node, i| {
        values[i] = switch (node.op) {
            .param => if (virtual_params) |params| params[node.lhs] else llvm.LLVMGetParam(fn_value, node.lhs),
            .constant => if (node.ty == .f32) llvm.LLVMConstBitCast(llvm.LLVMConstInt(llvm.LLVMInt32TypeInContext(ctx), node.immediate, 0), llvmType(ctx, node.ty)) else if (node.ty == .f64) llvm.LLVMConstBitCast(llvm.LLVMConstInt(llvm.LLVMInt64TypeInContext(ctx), node.bits64, 0), llvmType(ctx, node.ty)) else llvm.LLVMConstInt(llvmType(ctx, node.ty), node.immediate, 0),
            .add_wrap => llvm.LLVMBuildAdd(builder, values[node.lhs], values[node.rhs], "add"),
            .sub_wrap => llvm.LLVMBuildSub(builder, values[node.lhs], values[node.rhs], "sub"),
            .mul_wrap => llvm.LLVMBuildMul(builder, values[node.lhs], values[node.rhs], "mul"),
            .cmp_ult, .cmp_ule, .cmp_ugt, .cmp_uge, .cmp_slt, .cmp_sle, .cmp_sgt, .cmp_sge, .cmp_eq, .cmp_ne => llvm.LLVMBuildICmp(builder, comparison(node.op), values[node.lhs], values[node.rhs], "cond"),
            .fadd => llvm.LLVMBuildFAdd(builder, values[node.lhs], values[node.rhs], "fadd"),
            .fsub => llvm.LLVMBuildFSub(builder, values[node.lhs], values[node.rhs], "fsub"),
            .fmul => llvm.LLVMBuildFMul(builder, values[node.lhs], values[node.rhs], "fmul"),
            .fcmp_oeq, .fcmp_une, .fcmp_olt, .fcmp_ole, .fcmp_ogt, .fcmp_oge => llvm.LLVMBuildFCmp(builder, switch (node.op) {
                .fcmp_oeq => llvm.LLVMRealOEQ,
                .fcmp_une => llvm.LLVMRealUNE,
                .fcmp_olt => llvm.LLVMRealOLT,
                .fcmp_ole => llvm.LLVMRealOLE,
                .fcmp_ogt => llvm.LLVMRealOGT,
                .fcmp_oge => llvm.LLVMRealOGE,
                else => unreachable,
            }, values[node.lhs], values[node.rhs], "fcond"),
            .if_u32, .if_i32, .if_f32, .if_f64 => unreachable, // handled as control flow, never eager value selection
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
    if (root.op.isConditional()) {
        // V2 validates three isolated regions. Only the condition is evaluated
        // before the branch; each selected arm evaluates its own expression.
        emitRange(ctx, builder, fn_value, function, values, 0, root.lhs + 1, null);
        const yes = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "if.true");
        const no = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "if.false");
        _ = llvm.LLVMBuildCondBr(builder, values[root.lhs], yes, no);
        llvm.LLVMPositionBuilderAtEnd(builder, yes);
        emitRange(ctx, builder, fn_value, function, values, root.lhs + 1, root.rhs + 1, null);
        _ = llvm.LLVMBuildRet(builder, values[root.rhs]);
        llvm.LLVMPositionBuilderAtEnd(builder, no);
        emitRange(ctx, builder, fn_value, function, values, root.rhs + 1, root.immediate + 1, null);
        _ = llvm.LLVMBuildRet(builder, values[root.immediate]);
    } else {
        emitRange(ctx, builder, fn_value, function, values, 0, function.nodes.len, null);
        _ = llvm.LLVMBuildRet(builder, values[function.return_node]);
    }
}

/// Canonical V3 structured range loop: mixed U32/I32 host signature; signed
/// range comparison, U32 accumulator and nonnegative index carried by phis.
pub fn addLoop(allocator: std.mem.Allocator, ctx: llvm.LLVMContextRef, mod: llvm.LLVMModuleRef, symbol: [*:0]const u8, loop: *const bridge_loop.Loop) !void {
    if (llvm.LLVMGetNamedFunction(mod, symbol) != null) return error.DuplicateSymbol;
    const function = &loop.body;
    const values = try allocator.alloc(llvm.LLVMValueRef, function.nodes.len);
    defer allocator.free(values);
    const int32 = llvm.LLVMInt32TypeInContext(ctx);
    var arg_types = [_]llvm.LLVMTypeRef{ int32, int32 };
    const fn_ty = llvm.LLVMFunctionType(int32, &arg_types, 2, 0);
    const fn_value = llvm.LLVMAddFunction(mod, symbol, fn_ty);
    const seed = llvm.LLVMGetParam(fn_value, 0);
    const bound = llvm.LLVMGetParam(fn_value, 1);
    const zero = llvm.LLVMConstInt(int32, 0, 0);
    const one = llvm.LLVMConstInt(int32, 1, 0);
    const builder = llvm.LLVMCreateBuilderInContext(ctx);
    defer llvm.LLVMDisposeBuilder(builder);
    const entry = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "entry");
    const header = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "loop.header");
    const body = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "loop.body");
    const exit = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "loop.exit");
    llvm.LLVMPositionBuilderAtEnd(builder, entry);
    _ = llvm.LLVMBuildBr(builder, header);
    llvm.LLVMPositionBuilderAtEnd(builder, header);
    const index = llvm.LLVMBuildPhi(builder, int32, "i");
    const acc = llvm.LLVMBuildPhi(builder, int32, "acc");
    const within = llvm.LLVMBuildICmp(builder, llvm.LLVMIntSLT, index, bound, "range.more");
    _ = llvm.LLVMBuildCondBr(builder, within, body, exit);
    const params = [_]llvm.LLVMValueRef{ acc, index }; // index is nonnegative inside body
    const root = function.nodes[function.return_node];
    var next_acc: llvm.LLVMValueRef = undefined;
    var latch: llvm.LLVMBasicBlockRef = body;
    llvm.LLVMPositionBuilderAtEnd(builder, body);
    if (root.op == .if_u32) {
        emitRange(ctx, builder, fn_value, function, values, 0, root.lhs + 1, &params);
        const yes = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "loop.true");
        const no = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "loop.false");
        latch = llvm.LLVMAppendBasicBlockInContext(ctx, fn_value, "loop.latch");
        _ = llvm.LLVMBuildCondBr(builder, values[root.lhs], yes, no);
        llvm.LLVMPositionBuilderAtEnd(builder, yes);
        emitRange(ctx, builder, fn_value, function, values, root.lhs + 1, root.rhs + 1, &params);
        _ = llvm.LLVMBuildBr(builder, latch);
        llvm.LLVMPositionBuilderAtEnd(builder, no);
        emitRange(ctx, builder, fn_value, function, values, root.rhs + 1, root.immediate + 1, &params);
        _ = llvm.LLVMBuildBr(builder, latch);
        llvm.LLVMPositionBuilderAtEnd(builder, latch);
        next_acc = llvm.LLVMBuildPhi(builder, int32, "acc.next");
        var incoming = [_]llvm.LLVMValueRef{ values[root.rhs], values[root.immediate] };
        var predecessors = [_]llvm.LLVMBasicBlockRef{ yes, no };
        llvm.LLVMAddIncoming(next_acc, &incoming, &predecessors, 2);
    } else {
        emitRange(ctx, builder, fn_value, function, values, 0, function.nodes.len, &params);
        next_acc = values[function.return_node];
    }
    // i starts at 0, i<n<=INT32_MAX, increment on body backedge only.
    const next_index = llvm.LLVMBuildAdd(builder, index, one, "i.next");
    _ = llvm.LLVMBuildBr(builder, header);
    var index_incoming = [_]llvm.LLVMValueRef{ zero, next_index };
    var acc_incoming = [_]llvm.LLVMValueRef{ seed, next_acc };
    var predecessors = [_]llvm.LLVMBasicBlockRef{ entry, latch };
    llvm.LLVMAddIncoming(index, &index_incoming, &predecessors, 2);
    llvm.LLVMAddIncoming(acc, &acc_incoming, &predecessors, 2);
    llvm.LLVMPositionBuilderAtEnd(builder, exit);
    _ = llvm.LLVMBuildRet(builder, acc);
}
