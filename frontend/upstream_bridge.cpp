// Narrow, fail-closed adapter for pinned Daslang 3549930. No parser or inference
// in this file. The interpreter oracle executes the exact upstream Program.
#include "frontend_dispatch_v4.h"
#include "frontend_signed_v6.h"
#include "frontend_float_v7.h"
#include "frontend_double_v8.h"
#include "frontend_integer_v9.h"
#include "bridge_managed_v5.h"
#include "frontend_managed_exec_v5.h"
#include "daScript/daScript.h"
#include "daScript/ast/ast_expressions.h"
#include "daScript/ast/ast_const_visitor.h"
#include <vector>
#include <algorithm>
#if defined(ZDAS_ENABLE_CONTEXT_DISPATCH)
#include "daScript/simulate/aot_builtin_jit.h"
#include "daScript/simulate/aot.h"
#endif

#include <array>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <exception>
#include <chrono>
#include <cstdlib>
#include <type_traits>

namespace {

using namespace das;
std::atomic<bool> invoked{false};

void diagnostic(char *out, size_t cap, const char *text) {
    if (out && cap) std::snprintf(out, cap, "%s", text ? text : "unknown error");
}

bool exact(const Expression *expr, const char *name) {
    return expr && expr->__rtti && std::strcmp(expr->__rtti, name) == 0;
}

// TypeDecl::ref on a variable expression itself may denote its lvalue; we only
// permit that shape for a read of a verified by-value argument below.
bool uint_type(const TypeDecl *type, bool allow_lvalue = false) {
    return type && type->isSimpleType(Type::tUInt) && !type->isRefType() &&
        (allow_lvalue || !type->ref) && !type->temporary &&
        type->getSizeOf64() == sizeof(uint32_t) && type->getAlignOf() == alignof(uint32_t);
}

bool int_type(const TypeDecl *type, bool allow_lvalue = false) {
    return type && type->isSimpleType(Type::tInt) && !type->isRefType() &&
        (allow_lvalue || !type->ref) && !type->temporary &&
        type->getSizeOf64() == sizeof(int32_t) && type->getAlignOf() == alignof(int32_t);
}

bool float_type(const TypeDecl *type, bool allow_lvalue = false) {
    return type && type->isSimpleType(Type::tFloat) && !type->isRefType() &&
        (allow_lvalue || !type->ref) && !type->temporary &&
        type->getSizeOf64() == sizeof(float) && type->getAlignOf() == alignof(float);
}
uint32_t raw_float(float x) { uint32_t u; std::memcpy(&u,&x,4); return u; }
float from_float_bits(uint32_t u) { float x; std::memcpy(&x,&u,4); return x; }

bool double_type(const TypeDecl *type, bool allow_lvalue = false) {
    return type && type->isSimpleType(Type::tDouble) && !type->isRefType() &&
        (allow_lvalue || !type->ref) && !type->temporary &&
        type->getSizeOf64() == sizeof(double) && type->getAlignOf() == alignof(double);
}
uint64_t raw_double(double x) { uint64_t u; std::memcpy(&u,&x,8); return u; }
double from_double_bits(uint64_t u) { double x; std::memcpy(&x,&u,8); return x; }

bool bool_type(const TypeDecl *type) {
    return type && type->isSimpleType(Type::tBool) && !type->isRefType() &&
        !type->ref && !type->temporary && type->getSizeOf64() == sizeof(bool) && type->getAlignOf() == alignof(bool);
}

struct Exported {
    std::array<uint32_t, 2> parameter_types{ZDAS_TYPE_U32, ZDAS_TYPE_U32};
    std::array<zdas_expr_v1, ZDAS_MAX_NODES_V1> nodes{};
    uint32_t node_count = 0;
    zdas_function_v1 snapshot{};
    std::array<zdas_eval_pair_v1, ZDAS_FRONTEND_CASES_V1> cases{};
    const char *reason = nullptr;
    // V3 body expressions use two virtual U32 parameters: carried acc and
    // the proven nonnegative induction variable converted with uint(i).
    const Variable *loop_acc = nullptr;
    const Variable *loop_iterator = nullptr;

    bool reject(const char *why) { reason = why; return false; }

    bool append(const Expression *source, uint32_t op, uint32_t lhs, uint32_t rhs,
            uint64_t immediate, uint32_t &id, uint32_t type = ZDAS_TYPE_U32) {
        if (node_count >= nodes.size()) return reject("node limit");
        id = node_count++;
        nodes[id] = {op, type, lhs, rhs, source->at.line, source->at.column, immediate};
        return true;
    }

    bool readParam(const Function *fun, const ExprVar *expr, uint32_t &id) {
        if (loop_acc) {
            if (!uint_type(expr->type, true) || expr->variable != loop_acc || !expr->local || expr->argument ||
                    expr->block || expr->write || expr->underClone || expr->argumentIndex != -1) {
                return reject("loop body read is not carried accumulator");
            }
            return append(expr, ZDAS_OP_PARAM, 0, 0, 0, id);
        }
        if (!uint_type(expr->type, true) || !expr->argument || expr->local || expr->block ||
                expr->write || expr->underClone || expr->argumentIndex < 0) {
            return reject("not a plain function argument read");
        }
        auto index = uint32_t(expr->argumentIndex);
        if (index >= fun->arguments.size() || expr->variable != fun->arguments[index] ||
                !uint_type(fun->arguments[index]->type)) return reject("argument identity/type mismatch");
        return append(expr, ZDAS_OP_PARAM, index, 0, 0, id);
    }

    static uint32_t resolvedOperator(const ExprOp2 *expr) {
        auto fun = expr->func;
        // Exact resolved builtin module, signature and policy implementation,
        // not operator spelling. See ast_policy_types.h/addFunctionNumeric and
        // sim_policy.h/SimPolicy_GroupByAdd/Type at the pinned revision.
        if (!fun || fun->module != Module::require("$") || !fun->builtIn || !fun->policyBased ||
                fun->callBased || fun->interopFn || fun->hasObservableEffects() || fun->mayRaise() ||
                fun->arguments.size() != 2 || !uint_type(fun->result) ||
                !uint_type(fun->arguments[0]->type) || !uint_type(fun->arguments[1]->type)) return 0;
        const auto name = fun->getAotBasicName();
        if (expr->op == "+" && fun->name == "+" && name == "Add") return ZDAS_OP_ADD_WRAP;
        if (expr->op == "-" && fun->name == "-" && name == "Sub") return ZDAS_OP_SUB_WRAP;
        if (expr->op == "*" && fun->name == "*" && name == "Mul") return ZDAS_OP_MUL_WRAP;
        return 0;
    }

    static bool pureConstructor(const ExprCall *call, const char *name, const char *aot_name) {
        const auto fun = call->func;
        return fun && !call->callFlags && call->name == name && fun->name == name && fun->getAotBasicName() == aot_name &&
            fun->module == Module::require("$") && fun->builtIn && !fun->policyBased &&
            !fun->callBased && !fun->interopFn && !fun->hasObservableEffects() && !fun->mayRaise() &&
            fun->arguments.size() == 1 && call->arguments.size() == 1 && int_type(fun->arguments[0]->type);
    }

    bool expression(const Function *fun, const Expression *expr, uint32_t &id, unsigned depth = 0) {
        if (depth > 128) return reject("expression depth limit");
        if (!expr) return reject("missing expression");
        if (exact(expr, "ExprVar")) {
            // Optimized/inferred trees may encode a value read as the r2v flag.
            auto var = static_cast<const ExprVar *>(expr);
            if (expr->type && expr->type->ref && !var->r2v) return reject("unconverted argument lvalue");
            return readParam(fun, var, id);
        }
        if (!uint_type(expr->type)) return reject("expression is not scalar uint by value");
        if (exact(expr, "ExprRef2Value")) {
            const auto value = static_cast<const ExprRef2Value *>(expr);
            if (!exact(value->subexpr, "ExprVar")) return reject("reference conversion of non-argument");
            return readParam(fun, static_cast<const ExprVar *>(value->subexpr), id);
        }
        if (loop_iterator && exact(expr, "ExprCall")) {
            const auto cast = static_cast<const ExprCall *>(expr);
            if (!pureConstructor(cast, "uint", "uint32_t") || !uint_type(cast->func->result) ||
                    !exact(cast->arguments[0], "ExprVar")) return reject("unsupported loop conversion/call");
            const auto index = static_cast<const ExprVar *>(cast->arguments[0]);
            if (index->variable != loop_iterator || !int_type(index->type) || !index->local || index->argument ||
                    index->block || index->write || index->underClone || index->argumentIndex != -1) {
                return reject("uint conversion is not of proved signed induction variable");
            }
            return append(expr, ZDAS_OP_PARAM, 1, 0, 0, id);
        }
        if (exact(expr, "ExprConstUInt")) {
            const auto constant = static_cast<const ExprConstUInt *>(expr);
            return append(expr, ZDAS_OP_CONST_U32, 0, 0, constant->getValue(), id);
        }
        if (exact(expr, "ExprOp2")) {
            const auto binary = static_cast<const ExprOp2 *>(expr);
            const auto op = resolvedOperator(binary);
            if (!op) return reject("unrecognized resolved uint builtin");
            uint32_t lhs, rhs;
            if (!expression(fun, binary->left, lhs, depth + 1) || !expression(fun, binary->right, rhs, depth + 1)) return false;
            return append(expr, op, lhs, rhs, 0, id);
        }
        return reject(expr->__rtti ? expr->__rtti : "unknown expression kind");
    }

    static uint32_t resolvedComparison(const ExprOp2 *expr) {
        const auto fun = expr->func;
        if (!fun || fun->module != Module::require("$") || !fun->builtIn || !fun->policyBased ||
                fun->callBased || fun->interopFn || fun->hasObservableEffects() || fun->mayRaise() ||
                fun->arguments.size() != 2 || !bool_type(fun->result) ||
                !uint_type(fun->arguments[0]->type) || !uint_type(fun->arguments[1]->type)) return 0;
        const auto name = fun->getAotBasicName();
        if (expr->op != fun->name) return 0;
        if (expr->op == "<" && name == "Less") return ZDAS_OP_CMP_ULT;
        if (expr->op == "<=" && name == "LessEqu") return ZDAS_OP_CMP_ULE;
        if (expr->op == ">" && name == "Gt") return ZDAS_OP_CMP_UGT;
        if (expr->op == ">=" && name == "GtEqu") return ZDAS_OP_CMP_UGE;
        if (expr->op == "==" && name == "Equ") return ZDAS_OP_CMP_EQ;
        if (expr->op == "!=" && name == "NotEqu") return ZDAS_OP_CMP_NE;
        return 0;
    }

    bool conditional(const Function *fun, const Expression *source, const Expression *condition,
            const Expression *yes, const Expression *no, uint32_t &id) {
        if (!exact(condition, "ExprOp2") || !bool_type(condition->type)) return reject("unsupported conditional predicate");
        const auto cmp = static_cast<const ExprOp2 *>(condition);
        const auto op = resolvedComparison(cmp);
        if (!op) return reject("unrecognized resolved unsigned comparison");
        uint32_t lhs, rhs, cond, yes_id, no_id;
        // Each region starts fresh. Only by-value arguments/constants and
        // wrapping arithmetic are admitted; no nested conditional or effects.
        if (!expression(fun, cmp->left, lhs) || !expression(fun, cmp->right, rhs) ||
                !append(condition, op, lhs, rhs, 0, cond, ZDAS_TYPE_BOOL) ||
                !expression(fun, yes, yes_id) || !expression(fun, no, no_id)) return false;
        return append(source, ZDAS_OP_IF_U32, cond, yes_id, no_id, id);
    }

    const ExprReturn *singleReturn(const Expression *expr) const {
        if (exact(expr, "ExprBlock")) {
            const auto block = static_cast<const ExprBlock *>(expr);
            if (block->list.size() != 1 || !block->finalList.empty() || !block->arguments.empty() ||
                    block->isClosure || block->copyOnReturn || block->moveOnReturn) return nullptr;
            expr = block->list[0];
        }
        if (!exact(expr, "ExprReturn")) return nullptr;
        const auto ret = static_cast<const ExprReturn *>(expr);
        return ret->returnFlags == 0 ? ret : nullptr;
    }

    bool build(const Function *fun, bool allow_v2) {
        if (!fun || !fun->exports || fun->builtIn || fun->generator || fun->lambda ||
                fun->isClassMethod || fun->copyOnReturn || fun->moveOnReturn ||
                fun->hasObservableEffects() || fun->mayRaise() || fun->arguments.size() != 2 ||
                !uint_type(fun->result) || !uint_type(fun->arguments[0]->type) ||
                !uint_type(fun->arguments[1]->type)) return reject("unsupported exported signature/effects");
        if (!exact(fun->body, "ExprBlock")) return reject("body is not a block");
        const auto block = static_cast<const ExprBlock *>(fun->body);
        if (block->list.size() != 1 || !block->finalList.empty() || !block->arguments.empty() ||
                block->isClosure || block->copyOnReturn || block->moveOnReturn) return reject("unsupported block");
        uint32_t return_node, version = ZDAS_BRIDGE_V1;
        const auto first = block->list[0];
        const auto ret = singleReturn(first);
        if (ret) {
            if (allow_v2 && exact(ret->subexpr, "ExprOp3")) {
                const auto ternary = static_cast<const ExprOp3 *>(ret->subexpr);
                if (ternary->op != "?" || ternary->func || !uint_type(ternary->type)) return reject("unsupported conditional expression");
                if (!conditional(fun, ternary, ternary->subexpr, ternary->left, ternary->right, return_node)) return false;
                version = ZDAS_BRIDGE_V2;
            } else if (!expression(fun, ret->subexpr, return_node)) return false;
        } else if (allow_v2 && exact(first, "ExprIfThenElse")) {
            const auto branch = static_cast<const ExprIfThenElse *>(first);
            const auto yes = singleReturn(branch->if_true), no = singleReturn(branch->if_false);
            if (branch->isStatic || !yes || !no) return reject("conditional must have exactly two plain returns");
            if (!conditional(fun, branch, branch->cond, yes->subexpr, no->subexpr, return_node)) return false;
            version = ZDAS_BRIDGE_V2;
        } else return reject("body is not exactly one return or a supported conditional");
        snapshot = {version, uint32_t(sizeof(zdas_function_v1)), ZDAS_TYPE_U32, 2,
            node_count, return_node, 0, 0, fun->getMangledNameHash(), parameter_types.data(), nodes.data()};
        return true;
    }

    bool oracle(Context &ctx, ModuleGroup &modules, SimFunction *fn) {
        if (!fn || fn->aotFunction || fn->jitFunction || fn->aot || fn->jit || !fn->code ||
                !verifyCall<uint32_t, uint32_t, uint32_t>(fn->debugInfo, modules)) {
            return reject("stock interpreter function/signature unavailable");
        }
        uint32_t index = 0;
        const auto evaluate = [&](uint32_t a, uint32_t b) {
            vec4f args[2]{cast<uint32_t>::from(a), cast<uint32_t>::from(b)};
            const vec4f result = ctx.evalWithCatch(fn, args);
            if (ctx.getException()) return false;
            cases[index++] = {a, b, cast<uint32_t>::to(result)};
            return true;
        };
        if (!evaluate(40, 2) || !evaluate(UINT32_MAX, 1) || !evaluate(7, 13)) return reject("stock interpreter panic");
        const uint32_t edges[]{0, 1, 2, 0x7fffffffU, 0x80000000U, 0xfffffffeU, UINT32_MAX};
        for (auto a : edges) for (auto b : edges) if (!evaluate(a, b)) return reject("stock interpreter panic");
        return index == cases.size();
    }
};

// Explicit signed V6 producer. Pinned CMakeCommon signed arithmetic wrap,
// exact builtins and stock oracle; no division/modulo or arbitrary effects.
struct SignedExported : Exported {
    std::array<zdas_eval_pair_i32_v6,ZDAS_FRONTEND_CASES_V1> signed_cases{};
    bool param(const Function *fn,const ExprVar *v,uint32_t &id) {
        if(!int_type(v->type,true) || !v->argument || v->local || v->block ||
                v->write || v->underClone || v->argumentIndex<0) return reject("not a plain signed argument read");
        const auto idx=uint32_t(v->argumentIndex);
        if(idx>=fn->arguments.size() || v->variable!=fn->arguments[idx] || !int_type(fn->arguments[idx]->type))
            return reject("signed argument identity/type mismatch");
        return append(v,ZDAS_OP_PARAM,idx,0,0,id,ZDAS_TYPE_I32);
    }
    static uint32_t op(const ExprOp2 *expr,bool comparison) {
        const auto fn=expr->func;
        if(!fn || fn->module!=Module::require("$") || !fn->builtIn || !fn->policyBased ||
                fn->callBased || fn->interopFn || fn->hasObservableEffects() || fn->mayRaise() ||
                fn->arguments.size()!=2 || (comparison?!bool_type(fn->result):!int_type(fn->result)) ||
                !int_type(fn->arguments[0]->type) || !int_type(fn->arguments[1]->type) || expr->op!=fn->name) return 0;
        const auto name=fn->getAotBasicName();
        if(!comparison) {
            if(expr->op=="+" && name=="Add")return ZDAS_OP_ADD_WRAP;
            if(expr->op=="-" && name=="Sub")return ZDAS_OP_SUB_WRAP;
            if(expr->op=="*" && name=="Mul")return ZDAS_OP_MUL_WRAP;
        } else {
            if(expr->op=="<" && name=="Less")return ZDAS_OP_CMP_SLT;
            if(expr->op=="<=" && name=="LessEqu")return ZDAS_OP_CMP_SLE;
            if(expr->op==">" && name=="Gt")return ZDAS_OP_CMP_SGT;
            if(expr->op==">=" && name=="GtEqu")return ZDAS_OP_CMP_SGE;
            if(expr->op=="==" && name=="Equ")return ZDAS_OP_CMP_EQ;
            if(expr->op=="!=" && name=="NotEqu")return ZDAS_OP_CMP_NE;
        }
        return 0;
    }
    bool expr(const Function *fn,const Expression *e,uint32_t &id,unsigned depth=0) {
        if(depth>128 || !e) return reject("signed expression missing/depth limit");
        if(exact(e,"ExprVar")) {
            const auto v=static_cast<const ExprVar *>(e);
            if(e->type && e->type->ref && !v->r2v) return reject("unconverted signed lvalue");
            return param(fn,v,id);
        }
        if(!int_type(e->type)) return reject("expression is not signed i32 by value");
        if(exact(e,"ExprRef2Value")) {
            const auto v=static_cast<const ExprRef2Value *>(e);
            if(!exact(v->subexpr,"ExprVar")) return reject("signed non-argument reference");
            return param(fn,static_cast<const ExprVar *>(v->subexpr),id);
        }
        if(exact(e,"ExprConstInt"))
            return append(e,ZDAS_OP_CONST_I32,0,0,uint32_t(static_cast<const ExprConstInt *>(e)->getValue()),id,ZDAS_TYPE_I32);
        if(exact(e,"ExprOp2")) {
            const auto b=static_cast<const ExprOp2 *>(e);
            const auto code=op(b,false);
            uint32_t lhs,rhs;
            if(!code) return reject("unrecognized resolved signed arithmetic builtin");
            if(!expr(fn,b->left,lhs,depth+1) || !expr(fn,b->right,rhs,depth+1)) return false;
            return append(e,code,lhs,rhs,0,id,ZDAS_TYPE_I32);
        }
        return reject("unsupported signed expression kind");
    }
    bool branch(const Function *fn,const Expression *source,const Expression *condition,
            const Expression *yes,const Expression *no,uint32_t &id) {
        if(!exact(condition,"ExprOp2") || !bool_type(condition->type)) return reject("unsupported signed predicate");
        const auto cmp=static_cast<const ExprOp2 *>(condition);
        const auto code=op(cmp,true);
        if(!code) return reject("unrecognized resolved signed comparison");
        uint32_t lhs,rhs,cond,y,n;
        if(!expr(fn,cmp->left,lhs) || !expr(fn,cmp->right,rhs) ||
                !append(condition,code,lhs,rhs,0,cond,ZDAS_TYPE_BOOL) ||
                !expr(fn,yes,y) || !expr(fn,no,n)) return false;
        return append(source,ZDAS_OP_IF_I32,cond,y,n,id,ZDAS_TYPE_I32);
    }
    bool buildSigned(const Function *fn) {
        if(!fn || !fn->exports || fn->builtIn || fn->generator || fn->lambda || fn->isClassMethod ||
                fn->copyOnReturn || fn->moveOnReturn || fn->hasObservableEffects() || fn->mayRaise() ||
                fn->arguments.size()!=2 || !int_type(fn->result) || !int_type(fn->arguments[0]->type) ||
                !int_type(fn->arguments[1]->type)) return reject("unsupported signed signature/effects");
        if(!exact(fn->body,"ExprBlock")) return reject("signed body not block");
        const auto b=static_cast<const ExprBlock *>(fn->body);
        if(b->list.size()!=1 || !b->finalList.empty() || !b->arguments.empty() ||
                b->isClosure || b->copyOnReturn || b->moveOnReturn) return reject("unsupported signed block");
        uint32_t root;
        const auto first=b->list[0];
        if(const auto ret=singleReturn(first)) {
            if(exact(ret->subexpr,"ExprOp3")) {
                const auto tern=static_cast<const ExprOp3 *>(ret->subexpr);
                if(tern->op!="?" || tern->func || !int_type(tern->type) ||
                        !branch(fn,tern,tern->subexpr,tern->left,tern->right,root)) return reject(reason?reason:"unsupported signed conditional");
            } else if(!expr(fn,ret->subexpr,root)) return false;
        } else if(exact(first,"ExprIfThenElse")) {
            const auto cond=static_cast<const ExprIfThenElse *>(first);
            const auto yes=singleReturn(cond->if_true),no=singleReturn(cond->if_false);
            if(cond->isStatic || !yes || !no || !branch(fn,cond,cond->cond,yes->subexpr,no->subexpr,root))
                return reject(reason?reason:"unsupported signed if");
        } else return reject("unsupported signed body");
        parameter_types={ZDAS_TYPE_I32,ZDAS_TYPE_I32};
        snapshot={ZDAS_BRIDGE_V6,uint32_t(sizeof(zdas_function_v1)),ZDAS_TYPE_I32,2,node_count,root,0,0,
            fn->getMangledNameHash(),parameter_types.data(),nodes.data()};
        return true;
    }
    bool signedOracle(Context &ctx,ModuleGroup &modules,SimFunction *fn) {
        if(!fn || fn->aotFunction || fn->jitFunction || fn->aot || fn->jit || !fn->code ||
                !verifyCall<int32_t,int32_t,int32_t>(fn->debugInfo,modules)) return reject("stock signed signature unavailable");
        uint32_t i=0;
        const auto eval=[&](int32_t a,int32_t b){
            vec4f args[2]{cast<int32_t>::from(a),cast<int32_t>::from(b)};
            const auto value=ctx.evalWithCatch(fn,args);
            if(ctx.getException()) return false;
            signed_cases[i++]={a,b,cast<int32_t>::to(value)};
            return true;
        };
        if(!eval(40,-2) || !eval(-7,13) || !eval(INT32_MAX,2)) return reject("stock signed panic");
        const int32_t edges[]{INT32_MIN,INT32_MIN+1,-1,0,1,INT32_MAX-1,INT32_MAX};
        for(auto a:edges)for(auto b:edges)if(!eval(a,b))return reject("stock signed boundary panic");
        return i==signed_cases.size();
    }
};

int compile_signed_probe(const char *script,const char *const *names,uint32_t count,
        zdas_signed_consumer_v6 consume,void *user,char *diag,size_t cap) {
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    const auto program=compileDaScript(script,access,logs,modules);
    if(!program || program->failed()) {
        diagnostic(diag,cap,program && !program->errors.empty()?program->errors[0].what.c_str():"signed compile failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    std::array<SignedExported,ZDAS_MAX_PARAMS_V1> items;
    for(uint32_t i=0;i<count;++i) {
        auto fn=program->getThisModule()->findUniqueFunction(names[i]);
        if(!fn || fn->module!=program->getThisModule() || fn->name!=names[i] || !items[i].buildSigned(fn)) {
            diagnostic(diag,cap,items[i].reason?items[i].reason:"missing signed export");
            return ZDAS_FRONTEND_EXPORT_REFUSED;
        }
    }
    Context ctx(program->getContextStackSize());
    if(!simulateProgram(program,ctx,logs)) { diagnostic(diag,cap,"signed stock simulation failed"); return ZDAS_FRONTEND_INTERPRETER_FAILED; }
    for(uint32_t i=0;i<count;++i) {
        bool unique=false;
        auto fn=ctx.findFunction(names[i],unique);
        if(!unique || !items[i].signedOracle(ctx,modules,fn)) {
            diagnostic(diag,cap,items[i].reason); return ZDAS_FRONTEND_INTERPRETER_FAILED;
        }
    }
    for(uint32_t i=0;i<count;++i)
        if(consume(user,names[i],&items[i].snapshot,items[i].signed_cases.data(),uint32_t(items[i].signed_cases.size()))) {
            diagnostic(diag,cap,"signed native consumer failed");return ZDAS_FRONTEND_CONSUMER_FAILED;
        }
    diagnostic(diag,cap,"OK");return ZDAS_FRONTEND_OK;
}

// V9 producer: I32(I32,I32) whose body may divide, take a remainder, shift and cast between int
// and uint. Raise kinds and positions come from the stock interpreter, never from this file.
struct IntegerExported : Exported {
    std::array<zdas_eval_pair_i32_v9,ZDAS_INTEGER_CASES_V9> integer_cases{};
    // Position the stock node reports when it raises, by node id.
    std::array<const LineInfo *,ZDAS_MAX_NODES_V1> positions{};

    static uint32_t tag(const TypeDecl *type,bool allow_lvalue=false) {
        return int_type(type,allow_lvalue)?ZDAS_TYPE_I32:uint_type(type,allow_lvalue)?ZDAS_TYPE_U32:0;
    }
    static const char *message(uint32_t kind) {
        return kind==ZDAS_RAISE_DIV_ZERO?"division by zero":kind==ZDAS_RAISE_DIV_OVERFLOW?"division overflow":
            kind==ZDAS_RAISE_MOD_ZERO?"division by zero in modulo":nullptr;
    }
    bool param(const Function *fn,const ExprVar *v,uint32_t &id) {
        if(!int_type(v->type,true) || !v->argument || v->local || v->block ||
                v->write || v->underClone || v->argumentIndex<0) return reject("not a plain int argument read");
        const auto idx=uint32_t(v->argumentIndex);
        if(idx>=fn->arguments.size() || v->variable!=fn->arguments[idx] || !int_type(fn->arguments[idx]->type))
            return reject("int argument identity/type mismatch");
        return append(v,ZDAS_OP_PARAM,idx,0,0,id,ZDAS_TYPE_I32);
    }
    // Resolved operator of `type` operands, 0 when V9 does not know it. Only / and % may raise.
    static uint32_t op(const ExprOp2 *expr,uint32_t type,bool comparison) {
        const auto fn=expr->func;
        if(!fn || fn->module!=Module::require("$") || !fn->builtIn || !fn->policyBased ||
                fn->callBased || fn->interopFn || fn->hasObservableEffects() || fn->arguments.size()!=2 ||
                (comparison?!bool_type(fn->result):tag(fn->result)!=type) ||
                tag(fn->arguments[0]->type)!=type || tag(fn->arguments[1]->type)!=type || expr->op!=fn->name) return 0;
        const auto name=fn->getAotBasicName();
        const bool is_signed=type==ZDAS_TYPE_I32;
        if(comparison) {
            if(fn->mayRaise())return 0;
            if(expr->op=="<" && name=="Less")return is_signed?ZDAS_OP_CMP_SLT:ZDAS_OP_CMP_ULT;
            if(expr->op=="<=" && name=="LessEqu")return is_signed?ZDAS_OP_CMP_SLE:ZDAS_OP_CMP_ULE;
            if(expr->op==">" && name=="Gt")return is_signed?ZDAS_OP_CMP_SGT:ZDAS_OP_CMP_UGT;
            if(expr->op==">=" && name=="GtEqu")return is_signed?ZDAS_OP_CMP_SGE:ZDAS_OP_CMP_UGE;
            if(expr->op=="==" && name=="Equ")return ZDAS_OP_CMP_EQ;
            if(expr->op=="!=" && name=="NotEqu")return ZDAS_OP_CMP_NE;
            return 0;
        }
        if(expr->op=="/" && name=="Div")return ZDAS_OP_DIV;
        if(expr->op=="%" && name=="Mod")return ZDAS_OP_MOD;
        if(fn->mayRaise())return 0;
        if(expr->op=="+" && name=="Add")return ZDAS_OP_ADD_WRAP;
        if(expr->op=="-" && name=="Sub")return ZDAS_OP_SUB_WRAP;
        if(expr->op=="*" && name=="Mul")return ZDAS_OP_MUL_WRAP;
        if(expr->op=="<<" && name=="BinShl")return ZDAS_OP_SHL;
        if(expr->op==">>" && name=="BinShr")return ZDAS_OP_SHR;
        return 0;
    }
    // int(uint) or uint(int): the stock SimNode_Cast between two 32-bit integers.
    static bool cast_call(const ExprCall *call,uint32_t to) {
        const auto fn=call->func;
        const bool to_int=to==ZDAS_TYPE_I32;
        return fn && !call->callFlags && call->arguments.size()==1 && fn->arguments.size()==1 &&
            fn->module==Module::require("$") && fn->builtIn && !fn->policyBased && !fn->callBased && !fn->interopFn &&
            !fn->hasObservableEffects() && !fn->mayRaise() && fn->name==(to_int?"int":"uint") && call->name==fn->name &&
            fn->getAotBasicName()==(to_int?"int32_t":"uint32_t") && tag(fn->result)==to &&
            tag(fn->arguments[0]->type)==(to_int?ZDAS_TYPE_U32:ZDAS_TYPE_I32);
    }
    bool expr(const Function *fn,const Expression *e,uint32_t &id,unsigned depth=0) {
        if(depth>128 || !e) return reject("integer expression missing/depth limit");
        if(exact(e,"ExprVar")) {
            const auto v=static_cast<const ExprVar *>(e);
            if(e->type && e->type->ref && !v->r2v) return reject("unconverted int lvalue");
            return param(fn,v,id);
        }
        const auto type=tag(e->type);
        if(!type) return reject("expression is not int or uint by value");
        if(exact(e,"ExprRef2Value")) {
            const auto v=static_cast<const ExprRef2Value *>(e);
            if(!exact(v->subexpr,"ExprVar")) return reject("int non-argument reference");
            return param(fn,static_cast<const ExprVar *>(v->subexpr),id);
        }
        if(exact(e,"ExprConstInt"))
            return append(e,ZDAS_OP_CONST_I32,0,0,uint32_t(static_cast<const ExprConstInt *>(e)->getValue()),id,ZDAS_TYPE_I32);
        if(exact(e,"ExprConstUInt"))
            return append(e,ZDAS_OP_CONST_U32,0,0,static_cast<const ExprConstUInt *>(e)->getValue(),id,ZDAS_TYPE_U32);
        if(exact(e,"ExprCall")) {
            const auto call=static_cast<const ExprCall *>(e);
            uint32_t value;
            if(!cast_call(call,type)) return reject("call is not a cast between int and uint");
            return expr(fn,call->arguments[0],value,depth+1) && append(e,ZDAS_OP_CAST,value,0,0,id,type);
        }
        if(exact(e,"ExprOp2")) {
            const auto b=static_cast<const ExprOp2 *>(e);
            const auto code=op(b,type,false);
            uint32_t lhs,rhs;
            if(!code) return reject("integer operator is not one of + - * / % << >>");
            if(!expr(fn,b->left,lhs,depth+1) || !expr(fn,b->right,rhs,depth+1) ||
                    !append(e,code,lhs,rhs,0,id,type)) return false;
            positions[id]=&b->at;
            return true;
        }
        return reject("unsupported integer expression kind");
    }
    bool branch(const Function *fn,const Expression *source,const Expression *condition,
            const Expression *yes,const Expression *no,uint32_t &id) {
        if(!exact(condition,"ExprOp2") || !bool_type(condition->type)) return reject("unsupported integer predicate");
        const auto cmp=static_cast<const ExprOp2 *>(condition);
        const auto type=cmp->left?tag(cmp->left->type,true):0;
        const auto code=type?op(cmp,type,true):0;
        if(!code) return reject("unrecognized resolved integer comparison");
        uint32_t lhs,rhs,cond,y,n;
        if(!expr(fn,cmp->left,lhs) || !expr(fn,cmp->right,rhs) ||
                !append(condition,code,lhs,rhs,0,cond,ZDAS_TYPE_BOOL) ||
                !expr(fn,yes,y) || !expr(fn,no,n)) return false;
        return append(source,ZDAS_OP_IF_I32,cond,y,n,id,ZDAS_TYPE_I32);
    }
    bool buildInteger(const Function *fn) {
        if(!fn || !fn->exports || fn->builtIn || fn->generator || fn->lambda || fn->isClassMethod ||
                fn->copyOnReturn || fn->moveOnReturn || fn->hasObservableEffects() ||
                fn->arguments.size()!=2 || !int_type(fn->result) || !int_type(fn->arguments[0]->type) ||
                !int_type(fn->arguments[1]->type)) return reject("unsupported integer signature/effects");
        if(!exact(fn->body,"ExprBlock")) return reject("integer body not block");
        const auto b=static_cast<const ExprBlock *>(fn->body);
        if(b->list.size()!=1 || !b->finalList.empty() || !b->arguments.empty() ||
                b->isClosure || b->copyOnReturn || b->moveOnReturn) return reject("unsupported integer block");
        uint32_t root;
        const auto first=b->list[0];
        if(const auto ret=singleReturn(first)) {
            if(exact(ret->subexpr,"ExprOp3")) {
                const auto tern=static_cast<const ExprOp3 *>(ret->subexpr);
                if(tern->op!="?" || tern->func || !int_type(tern->type) ||
                        !branch(fn,tern,tern->subexpr,tern->left,tern->right,root)) return reject(reason?reason:"unsupported integer conditional");
            } else if(!expr(fn,ret->subexpr,root)) return false;
        } else if(exact(first,"ExprIfThenElse")) {
            const auto cond=static_cast<const ExprIfThenElse *>(first);
            const auto yes=singleReturn(cond->if_true),no=singleReturn(cond->if_false);
            if(cond->isStatic || !yes || !no || !branch(fn,cond,cond->cond,yes->subexpr,no->subexpr,root))
                return reject(reason?reason:"unsupported integer if");
        } else return reject("unsupported integer body");
        parameter_types={ZDAS_TYPE_I32,ZDAS_TYPE_I32};
        snapshot={ZDAS_BRIDGE_V9,uint32_t(sizeof(zdas_function_v1)),ZDAS_TYPE_I32,2,node_count,root,0,0,
            fn->getMangledNameHash(),parameter_types.data(),nodes.data()};
        return true;
    }
    // Kind and position a packed native status names, or 0 when no node of this record can raise it.
    uint32_t raised(uint32_t status,const LineInfo *&at) const {
        const auto kind=status&((1u<<ZDAS_RAISE_NODE_SHIFT)-1),id=status>>ZDAS_RAISE_NODE_SHIFT;
        if(!kind || id>=node_count || !positions[id]) return 0;
        const auto &node=nodes[id];
        const bool possible=kind==ZDAS_RAISE_MOD_ZERO?node.op==ZDAS_OP_MOD:
            node.op==ZDAS_OP_DIV && (kind==ZDAS_RAISE_DIV_ZERO || node.type_tag==ZDAS_TYPE_I32);
        if(!possible) return 0;
        at=positions[id];
        return kind;
    }
    bool integerOracle(Context &ctx,ModuleGroup &modules,SimFunction *fn) {
        if(!fn || fn->aotFunction || fn->jitFunction || fn->aot || fn->jit || !fn->code ||
                !verifyCall<int32_t,int32_t,int32_t>(fn->debugInfo,modules)) return reject("stock integer signature unavailable");
        const int32_t edges[]{INT32_MIN,INT32_MIN+1,-32,-7,-1,0,1,5,33,INT32_MAX};
        uint32_t i=0;
        for(auto a:edges)for(auto b:edges) {
            vec4f args[2]{cast<int32_t>::from(a),cast<int32_t>::from(b)};
            const auto value=ctx.evalWithCatch(fn,args);
            auto &sample=integer_cases[i++];
            sample={a,b,0,ZDAS_RAISE_NONE,0,0};
            const auto error=ctx.getException();
            if(!error) { sample.result=cast<int32_t>::to(value); continue; }
            // The stock interpreter ends every error text with one line feed.
            for(uint32_t kind=ZDAS_RAISE_DIV_ZERO;kind<=ZDAS_RAISE_MOD_ZERO;++kind)
                if(std::string(message(kind))+"\n"==error) sample.raise=kind;
            sample.line=ctx.exceptionAt.line; sample.column=ctx.exceptionAt.column;
            ctx.clearException();
            if(!sample.raise) return reject("stock integer function raised an unknown error");
        }
        return i==integer_cases.size();
    }
};

int compile_integer_probe(const char *script,const char *const *names,uint32_t count,
        zdas_integer_consumer_v9 consume,void *user,char *diag,size_t cap) {
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    const auto program=compileDaScript(script,access,logs,modules);
    if(!program || program->failed()) {
        diagnostic(diag,cap,program && !program->errors.empty()?program->errors[0].what.c_str():"integer compile failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    std::vector<IntegerExported> items(count);
    for(uint32_t i=0;i<count;++i) {
        auto fn=program->getThisModule()->findUniqueFunction(names[i]);
        if(!fn || fn->module!=program->getThisModule() || fn->name!=names[i] || !items[i].buildInteger(fn)) {
            diagnostic(diag,cap,items[i].reason?items[i].reason:"missing integer export");
            return ZDAS_FRONTEND_EXPORT_REFUSED;
        }
    }
    Context ctx(program->getContextStackSize());
    if(!simulateProgram(program,ctx,logs)) { diagnostic(diag,cap,"integer stock simulation failed"); return ZDAS_FRONTEND_INTERPRETER_FAILED; }
    for(uint32_t i=0;i<count;++i) {
        bool unique=false;
        auto fn=ctx.findFunction(names[i],unique);
        if(!unique || !items[i].integerOracle(ctx,modules,fn)) {
            diagnostic(diag,cap,items[i].reason); return ZDAS_FRONTEND_INTERPRETER_FAILED;
        }
    }
    for(uint32_t i=0;i<count;++i)
        if(consume(user,names[i],&items[i].snapshot,items[i].integer_cases.data(),uint32_t(items[i].integer_cases.size()))) {
            diagnostic(diag,cap,"integer native consumer failed");return ZDAS_FRONTEND_CONSUMER_FAILED;
        }
    diagnostic(diag,cap,"OK");return ZDAS_FRONTEND_OK;
}

template<class FP> struct FpExported : Exported {
    static constexpr bool is32 = std::is_same_v<FP,float>;
    using Bits = std::conditional_t<is32,uint32_t,uint64_t>;
    using Case = std::conditional_t<is32,zdas_eval_pair_f32_v7,zdas_eval_pair_f64_v8>;
    static constexpr uint32_t type_tag = is32?ZDAS_TYPE_F32:ZDAS_TYPE_F64;
    static constexpr uint32_t version = is32?ZDAS_BRIDGE_V7:ZDAS_BRIDGE_V8;
    static constexpr uint32_t const_op = is32?ZDAS_OP_CONST_F32:ZDAS_OP_CONST_F64;
    static constexpr uint32_t if_op = is32?ZDAS_OP_IF_F32:ZDAS_OP_IF_F64;
    static bool fp_type(const TypeDecl *t,bool allow=false) {
        if constexpr(is32) return float_type(t,allow);
        else return double_type(t,allow);
    }
    static Bits bits(FP v) {
        if constexpr(is32) return raw_float(v);
        else return raw_double(v);
    }
    static FP from_bits(Bits u) {
        if constexpr(is32) return from_float_bits(u);
        else return from_double_bits(u);
    }
    std::array<Case,256> float_cases{};
    bool param(const Function *fn,const ExprVar *v,uint32_t &id) {
        if(!fp_type(v->type,true) || !v->argument || v->local || v->block ||
                v->write || v->underClone || v->argumentIndex<0) return reject("not a plain float argument read");
        const auto idx=uint32_t(v->argumentIndex);
        if(idx>=fn->arguments.size() || v->variable!=fn->arguments[idx] || !fp_type(fn->arguments[idx]->type))
            return reject("float argument identity/type mismatch");
        return append(v,ZDAS_OP_PARAM,idx,0,0,id,type_tag);
    }
    static uint32_t op(const ExprOp2 *expr,bool comparison) {
        const auto fn=expr->func;
        if(!fn || fn->module!=Module::require("$") || !fn->builtIn || !fn->policyBased ||
                fn->callBased || fn->interopFn || fn->hasObservableEffects() || fn->mayRaise() ||
                fn->arguments.size()!=2 || (comparison?!bool_type(fn->result):!fp_type(fn->result)) ||
                !fp_type(fn->arguments[0]->type) || !fp_type(fn->arguments[1]->type) || expr->op!=fn->name) return 0;
        const auto name=fn->getAotBasicName();
        if(!comparison) {
            if(expr->op=="+" && name=="Add")return ZDAS_OP_FADD;
            if(expr->op=="-" && name=="Sub")return ZDAS_OP_FSUB;
            if(expr->op=="*" && name=="Mul")return ZDAS_OP_FMUL;
        } else {
            if(expr->op=="<" && name=="Less")return ZDAS_OP_FCMP_OLT;
            if(expr->op=="<=" && name=="LessEqu")return ZDAS_OP_FCMP_OLE;
            if(expr->op==">" && name=="Gt")return ZDAS_OP_FCMP_OGT;
            if(expr->op==">=" && name=="GtEqu")return ZDAS_OP_FCMP_OGE;
            if(expr->op=="==" && name=="Equ")return ZDAS_OP_FCMP_OEQ;
            if(expr->op=="!=" && name=="NotEqu")return ZDAS_OP_FCMP_UNE;
        }
        return 0;
    }
    bool expr(const Function *fn,const Expression *e,uint32_t &id,unsigned depth=0) {
        if(depth>128 || !e) return reject("float expression missing/depth limit");
        if(exact(e,"ExprVar")) {
            const auto v=static_cast<const ExprVar *>(e);
            if(e->type && e->type->ref && !v->r2v) return reject("unconverted float lvalue");
            return param(fn,v,id);
        }
        if(!fp_type(e->type)) return reject("expression is not required FP type by value");
        if(exact(e,"ExprRef2Value")) {
            const auto v=static_cast<const ExprRef2Value *>(e);
            if(!exact(v->subexpr,"ExprVar")) return reject("float non-argument reference");
            return param(fn,static_cast<const ExprVar *>(v->subexpr),id);
        }
        if constexpr(is32) {
            if(exact(e,"ExprConstFloat")) return append(e,const_op,0,0,bits(static_cast<const ExprConstFloat *>(e)->getValue()),id,type_tag);
        } else {
            if(exact(e,"ExprConstDouble")) return append(e,const_op,0,0,bits(static_cast<const ExprConstDouble *>(e)->getValue()),id,type_tag);
        }
        if(exact(e,"ExprOp2")) {
            const auto b=static_cast<const ExprOp2 *>(e);
            const auto code=op(b,false);
            uint32_t lhs,rhs;
            if(!code) return reject("unrecognized resolved float arithmetic builtin");
            if(!expr(fn,b->left,lhs,depth+1) || !expr(fn,b->right,rhs,depth+1)) return false;
            return append(e,code,lhs,rhs,0,id,type_tag);
        }
        return reject("unsupported float expression kind");
    }
    bool branch(const Function *fn,const Expression *source,const Expression *condition,
            const Expression *yes,const Expression *no,uint32_t &id) {
        if(!exact(condition,"ExprOp2") || !bool_type(condition->type)) return reject("unsupported float predicate");
        const auto cmp=static_cast<const ExprOp2 *>(condition);
        const auto code=op(cmp,true);
        if(!code) return reject("unrecognized resolved float comparison");
        uint32_t lhs,rhs,cond,y,n;
        if(!expr(fn,cmp->left,lhs) || !expr(fn,cmp->right,rhs) ||
                !append(condition,code,lhs,rhs,0,cond,ZDAS_TYPE_BOOL) ||
                !expr(fn,yes,y) || !expr(fn,no,n)) return false;
        return append(source,if_op,cond,y,n,id,type_tag);
    }
    bool buildFloat(const Function *fn) {
        if(!fn || !fn->exports || fn->builtIn || fn->generator || fn->lambda || fn->isClassMethod ||
                fn->copyOnReturn || fn->moveOnReturn || fn->hasObservableEffects() || fn->mayRaise() ||
                fn->arguments.size()!=2 || !fp_type(fn->result) || !fp_type(fn->arguments[0]->type) ||
                !fp_type(fn->arguments[1]->type)) return reject("unsupported float signature/effects");
        if(!exact(fn->body,"ExprBlock")) return reject("float body not block");
        const auto b=static_cast<const ExprBlock *>(fn->body);
        if(b->list.size()!=1 || !b->finalList.empty() || !b->arguments.empty() ||
                b->isClosure || b->copyOnReturn || b->moveOnReturn) return reject("unsupported float block");
        uint32_t root;
        const auto first=b->list[0];
        if(const auto ret=singleReturn(first)) {
            if(exact(ret->subexpr,"ExprOp3")) {
                const auto tern=static_cast<const ExprOp3 *>(ret->subexpr);
                if(tern->op!="?" || tern->func || !fp_type(tern->type) ||
                        !branch(fn,tern,tern->subexpr,tern->left,tern->right,root)) return reject(reason?reason:"unsupported float conditional");
            } else if(!expr(fn,ret->subexpr,root)) return false;
        } else if(exact(first,"ExprIfThenElse")) {
            const auto cond=static_cast<const ExprIfThenElse *>(first);
            const auto yes=singleReturn(cond->if_true),no=singleReturn(cond->if_false);
            if(cond->isStatic || !yes || !no || !branch(fn,cond,cond->cond,yes->subexpr,no->subexpr,root))
                return reject(reason?reason:"unsupported float if");
        } else return reject("unsupported float body");
        parameter_types={type_tag,type_tag};
        snapshot={version,uint32_t(sizeof(zdas_function_v1)),type_tag,2,node_count,root,0,0,
            fn->getMangledNameHash(),parameter_types.data(),nodes.data()};
        return true;
    }
    bool floatOracle(Context &ctx,ModuleGroup &modules,SimFunction *fn) {
        if(!fn || fn->aotFunction || fn->jitFunction || fn->aot || fn->jit || !fn->code ||
                !verifyCall<FP,FP,FP>(fn->debugInfo,modules)) return reject("stock FP signature unavailable");
        constexpr uint32_t e32[]{0,0x80000000U,0x3f800000U,0xbf800000U,0x7f800000U,0xff800000U,
            0x7fc12345U,0xffc54321U,0x7f800001U,1,0x80000001U,0x00800000U,0x7f7fffffU,0xff7fffffU,0x3f800001U,0xbf800001U};
        constexpr uint64_t e64[]{0,0x8000000000000000ULL,0x3ff0000000000000ULL,0xbff0000000000000ULL,
            0x7ff0000000000000ULL,0xfff0000000000000ULL,0x7ff8123456789abcULL,0xfff854321fedcba9ULL,
            0x7ff0000000000001ULL,1,0x8000000000000001ULL,0x0010000000000000ULL,
            0x7fefffffffffffffULL,0xffefffffffffffffULL,0x3ff0000000000001ULL,0xbff0000000000001ULL};
        uint32_t i=0;
        for(size_t x=0;x<16;++x)for(size_t y=0;y<16;++y) {
            Bits a,b;
            if constexpr(is32) {a=e32[x];b=e32[y];} else {a=e64[x];b=e64[y];}
            vec4f args[2]{cast<FP>::from(from_bits(a)),cast<FP>::from(from_bits(b))};
            const auto value=ctx.evalWithCatch(fn,args);
            if(ctx.getException()) return reject("stock FP panic");
            float_cases[i++]={a,b,bits(cast<FP>::to(value))};
        }
        return i==float_cases.size();
    }
};

using FloatExported = FpExported<float>;
using DoubleExported = FpExported<double>;

template<class FP,class Consumer> int compile_fp_probe(const char *script,const char *const *names,uint32_t count,
        Consumer consume,void *user,char *diag,size_t cap) {
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    const auto program=compileDaScript(script,access,logs,modules);
    if(!program || program->failed()) {
        diagnostic(diag,cap,program && !program->errors.empty()?program->errors[0].what.c_str():"float compile failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    std::array<FpExported<FP>,ZDAS_MAX_PARAMS_V1> items;
    for(uint32_t i=0;i<count;++i) {
        auto fn=program->getThisModule()->findUniqueFunction(names[i]);
        if(!fn || fn->module!=program->getThisModule() || fn->name!=names[i] || !items[i].buildFloat(fn)) {
            diagnostic(diag,cap,items[i].reason?items[i].reason:"missing float export");
            return ZDAS_FRONTEND_EXPORT_REFUSED;
        }
    }
    Context ctx(program->getContextStackSize());
    if(!simulateProgram(program,ctx,logs)) { diagnostic(diag,cap,"float stock simulation failed"); return ZDAS_FRONTEND_INTERPRETER_FAILED; }
    for(uint32_t i=0;i<count;++i) {
        bool unique=false;
        auto fn=ctx.findFunction(names[i],unique);
        if(!unique || !items[i].floatOracle(ctx,modules,fn)) {
            diagnostic(diag,cap,items[i].reason); return ZDAS_FRONTEND_INTERPRETER_FAILED;
        }
    }
    for(uint32_t i=0;i<count;++i)
        if(consume(user,names[i],&items[i].snapshot,items[i].float_cases.data(),uint32_t(items[i].float_cases.size()))) {
            diagnostic(diag,cap,"float native consumer failed");return ZDAS_FRONTEND_CONSUMER_FAILED;
        }
    diagnostic(diag,cap,"OK");return ZDAS_FRONTEND_OK;
}

struct LoopExported : Exported {
    zdas_loop_v3 loop_snapshot{};
    std::array<zdas_loop_eval_v3, ZDAS_FRONTEND_LOOP_CASES_V3> loop_cases{};

    static bool plainBlock(const ExprBlock *block, size_t count) {
        return block->list.size() == count && block->finalList.empty() && block->arguments.empty() &&
            !block->isClosure && !block->copyOnReturn && !block->moveOnReturn;
    }

    static const Expression *singleStatement(const Expression *expr) {
        if (exact(expr, "ExprBlock")) {
            const auto block = static_cast<const ExprBlock *>(expr);
            return plainBlock(block, 1) ? block->list[0] : nullptr;
        }
        return expr;
    }

    const Expression *assignmentRhs(const Expression *stmt) {
        stmt = singleStatement(stmt);
        if (!exact(stmt, "ExprCopy")) { reject("loop body is not a plain assignment"); return nullptr; }
        const auto copy = static_cast<const ExprCopy *>(stmt);
        if (copy->op != "=" || copy->func || copy->callFlags || copy->copyFlags || !exact(copy->left, "ExprVar")) {
            reject("unsupported loop assignment convention"); return nullptr;
        }
        const auto dst = static_cast<const ExprVar *>(copy->left);
        if (dst->variable != loop_acc || !uint_type(dst->type, true) || !dst->type->ref || !dst->local ||
                dst->argument || dst->block || !dst->write || dst->r2v) {
            reject("loop assignment must write exact local accumulator"); return nullptr;
        }
        return copy->right;
    }

    static bool argumentRead(const ExprVar *var, const Function *fun, unsigned index, bool allow_ref) {
        return var->argument && !var->local && !var->block && !var->write && !var->underClone &&
            var->argumentIndex == int(index) && var->variable == fun->arguments[index] &&
            (allow_ref || !var->type->ref);
    }

    bool buildLoop(const Function *fun) {
        if (!fun || !fun->exports || fun->builtIn || fun->generator || fun->lambda ||
                fun->isClassMethod || fun->copyOnReturn || fun->moveOnReturn || fun->hasObservableEffects() || fun->mayRaise() ||
                fun->arguments.size() != 2 || !uint_type(fun->result) || !uint_type(fun->arguments[0]->type) ||
                !int_type(fun->arguments[1]->type)) return reject("unsupported V3 signature/effects");
        if (!exact(fun->body, "ExprBlock")) return reject("V3 body is not a block");
        const auto block = static_cast<const ExprBlock *>(fun->body);
        if (!plainBlock(block, 3) || !exact(block->list[0], "ExprLet") || !exact(block->list[1], "ExprFor")) return reject("V3 requires let, for, return");
        const auto let = static_cast<const ExprLet *>(block->list[0]);
        if (let->letFlags || let->variables.size() != 1) return reject("V3 requires exactly one plain local");
        const auto acc = let->variables[0];
        if (!acc || !uint_type(acc->type) || acc->type->constant || acc->global || acc->inScope || acc->capture_as_ref ||
                acc->init_via_move || acc->init_via_clone || acc->aliasCMRES || !exact(acc->init, "ExprVar")) return reject("V3 accumulator is not by-value seed local");
        const auto init = static_cast<const ExprVar *>(acc->init);
        if (!uint_type(init->type, true) || !argumentRead(init, fun, 0, true)) return reject("V3 initializer is not exact seed argument");
        loop_acc = acc;
        const auto for_loop = static_cast<const ExprFor *>(block->list[1]);
        if (for_loop->iterators.size() != 1 || for_loop->iteratorVariables.size() != 1 || for_loop->sources.size() != 1 ||
                !for_loop->annotations.empty() || !exact(for_loop->sources[0], "ExprCall")) return reject("V3 requires one plain resolved range iterator");
        for (const auto tag : for_loop->iteratorsTags) if (tag) return reject("V3 iterator tags unsupported");
        for (const auto exp : for_loop->iteratorsTupleExpansion) if (exp) return reject("V3 tuple iterator unsupported");
        const auto iter = for_loop->iteratorVariables[0];
        if (!iter || !int_type(iter->type) || iter->global || iter->inScope || iter->capture_as_ref || iter == acc) return reject("V3 iterator must be by-value signed int");
        loop_iterator = iter;
        const auto range_call = static_cast<const ExprCall *>(for_loop->sources[0]);
        const auto is_range = [](const TypeDecl *type) { return type && type->isSimpleType(Type::tRange) && !type->isRefType() && !type->ref && !type->temporary; };
        if (!pureConstructor(range_call, "range", "mk_range") || !is_range(range_call->type) || !is_range(range_call->func->result) ||
                !exact(range_call->arguments[0], "ExprVar")) return reject("V3 range is not exact signed [0,n) constructor");
        const auto bound = static_cast<const ExprVar *>(range_call->arguments[0]);
        if (!int_type(bound->type) || !argumentRead(bound, fun, 1, false)) return reject("V3 range bound is not exact signed n argument");
        const auto ret = singleReturn(block->list[2]);
        if (!ret || !exact(ret->subexpr, "ExprVar")) return reject("V3 final return is not plain accumulator");
        const auto result = static_cast<const ExprVar *>(ret->subexpr);
        if (result->variable != loop_acc || !uint_type(result->type) || !result->local || result->argument || result->block ||
                result->write || result->underClone) return reject("V3 final return identity/type mismatch");
        const auto body = singleStatement(for_loop->body);
        uint32_t return_node, version = ZDAS_BRIDGE_V1;
        if (exact(body, "ExprIfThenElse")) {
            const auto branch = static_cast<const ExprIfThenElse *>(body);
            if (branch->isStatic) return reject("V3 static branch unsupported");
            const auto yes = assignmentRhs(branch->if_true), no = assignmentRhs(branch->if_false);
            if (!yes || !no || !conditional(fun, branch, branch->cond, yes, no, return_node)) return false;
            version = ZDAS_BRIDGE_V2;
        } else {
            const auto value = assignmentRhs(body);
            if (!value || !expression(fun, value, return_node)) return false;
        }
        const uint64_t id = fun->getMangledNameHash();
        snapshot = {version, uint32_t(sizeof(zdas_function_v1)), ZDAS_TYPE_U32, 2, node_count, return_node, 0, 0,
            id, parameter_types.data(), nodes.data()};
        loop_snapshot = {ZDAS_BRIDGE_V3, uint32_t(sizeof(zdas_loop_v3)), ZDAS_LOOP_RANGE_I32_ACC_U32,
            ZDAS_TYPE_U32, ZDAS_TYPE_U32, ZDAS_TYPE_I32, ZDAS_TYPE_I32, ZDAS_TYPE_U32,
            uint32_t(version == ZDAS_BRIDGE_V2 ? ZDAS_LOOP_BRANCH_BLOCKS : ZDAS_LOOP_SCALAR_BLOCKS), 0, id, snapshot};
        return true;
    }

    bool loopOracle(Context &ctx, ModuleGroup &modules, SimFunction *fn) {
        if (!fn || fn->aotFunction || fn->jitFunction || fn->aot || fn->jit || !fn->code ||
                !verifyCall<uint32_t, uint32_t, int32_t>(fn->debugInfo, modules)) return reject("stock V3 interpreter signature unavailable");
        uint32_t index = 0;
        const auto eval = [&](uint32_t seed, int32_t n) {
            vec4f args[2]{cast<uint32_t>::from(seed), cast<int32_t>::from(n)};
            const vec4f result = ctx.evalWithCatch(fn, args);
            if (ctx.getException()) return false;
            loop_cases[index++] = {seed, n, cast<uint32_t>::to(result)};
            return true;
        };
        const uint32_t seeds[]{0, 1, 2, 0x7fffffffU, 0x80000000U, 0xfffffffeU, UINT32_MAX};
        const int32_t bounds[]{INT32_MIN, -7, -1, 0, 1, 2, 7, 31};
        for (auto seed : seeds) for (auto n : bounds) if (!eval(seed, n)) return reject("stock V3 boundary panic");
        for (uint32_t r = 0; r < 8; ++r) if (!eval(123456789U + r, 100000)) return reject("stock V3 benchmark panic");
        return eval(0, 100000) && eval(UINT32_MAX, 100000) && index == loop_cases.size();
    }
};

uint64_t monotonic_ns() {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

int compile_loop_prepare(const char *script, const char *const *names, uint32_t count,
        zdas_loop_prepare_consumer_v3 consume, void *user, zdas_loop_prepare_times_v3 &timing, char *diag, size_t cap) {
    auto start = monotonic_ns();
    TextWriter logs; ModuleGroup modules; auto access = make_smart<FsFileAccess>();
    const auto program = compileDaScript(script, access, logs, modules);
    timing.frontend_ns = monotonic_ns() - start;
    if (!program || program->failed()) {
        diagnostic(diag, cap, program && !program->errors.empty() ? program->errors[0].what.c_str() : "upstream loop compilation failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    start = monotonic_ns();
    std::array<LoopExported, ZDAS_MAX_PARAMS_V1> exported;
    for (uint32_t i = 0; i < count; ++i) {
        auto fun = program->getThisModule()->findUniqueFunction(names[i]);
        if (!fun || fun->module != program->getThisModule() || fun->name != names[i] || !exported[i].buildLoop(fun)) {
            diagnostic(diag, cap, exported[i].reason ? exported[i].reason : "V3 function missing/ambiguous");
            return ZDAS_FRONTEND_EXPORT_REFUSED;
        }
    }
    timing.export_ns = monotonic_ns() - start;
    start = monotonic_ns();
    for (uint32_t i = 0; i < count; ++i) {
        if (consume(user, names[i], &exported[i].loop_snapshot) != 0) {
            diagnostic(diag, cap, "V3 prepare consumer failed"); return ZDAS_FRONTEND_CONSUMER_FAILED;
        }
    }
    timing.callback_ns = monotonic_ns() - start;
    diagnostic(diag, cap, "OK"); return ZDAS_FRONTEND_OK;
}

int compile_loop_and_probe(const char *script, const char *const *names, uint32_t count,
        zdas_loop_consumer_v3 consume, void *user, char *diag, size_t cap) {
    TextWriter logs;
    ModuleGroup modules;
    auto access = make_smart<FsFileAccess>();
    const auto program = compileDaScript(script, access, logs, modules);
    if (!program || program->failed()) {
        diagnostic(diag, cap, program && !program->errors.empty() ? program->errors[0].what.c_str() : "upstream loop compilation failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    std::array<LoopExported, ZDAS_MAX_PARAMS_V1> exported;
    for (uint32_t i = 0; i < count; ++i) {
        auto fun = program->getThisModule()->findUniqueFunction(names[i]);
        if (!fun || fun->module != program->getThisModule() || fun->name != names[i] || !exported[i].buildLoop(fun)) {
            diagnostic(diag, cap, exported[i].reason ? exported[i].reason : "V3 function missing/ambiguous");
            return ZDAS_FRONTEND_EXPORT_REFUSED;
        }
    }
    Context ctx(program->getContextStackSize());
    if (!simulateProgram(program, ctx, logs)) { diagnostic(diag, cap, "stock V3 simulation failed"); return ZDAS_FRONTEND_INTERPRETER_FAILED; }
    for (uint32_t i = 0; i < count; ++i) {
        bool unique = false;
        auto fn = ctx.findFunction(names[i], unique);
        if (!unique || !exported[i].loopOracle(ctx, modules, fn)) {
            diagnostic(diag, cap, exported[i].reason ? exported[i].reason : "V3 interpreter function ambiguous");
            return ZDAS_FRONTEND_INTERPRETER_FAILED;
        }
    }
    for (uint32_t i = 0; i < count; ++i) {
        if (consume(user, names[i], &exported[i].loop_snapshot, exported[i].loop_cases.data(), uint32_t(exported[i].loop_cases.size())) != 0) {
            diagnostic(diag, cap, "V3 native consumer failed"); return ZDAS_FRONTEND_CONSUMER_FAILED;
        }
    }
    diagnostic(diag, cap, "OK"); return ZDAS_FRONTEND_OK;
}

int compile_and_probe(const char *script, const char *const *names, uint32_t count,
        zdas_frontend_consumer_v1 consume, void *user, char *diag, size_t cap, bool allow_v2) {
    TextWriter logs;
    ModuleGroup modules;
    auto access = make_smart<FsFileAccess>();
    const auto program = compileDaScript(script, access, logs, modules);
    if (!program || program->failed()) {
        if (program && !program->errors.empty()) diagnostic(diag, cap, program->errors[0].what.c_str());
        else diagnostic(diag, cap, "upstream compilation failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    // All requested functions must export successfully before any native callback
    // fires. The adapter owns the Program throughout this extraction.
    std::array<Exported, ZDAS_MAX_PARAMS_V1> exported;
    for (uint32_t i = 0; i < count; ++i) {
        auto fun = program->getThisModule()->findUniqueFunction(names[i]);
        if (!fun || fun->module != program->getThisModule() || fun->name != names[i] || !exported[i].build(fun, allow_v2)) {
            diagnostic(diag, cap, exported[i].reason ? exported[i].reason : "function missing/ambiguous");
            return ZDAS_FRONTEND_EXPORT_REFUSED;
        }
    }
    Context ctx(program->getContextStackSize());
    if (!simulateProgram(program, ctx, logs)) {
        diagnostic(diag, cap, "upstream simulation failed");
        return ZDAS_FRONTEND_INTERPRETER_FAILED;
    }
    for (uint32_t i = 0; i < count; ++i) {
        bool unique = false;
        auto fn = ctx.findFunction(names[i], unique);
        if (!unique || !exported[i].oracle(ctx, modules, fn)) {
            diagnostic(diag, cap, exported[i].reason ? exported[i].reason : "interpreter function ambiguous");
            return ZDAS_FRONTEND_INTERPRETER_FAILED;
        }
    }
    for (uint32_t i = 0; i < count; ++i) {
        if (consume(user, names[i], &exported[i].snapshot, exported[i].cases.data(), uint32_t(exported[i].cases.size())) != 0) {
            diagnostic(diag, cap, "native consumer failed");
            return ZDAS_FRONTEND_CONSUMER_FAILED;
        }
    }
    diagnostic(diag, cap, "OK");
    return ZDAS_FRONTEND_OK;
}

// Diagnostic inventory only. Do not use its text as a lowering input or as
// evidence that an arbitrary node is supported. No Context or native callback.
struct ManagedInventory final : ConstVisitor {
    std::vector<const Function *> functions;
    std::vector<const Variable *> variables;
    std::vector<const Structure *> structures;
    unsigned depth = 0;
    unsigned nodes = 0;
    bool bounded = true;
    template<class T> unsigned id(std::vector<const T *> &items, const T *item) {
        if (!item) return 0;
        const auto where = std::find(items.begin(), items.end(), item);
        if (where != items.end()) return unsigned(where - items.begin()) + 1;
        if (items.size() >= 128) { bounded = false; return 0; }
        items.push_back(item);
        return unsigned(items.size());
    }
    void indent() const { std::printf("%*s", int(depth * 2), ""); }
    void decl(const Function *fun) {
        if (!fun) { std::printf(" fn=none"); return; }
        std::printf(" fn=#%u %s::%s aot=%s builtin=%d generated=%d effects=%d mayRaise=%d",
            id(functions,fun),fun->module ? fun->module->name.c_str() : "?",
            fun->name.c_str(),fun->getAotBasicName().c_str(),fun->builtIn,fun->generated,
            fun->hasObservableEffects(),fun->mayRaise());
    }
    void variable(const Variable *v) {
        std::printf(" var=#%u %s type=%s inScope=%d generated=%d",
            id(variables,v),v->name.c_str(),v->type ? v->type->describe().c_str() : "?",
            v->inScope,v->generated);
    }
    void structure(const Structure *st) {
        if (!st) return;
        const auto n = id(structures,st);
        std::printf(" struct=#%u %s size=%llu fields=%zu persistent=%d class=%d lambda=%d parent=%d",
            n,st->name.c_str(),(unsigned long long)st->getSizeOf64(),st->fields.size(),
            st->persistent,st->isClass,st->isLambda,st->parent != nullptr);
    }
    void preVisitLet(const ExprLet *, const Variable *v, bool) override {
        indent(); std::printf("LET"); variable(v); std::printf("\n");
    }
    void preVisitBlockFinal(const ExprBlock *) override {
        indent(); std::printf("FINAL_LIST\n");
    }
    void preVisitExpression(const Expression *e) override {
        ++nodes;
        indent(); std::printf("%s type=%s",e->__rtti,e->type ? e->type->describe().c_str() : "?");
        if (exact(e,"ExprBlock")) {
            const auto b=static_cast<const ExprBlock *>(e);
            std::printf(" list=%zu final=%zu",b->list.size(),b->finalList.size());
        } else if (exact(e,"ExprLet")) {
            std::printf(" inScope=%d",static_cast<const ExprLet *>(e)->inScope);
        } else if (exact(e,"ExprVar")) {
            const auto v=static_cast<const ExprVar *>(e);
            if(v->variable) variable(v->variable);
            std::printf(" write=%d local=%d argument=%d r2v=%d",v->write,v->local,v->argument,v->r2v);
        } else if (exact(e,"ExprNew")) {
            const auto n=static_cast<const ExprNew *>(e);
            std::printf(" initializer=%d stack=%d",n->initializer,n->allocate_on_stack);
            decl(n->func); if(n->typeexpr) structure(n->typeexpr->structType);
        } else if (exact(e,"ExprAscend")) {
            const auto n=static_cast<const ExprAscend *>(e);
            std::printf(" stack=%d",n->allocate_on_stack);
        } else if (exact(e,"ExprMakeStruct")) {
            const auto m=static_cast<const ExprMakeStruct *>(e);
            decl(m->constructor);
            if(m->makeType) structure(m->makeType->structType);
            for(const auto &st:m->structs) for(const auto &f:*st)
                std::printf(" init-field=%s flags=%u",f->name.c_str(),f->flags);
        } else if (exact(e,"ExprField")) {
            const auto f=static_cast<const ExprField *>(e);
            std::printf(" field=%s index=%d write=%d r2v=%d",f->name.c_str(),f->fieldIndex,f->write,f->r2v);
            if(f->fieldRef) { structure(f->fieldRef.owner); std::printf(" resolved-index=%d offset=%d",f->fieldRef.index,f->fieldRef->offset); }
        } else if (exact(e,"ExprDelete")) {
            const auto d=static_cast<const ExprDelete *>(e);
            std::printf(" native=%d size-operand=%d",d->native,d->sizeexpr!=nullptr);
        } else if (e->rtti_isCallFunc()) {
            const auto c=static_cast<const ExprCallFunc *>(e); decl(c->func);
        }
        if (exact(e,"ExprConstUInt")) std::printf(" value=%s",e->describe().c_str());
        std::printf("\n"); ++depth;
    }
    void visitExpression(const Expression *) override { --depth; }
    bool run(const Function *root) {
        id(functions,root);
        for(size_t i=0;i<functions.size();++i) {
            const Function *fn=functions[i];
            std::printf("FUNCTION"); decl(fn); std::printf(" result=%s\n",fn->result->describe().c_str());
            for(const auto &v:fn->arguments) { std::printf(" ARG"); variable(v); std::printf("\n"); }
            if (!fn->builtIn && fn->body) fn->body->visit(*this);
        }
        for(size_t i=0;i<structures.size();++i) {
            const Structure *st=structures[i];
            std::printf("STRUCTURE"); structure(st); std::printf("\n");
            for(const auto &f:st->fields)
                std::printf(" FIELD %s type=%s offset=%d flags=%u initializer=%d annotations=%zu\n",f.name.c_str(),f.type->describe().c_str(),f.offset,f.flags,f.init!=nullptr,f.annotation.size());
        }
        std::printf("INVENTORY: %zu declarations, %zu variables, %zu structures, %u nodes, identity-bound=%d; no simulation/managed callback\n",functions.size(),variables.size(),structures.size(),nodes,bounded);
        return bounded && depth==0;
    }
};

// Exact six-statement typed proof for the minimal explicit-owner fixture.
// Success establishes only the ordinary-path record shape; no execution,
// allocator substitution, OOM/error equivalence, general AST support.
struct ManagedSourceProof {
    const Structure *cell = nullptr;
    const Module *module = nullptr;
    const char *reason = "unsupported managed body";
    bool reject(const char *why) { reason = why; return false; }
    static bool shape(const TypeDecl *t, Type kind) {
        return t && t->baseType==kind && !t->temporary && !t->smartPtr && !t->smartPtrNative &&
            !t->annotation && !t->secondType && t->argTypes.empty();
    }
    bool cellType(const TypeDecl *t) const {
        return shape(t,Type::tStructure) && t->structType==cell && !t->firstType;
    }
    bool pointer(const TypeDecl *t) const {
        return shape(t,Type::tPointer) && cellType(t->firstType);
    }
    static const ExprBlock *block(const Expression *e,size_t count) {
        if(!exact(e,"ExprBlock")) return nullptr;
        const auto b=static_cast<const ExprBlock *>(e);
        return b->list.size()==count && b->finalList.empty() && b->arguments.empty() &&
            !b->isClosure && !b->copyOnReturn && !b->moveOnReturn ? b : nullptr;
    }
    static const Variable *local(const Expression *e) {
        if(!exact(e,"ExprLet")) return nullptr;
        const auto l=static_cast<const ExprLet *>(e);
        if(l->letFlags || l->variables.size()!=1) return nullptr;
        const auto v=l->variables[0];
        return v && !v->inScope && !v->generated && v->init && !v->type->ref ? v : nullptr;
    }
    static bool var(const Expression *e,const Variable *v,bool arg,bool write,bool r2v,bool under_clone=false) {
        if(!exact(e,"ExprVar")) return false;
        const auto x=static_cast<const ExprVar *>(e);
        return x->variable==v && x->argument==arg && x->local!=arg && !x->block &&
            x->underClone==under_clone && x->write==write && x->r2v==r2v;
    }
    static bool argRead(const Expression *e,const Function *fn,int i) {
        return var(e,fn->arguments[i],true,false,true) && uint_type(e->type) &&
            static_cast<const ExprVar *>(e)->argumentIndex==i;
    }
    static bool nullPtr(const Expression *e) {
        return exact(e,"ExprConstPtr") && shape(e->type,Type::tPointer) &&
            static_cast<const ExprConstPtr *>(e)->getValue()==nullptr &&
            !static_cast<const ExprConstPtr *>(e)->isSmartPtr;
    }
    static bool builtin(const Function *fn,const char *name,const char *aot,bool effects) {
        return fn && fn->module==Module::require("$") && fn->builtIn && !fn->interopFn &&
            !fn->callBased && fn->name==name && fn->getAotBasicName()==aot &&
            fn->hasObservableEffects()==effects && !fn->mayRaise() && fn->arguments.size()==2;
    }
    bool field(const Expression *e,const Variable *v,bool write) const {
        if(!exact(e,"ExprField") || !uint_type(e->type,true)) return false;
        const auto f=static_cast<const ExprField *>(e);
        return f->fieldRef.owner==cell && f->fieldRef.index==0 && f->name==cell->fields[0].name &&
            f->write==write && f->underClone==write && !f->annotation && !f->unsafeDeref &&
            f->value && pointer(f->value->type) && var(f->value,v,false,write,true);
    }
    bool finalizeDecl(const Function *f) const {
        return f && f->module==module && f->generated && !f->builtIn && !f->generator &&
            !f->lambda && !f->isClassMethod && !f->interopFn && f->name=="finalize" &&
            f->annotations.empty() && f->result && f->result->isVoid() && f->arguments.size()==1 &&
            f->useGlobalVariables.empty();
    }
    bool structFinalize(const Function *f) {
        if(!finalizeDecl(f) || f->mayRaise() || !cellType(f->arguments[0]->type)) return false;
        const auto b=block(f->body,1);
        if(!b || !exact(b->list[0],"ExprMemZero")) return false;
        const auto z=static_cast<const ExprMemZero *>(b->list[0]);
        return z->arguments.size()==1 && var(z->arguments[0],f->arguments[0],true,true,false) &&
            cellType(z->arguments[0]->type);
    }
    bool pointerFinalize(const Function *f) {
        if(!finalizeDecl(f) || !pointer(f->arguments[0]->type) || !f->arguments[0]->type->ref) return reject("pointer finalizer declaration");
        const auto self=f->arguments[0];
        const auto b=block(f->body,1);
        if(!b || !exact(b->list[0],"ExprIfThenElse")) return reject("pointer finalizer block");
        const auto branch=static_cast<const ExprIfThenElse *>(b->list[0]);
        if(branch->if_false || branch->isStatic || !exact(branch->cond,"ExprOp2")) return reject("pointer finalizer branch");
        const auto test=static_cast<const ExprOp2 *>(branch->cond);
        if(test->op!="!=" || !builtin(test->func,"!=","NotEqu",false) ||
                !bool_type(test->type) || !var(test->left,self,true,false,true) ||
                !pointer(test->left->type) || !nullPtr(test->right)) return reject("pointer finalizer null comparison");
        const auto body=block(branch->if_true,3);
        if(!body || !exact(body->list[0],"ExprCall") || !exact(body->list[1],"ExprDelete") ||
                !exact(body->list[2],"ExprCopy")) return reject("pointer finalizer true block");
        const auto call=static_cast<const ExprCall *>(body->list[0]);
        if(call->arguments.size()!=1 || !exact(call->arguments[0],"ExprPtr2Ref") || !structFinalize(call->func)) return reject("structure finalizer identity");
        const auto ptr=static_cast<const ExprPtr2Ref *>(call->arguments[0]);
        if(!cellType(ptr->type) || !var(ptr->subexpr,self,true,true,true) || !pointer(ptr->subexpr->type)) return reject("structure finalizer argument identity");
        const auto del=static_cast<const ExprDelete *>(body->list[1]);
        if(!del->native || del->sizeexpr || !var(del->subexpr,self,true,true,false) || !pointer(del->subexpr->type)) return reject("native pointer delete identity");
        const auto copy=static_cast<const ExprCopy *>(body->list[2]);
        return (!copy->func && copy->op=="=" && copy->copyFlags==8 &&
            var(copy->left,self,true,true,false,true) && pointer(copy->left->type) && nullPtr(copy->right)) || reject("pointer null copy identity");
    }
    bool prove(const Function *fn,zdas_managed_v5 &out) {
        if(!fn || !fn->exports || fn->builtIn || fn->generated || fn->generator || fn->lambda ||
                fn->isClassMethod || fn->copyOnReturn || fn->moveOnReturn || fn->useGlobalVariables.size() ||
                fn->arguments.size()!=2 || !uint_type(fn->result) || !uint_type(fn->arguments[0]->type) ||
                !uint_type(fn->arguments[1]->type)) return reject("unsupported managed signature");
        module=fn->module;
        const auto b=block(fn->body,6);
        if(!b) return reject("requires exact six-statement linear body without finalList");
        const auto owner=local(b->list[0]), alias=local(b->list[1]), first=local(b->list[3]);
        if(!owner || !alias || !first || owner==alias || owner==first || alias==first ||
                !exact(owner->init,"ExprAscend")) return reject("unsupported ownership declarations");
        const auto ascend=static_cast<const ExprAscend *>(owner->init);
        if(ascend->allocate_on_stack || !exact(ascend->subexpr,"ExprMakeStruct")) return reject("requires heap POD initializer");
        const auto make=static_cast<const ExprMakeStruct *>(ascend->subexpr);
        cell=make->makeType ? make->makeType->structType : nullptr;
        if(!cell || cell->module!=module || cell->fields.size()!=1 || cell->getSizeOf64()!=4 ||
                cell->getAlignOf()!=4 || cell->parent || cell->isClass || cell->persistent || cell->isLambda ||
                cell->cppLayout || cell->circular || cell->generator || !cell->annotations.empty() ||
                cell->hasUserConstructor() || cell->hasUserFinalizer() || cell->hasDefaultInitializer)
            return reject("not one ordinary U32 POD field");
        const auto &f=cell->fields[0];
        if(!uint_type(f.type) || f.offset!=0 || f.init || !f.annotation.empty() ||
                f.moveSemantics || f.parentType || f.capturedRef || f.inherited || f.doNotDelete ||
                !cellType(make->type) || make->constructor || make->block || make->structs.size()!=1 || make->structs[0]->size()!=1)
            return reject("unsupported exact POD initializer/field");
        const auto init=(*make->structs[0])[0];
        if(init->flags || init->tag || init->name!=f.name || !argRead(init->value,fn,0) ||
                !pointer(ascend->type) || !pointer(owner->type) || owner->type->constant ||
                !pointer(alias->type) || !alias->type->constant || !pointer(alias->init->type) ||
                !var(alias->init,owner,false,false,false)) return reject("initializer or alias identity mismatch");
        if(!exact(b->list[2],"ExprOp2")) return reject("unsupported mutation");
        const auto add=static_cast<const ExprOp2 *>(b->list[2]);
        if(add->op!="+=" || !builtin(add->func,"+=","SetAdd",true) || !add->func->policyBased ||
                !uint_type(add->func->arguments[0]->type,true) || !add->func->arguments[0]->type->ref ||
                !uint_type(add->func->arguments[1]->type) || !field(add->left,owner,true) ||
                !argRead(add->right,fn,1)) return reject("unsupported mutation identity");
        if(!uint_type(first->type) || !first->type->constant || !field(first->init,alias,false))
            return reject("alias read identity mismatch");
        if(!exact(b->list[4],"ExprCall")) return reject("requires explicit resolved finalize");
        const auto del=static_cast<const ExprCall *>(b->list[4]);
        if(del->arguments.size()!=1 || !var(del->arguments[0],owner,false,true,false) ||
                !pointer(del->arguments[0]->type)) return reject("unsupported finalize argument");
        if(!pointerFinalize(del->func)) return false;
        if(!exact(b->list[5],"ExprReturn")) return reject("requires single terminal scalar return");
        const auto ret=static_cast<const ExprReturn *>(b->list[5]);
        if(ret->returnFlags || !var(ret->subexpr,first,false,false,true) || !uint_type(ret->subexpr->type))
            return reject("late alias or unsupported return");
        // Only after every relevant node is checked. No arbitrary AST execution.
        out={};
        out.abi_version=ZDAS_MANAGED_V5; out.struct_size=sizeof(out);
        out.signature=ZDAS_MANAGED_U32_PAIR; out.object_kind=ZDAS_MANAGED_POD_U32;
        out.function_id=fn->getMangledNameHash();
        const zdas_managed_record_v5 records[]={
            {ZDAS_MANAGED_ALLOC,0,0,0},{ZDAS_MANAGED_BORROW,0,0,0},
            {ZDAS_MANAGED_LOAD_OWNER,2,0,0},{ZDAS_MANAGED_ADD_WRAP,3,2,1},
            {ZDAS_MANAGED_STORE,0,3,0},{ZDAS_MANAGED_LOAD_ALIAS,4,0,0},
            {ZDAS_MANAGED_END_BORROW,0,0,0},{ZDAS_MANAGED_DROP,0,0,0},
            {ZDAS_MANAGED_RETURN,0,4,0}
        };
        out.count=sizeof(records)/sizeof(records[0]);
        std::memcpy(out.records,records,sizeof(records));
        return true;
    }
};

int managed_export(const char *script,zdas_managed_v5 &out,char *diag,size_t cap) {
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    const auto program=compileDaScript(script,access,logs,modules);
    if(!program || program->failed()) {
        diagnostic(diag,cap,program && !program->errors.empty()?program->errors[0].what.c_str():"compile failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    ManagedSourceProof proof;
    if(!proof.prove(program->getThisModule()->findUniqueFunction("zdas_memory_checksum"),out)) {
        diagnostic(diag,cap,proof.reason); return ZDAS_FRONTEND_EXPORT_REFUSED;
    }
    diagnostic(diag,cap,"ordinary-path V5 snapshot only; execution disabled"); return ZDAS_FRONTEND_OK;
}

// Opt-in managed execution only after the exact existing source proof.
// This never installs a JIT node or replaces the stock Context's heap.
int managed_execute_probe(const char *script,bool persistent,zdas_managed_exec_consumer_v5 consume,
        void *user,zdas_managed_exec_summary_v5 &summary,char *diag,size_t cap) {
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    CodeOfPolicies policies; policies.persistent_heap=persistent;
    const auto program=compileDaScript(script,access,logs,modules,policies);
    const auto fail=[&](const char *why,int status) {diagnostic(diag,cap,why);return status;};
    if(!program || program->failed()) return fail(program && !program->errors.empty()?program->errors[0].what.c_str(): "compile failed",ZDAS_FRONTEND_COMPILE_FAILED);
    auto mod=program->getThisModule();
    auto ast=mod->findUniqueFunction("zdas_memory_checksum");
    ManagedSourceProof proof;
    zdas_managed_v5 snapshot{};
    if(!ast || ast->module!=mod || !proof.prove(ast,snapshot))
        return fail(proof.reason?proof.reason:"missing managed export",ZDAS_FRONTEND_EXPORT_REFUSED);
    // Expected id derives from the independently held analyzed declaration.
    const auto id=ast->getMangledNameHash();
    Context ctx(program->getContextStackSize());
    if(!simulateProgram(program,ctx,logs) || !ctx.heap || ctx.persistent!=persistent)
        return fail("stock heap/simulation unavailable",ZDAS_FRONTEND_INTERPRETER_FAILED);
    bool unique=false;
    auto fn=ctx.findFunction("zdas_memory_checksum",unique);
    const auto alloc=ctx.heap->getTotalAllocations(),freed=ctx.heap->getTotalFrees();
    const auto bytes=ctx.heap->getTotalBytesAllocated(),deleted=ctx.heap->getTotalBytesDeleted();
    const auto live=ctx.heap->bytesAllocated();
    Exported oracle;
    if(!unique || !oracle.oracle(ctx,modules,fn))
        return fail(oracle.reason?oracle.reason:"stock oracle unavailable",ZDAS_FRONTEND_INTERPRETER_FAILED);
    summary.stock_allocations=ctx.heap->getTotalAllocations()-alloc;
    summary.stock_frees=ctx.heap->getTotalFrees()-freed;
    summary.stock_requested=ctx.heap->getTotalBytesAllocated()-bytes;
    summary.stock_deleted=ctx.heap->getTotalBytesDeleted()-deleted;
    if(summary.stock_allocations!=oracle.cases.size() || summary.stock_frees!=summary.stock_allocations ||
       summary.stock_requested!=4*oracle.cases.size() || summary.stock_deleted!=summary.stock_requested ||
       ctx.heap->bytesAllocated()!=live)
        return fail("stock exact linear allocation/free mismatch",ZDAS_FRONTEND_INTERPRETER_FAILED);
    for(const auto &sample:oracle.cases) {
        if(sample.result!=uint32_t(sample.a+sample.b))
            return fail("stock independent checksum mismatch",ZDAS_FRONTEND_INTERPRETER_FAILED);
        ++summary.stock_cases;
    }
    // Test the precise stock source's own logical limit failure, no real host OOM.
    const auto limit=ctx.heap->getLimit();
    const auto stock_alloc_before=ctx.heap->getTotalAllocations();
    const auto stock_free_before=ctx.heap->getTotalFrees();
    ctx.heap->setLimit(1);
    vec4f args[2]{cast<uint32_t>::from(40),cast<uint32_t>::from(2)};
    (void)ctx.evalWithCatch(fn,args);
    const char *exception=ctx.getException();
    const bool stock_oom=exception && std::strstr(exception,"out of heap memory") && std::strstr(exception,"requested 4 bytes");
    ctx.heap->setLimit(limit);
    ctx.clearException();
    if(!stock_oom || ctx.heap->getTotalAllocations()!=stock_alloc_before ||
        ctx.heap->getTotalFrees()!=stock_free_before || ctx.heap->bytesAllocated()!=live)
        return fail("stock minimal-source limit failure mismatch",ZDAS_FRONTEND_INTERPRETER_FAILED);
    summary.stock_oom=1;
    for(const auto &sample:oracle.cases) {
        uint32_t result=0;
        if(consume(user,&snapshot,id,sample.a,sample.b,0,&result)!=ZDAS_MANAGED_EXEC_OK || result!=sample.result)
            return fail("managed callback result/refusal mismatch",ZDAS_FRONTEND_CONSUMER_FAILED);
        ++summary.managed_cases;
    }
    // Catch solely on C++ side. The consumer always returns normally after
    // cleanup before any stock exception machinery runs. No raw object,
    // Context, or exception crosses its ABI. No fallback or source replay.
    uint32_t result=0;
    uint32_t status=ZDAS_MANAGED_EXEC_INTERNAL;
    const bool completed=ctx.runWithCatch([&]() {
        status=consume(user,&snapshot,id,40,2,1,&result);
        if(status==ZDAS_MANAGED_EXEC_OOM) {
            summary.returned_before_throw=1;
            ctx.throw_out_of_memory(false,4,&ast->at);
        }
    });
    exception=ctx.getException();
    if(completed || status!=ZDAS_MANAGED_EXEC_OOM || result!=0 ||
       summary.returned_before_throw!=1 || !exception || !std::strstr(exception,"out of heap memory") ||
       !std::strstr(exception,"requested 4 bytes") || ctx.heap->bytesAllocated()!=live ||
       ctx.heap->getTotalAllocations()!=stock_alloc_before || ctx.heap->getTotalFrees()!=stock_free_before)
        return fail("managed failure mapping/stock heap invariant mismatch",ZDAS_FRONTEND_CONSUMER_FAILED);
    summary.managed_oom=1;
    ctx.clearException();
    // Separate explicit fresh invocation, not replay/fallback of the failed call.
    if(consume(user,&snapshot,id,40,2,0,&result)!=ZDAS_MANAGED_EXEC_OK || result!=42)
        return fail("managed post-error fresh invocation mismatch",ZDAS_FRONTEND_CONSUMER_FAILED);
    ++summary.retry_cases;
    if(ctx.heap->bytesAllocated()!=live || ctx.heap->getTotalAllocations()!=stock_alloc_before ||
       ctx.heap->getTotalFrees()!=stock_free_before)
        return fail("stock heap changed by managed callbacks",ZDAS_FRONTEND_CONSUMER_FAILED);
    diagnostic(diag,cap,"OK: isolated V5 ordinary path + controlled failure mapping");return ZDAS_FRONTEND_OK;
}

int managed_inventory(const char *script, char *diag, size_t cap) {
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    const auto program=compileDaScript(script,access,logs,modules);
    if(!program || program->failed()) {
        diagnostic(diag,cap,program && !program->errors.empty()?program->errors[0].what.c_str():"compile failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    auto fn=program->getThisModule()->findUniqueFunction("zdas_memory_checksum");
    if(!fn) { diagnostic(diag,cap,"missing unique inventory root"); return ZDAS_FRONTEND_EXPORT_REFUSED; }
    ManagedInventory inventory;
    if(!inventory.run(fn)) { diagnostic(diag,cap,"inventory identity limit"); return ZDAS_FRONTEND_EXPORT_REFUSED; }
    diagnostic(diag,cap,"diagnostic inventory only; managed export disabled"); return ZDAS_FRONTEND_OK;
}

int memory_probe(const char *script, bool persistent, char *diag, size_t cap) {
    TextWriter logs;
    ModuleGroup modules;
    auto access = make_smart<FsFileAccess>();
    CodeOfPolicies policies;
    policies.persistent_heap = persistent;
    const auto program = compileDaScript(script, access, logs, modules, policies);
    if (!program || program->failed()) {
        if (program && !program->errors.empty()) diagnostic(diag, cap, program->errors[0].what.c_str());
        else diagnostic(diag, cap, "upstream memory compilation failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    Context ctx(program->getContextStackSize());
    if (!simulateProgram(program, ctx, logs) || !ctx.heap || ctx.persistent != persistent) {
        diagnostic(diag, cap, "stock heap policy/simulation unavailable");
        return ZDAS_FRONTEND_INTERPRETER_FAILED;
    }
    bool unique = false;
    auto fn = ctx.findFunction("zdas_memory_checksum", unique);
    const auto before_alloc = ctx.heap->getTotalAllocations();
    const auto before_free = ctx.heap->getTotalFrees();
    const auto before_bytes = ctx.heap->getTotalBytesAllocated();
    const auto before_deleted = ctx.heap->getTotalBytesDeleted();
    const auto before_live = ctx.heap->bytesAllocated();
    Exported oracle;
    if (!unique || !oracle.oracle(ctx, modules, fn)) {
        diagnostic(diag, cap, oracle.reason ? oracle.reason : "memory oracle unavailable");
        return ZDAS_FRONTEND_INTERPRETER_FAILED;
    }
    for (const auto &sample : oracle.cases) {
        if (sample.result != uint32_t(sample.a + sample.b + sample.b + 1U)) {
            diagnostic(diag, cap, "stock memory alias/lifetime checksum mismatch");
            return ZDAS_FRONTEND_INTERPRETER_FAILED;
        }
    }
    const auto allocs = ctx.heap->getTotalAllocations() - before_alloc;
    const auto frees = ctx.heap->getTotalFrees() - before_free;
    const auto bytes = ctx.heap->getTotalBytesAllocated() - before_bytes;
    const auto deleted = ctx.heap->getTotalBytesDeleted() - before_deleted;
    const auto after_live = ctx.heap->bytesAllocated();
    if (diag && cap) std::snprintf(diag, cap,
        "stock %s heap: %u checks, allocations=%llu frees=%llu requested=%llu deleted=%llu live_before=%llu live_after=%llu",
        persistent ? "persistent" : "linear", unsigned(oracle.cases.size()),
        (unsigned long long)allocs, (unsigned long long)frees, (unsigned long long)bytes,
        (unsigned long long)deleted, (unsigned long long)before_live, (unsigned long long)after_live);
    // Explicit delete plus inscope cleanup must actually exercise allocation
    // and release on this forced-heap fixture. Reserved allocator capacity may
    // differ by policy; requested/free counters, not capacity, are the gate.
    if (allocs != 2 * oracle.cases.size() || frees != allocs || bytes == 0 || bytes != deleted) {
        return ZDAS_FRONTEND_INTERPRETER_FAILED;
    }
    return ZDAS_FRONTEND_OK;
}

#if defined(ZDAS_ENABLE_CONTEXT_DISPATCH)
// Exact stock JitFunction ABI compiled by the same C++ compiler/profile as
// the runtime. There is no Zig vec4f aggregate ABI and no raw SimNode layout
// duplicated here. Only this private single-thread Context is instrumented.
struct DispatchSlot {
    Context *context = nullptr;
    SimFunction *function = nullptr;
    zdas_dispatch_entry_v4 entry{};
    uint32_t signature = 0;
    uint32_t calls = 0;
    uint32_t cmres_seen = 0;
    const IntegerExported *integer = nullptr; // V9 only: maps a raise back to its source position
};
thread_local std::array<DispatchSlot, ZDAS_MAX_PARAMS_V1> dispatch_slots;

template<size_t N>
vec4f dispatchThunk(Context *ctx, vec4f *args, void *cmres) {
    auto &slot = dispatch_slots[N];
    if (!ctx) std::abort(); // invalid ABI caller, cannot report via Context
    if (ctx != slot.context || !slot.function || !slot.entry.address || !args) {
        ctx->throw_error("ZDaslang dispatch slot/context mismatch"); return v_zero();
    }
    ++slot.calls;
    // Scalar result lives in the vector return; do not read/write CMRES.
    // A non-null pointer may belong to a surrounding aggregate call.
    if (cmres) ++slot.cmres_seen;
    if(slot.signature==ZDAS_DISPATCH_DOUBLE_PAIR) {
        if(slot.entry.entry_abi!=ZDAS_NATIVE_PAIR_F64) {ctx->throw_error("ZDaslang wrong F64 ABI"); return v_zero();}
        const auto call=reinterpret_cast<double(*)(double,double)>(slot.entry.address);
        return cast<double>::from(call(cast<double>::to(args[0]),cast<double>::to(args[1])));
    }
    if(slot.signature==ZDAS_DISPATCH_FLOAT_PAIR) {
        if(slot.entry.entry_abi!=ZDAS_NATIVE_PAIR_F32) {ctx->throw_error("ZDaslang wrong F32 ABI"); return v_zero();}
        const auto call=reinterpret_cast<float(*)(float,float)>(slot.entry.address);
        return cast<float>::from(call(cast<float>::to(args[0]),cast<float>::to(args[1])));
    }
    if(slot.signature==ZDAS_DISPATCH_INTEGER_PAIR) {
        if(slot.entry.entry_abi!=ZDAS_NATIVE_PACKED_I64 || !slot.integer) {ctx->throw_error("ZDaslang wrong integer ABI"); return v_zero();}
        const auto call=reinterpret_cast<uint64_t(*)(int64_t,int64_t)>(slot.entry.address);
        const auto bits=call(cast<int32_t>::to(args[0]),cast<int32_t>::to(args[1]));
        const auto status=uint32_t(bits>>32);
        if(!status) return cast<int32_t>::from(int32_t(uint32_t(bits)));
        // The native frame has returned: the stock error starts here, not inside generated code.
        const LineInfo *at=nullptr;
        const auto kind=slot.integer->raised(status,at);
        if(!kind || uint32_t(bits)) {ctx->throw_error("ZDaslang invalid native raise status"); return v_zero();}
        ctx->throw_error_at(*at,"%s",IntegerExported::message(kind));
        return v_zero();
    }
    if(slot.signature==ZDAS_DISPATCH_SIGNED_PAIR) {
        const int32_t a=cast<int32_t>::to(args[0]),b=cast<int32_t>::to(args[1]);
        int32_t result;
        if(slot.entry.entry_abi==ZDAS_NATIVE_PAIR_I32) {
            const auto call=reinterpret_cast<int32_t(*)(int32_t,int32_t)>(slot.entry.address);
            result=call(a,b);
        } else if(slot.entry.entry_abi==ZDAS_NATIVE_WIDE_I64) {
            const auto call=reinterpret_cast<int64_t(*)(int64_t,int64_t)>(slot.entry.address);
            const auto wide=call(int64_t(a),int64_t(b));
            if(wide<INT32_MIN || wide>INT32_MAX) { ctx->throw_error("ZDaslang noncanonical signed result");return v_zero(); }
            result=int32_t(wide);
        } else {ctx->throw_error("ZDaslang wrong signed native ABI");return v_zero();}
        return cast<int32_t>::from(result);
    }
    const uint32_t a = cast<uint32_t>::to(args[0]);
    uint32_t result;
    if (slot.entry.entry_abi == ZDAS_NATIVE_PAIR_U32) {
        const auto call = reinterpret_cast<uint32_t(*)(uint32_t,uint32_t)>(slot.entry.address);
        result = call(a, cast<uint32_t>::to(args[1]));
    } else if (slot.entry.entry_abi == ZDAS_NATIVE_LOOP_I32) {
        const auto call = reinterpret_cast<uint32_t(*)(uint32_t,int32_t)>(slot.entry.address);
        result = call(a, cast<int32_t>::to(args[1]));
    } else if (slot.entry.entry_abi == ZDAS_NATIVE_WIDE_I64) {
        const auto call = reinterpret_cast<int64_t(*)(int64_t,int64_t)>(slot.entry.address);
        const int64_t b = slot.signature == ZDAS_DISPATCH_LOOP ? int64_t(cast<int32_t>::to(args[1])) : int64_t(cast<uint32_t>::to(args[1]));
        const int64_t wide = call(int64_t(a), b);
        if (wide < 0 || uint64_t(wide) > UINT32_MAX) {
            ctx->throw_error("ZDaslang native result is not canonical U32"); return v_zero();
        }
        result = uint32_t(wide);
    } else {
        ctx->throw_error("ZDaslang unknown native ABI"); return v_zero();
    }
    return cast<uint32_t>::from(result);
}
constexpr std::array<JitFunction, ZDAS_MAX_PARAMS_V1> dispatch_thunks{
    dispatchThunk<0>, dispatchThunk<1>, dispatchThunk<2>, dispatchThunk<3>,
    dispatchThunk<4>, dispatchThunk<5>, dispatchThunk<6>, dispatchThunk<7>
};

struct DispatchItem {
    SimFunction *fn = nullptr;
    SimNode *original = nullptr;
    uint32_t flags = 0;
    bool eligible = false;
    bool installed = false;
    zdas_dispatch_entry_v4 entry{};
};
struct DispatchRestore {
    std::array<DispatchItem, ZDAS_MAX_PARAMS_V1> &items;
    zdas_dispatch_summary_v4 &summary;
    bool restore() {
        bool ok = true;
        for (size_t i = 0; i < items.size(); ++i) {
            auto &item = items[i];
            if (item.installed) {
                summary.wrapper_calls += dispatch_slots[i].calls;
                if (!das_remove_jit(Func(item.fn)) || item.fn->code != item.original ||
                        item.fn->flags != item.flags || item.fn->jitFunction || item.fn->aotFunction ||
                        das_has_jit_fastpath(Func(item.fn)) || item.fn->code->rtti_node_isJit()) ok = false;
                else ++summary.restored;
                item.installed = false;
            }
            dispatch_slots[i] = {};
        }
        return ok;
    }
    ~DispatchRestore() { restore(); } // also on early return; Context dies before consumer mappings
};

bool interpretable(SimFunction *fn, ModuleGroup &modules, uint32_t signature) {
    if (!fn || !fn->code || fn->code->rtti_node_isJit() || fn->aotFunction || fn->jitFunction || fn->aot || fn->jit ||
            fn->builtin || fn->unsafe || fn->cmres || fn->pinvoke || fn->wide) return false;
    if(signature==ZDAS_DISPATCH_DOUBLE_PAIR)return verifyCall<double,double,double>(fn->debugInfo,modules);
    if(signature==ZDAS_DISPATCH_FLOAT_PAIR)return verifyCall<float,float,float>(fn->debugInfo,modules);
    if(signature==ZDAS_DISPATCH_SIGNED_PAIR || signature==ZDAS_DISPATCH_INTEGER_PAIR)return verifyCall<int32_t,int32_t,int32_t>(fn->debugInfo,modules);
    return signature == ZDAS_DISPATCH_PAIR ? verifyCall<uint32_t,uint32_t,uint32_t>(fn->debugInfo,modules)
        : verifyCall<uint32_t,uint32_t,int32_t>(fn->debugInfo,modules);
}

bool native_entry_ok(const zdas_dispatch_entry_v4 &entry, uint32_t signature) {
    if (entry.abi_version != ZDAS_DISPATCH_V4 || !entry.address) return false;
    if(signature==ZDAS_DISPATCH_DOUBLE_PAIR)return entry.entry_abi==ZDAS_NATIVE_PAIR_F64;
    if(signature==ZDAS_DISPATCH_FLOAT_PAIR)return entry.entry_abi==ZDAS_NATIVE_PAIR_F32;
    if(signature==ZDAS_DISPATCH_INTEGER_PAIR)return entry.entry_abi==ZDAS_NATIVE_PACKED_I64;
    return entry.entry_abi == ZDAS_NATIVE_WIDE_I64 ||
        (signature == ZDAS_DISPATCH_PAIR && entry.entry_abi == ZDAS_NATIVE_PAIR_U32) ||
        (signature == ZDAS_DISPATCH_LOOP && entry.entry_abi == ZDAS_NATIVE_LOOP_I32) ||
        (signature == ZDAS_DISPATCH_SIGNED_PAIR && entry.entry_abi == ZDAS_NATIVE_PAIR_I32);
}

template<typename B>
bool evalDispatch(Context &ctx, SimFunction *fn, uint32_t a, B b, uint32_t expected, void *cmres = nullptr) {
    vec4f args[2]{cast<uint32_t>::from(a),cast<B>::from(b)};
    const auto value = ctx.evalWithCatch(fn,args,cmres);
    return !ctx.getException() && cast<uint32_t>::to(value) == expected;
}

template<typename B>
bool invokeDispatch(Context &ctx, SimFunction *fn, uint32_t a, B b, uint32_t expected) {
    // The stock AOT/C++ invoke helper checks SimFunction::jitFunction first,
    // then falls back to callOrFastcall for genuine interpreted functions.
    return das_invoke_function<uint32_t>::invoke(&ctx,nullptr,Func(fn),a,b) == expected && !ctx.getException();
}

template<typename Sample>
bool checkDispatchCase(Context &ctx, SimFunction *fn, const Sample &sample, bool fast, void *cmres = nullptr) {
    // Dispatch both typed fixtures without changing or guessing the C ABI.
    if constexpr (std::is_same<Sample,zdas_eval_pair_v1>::value) {
        return fast ? invokeDispatch(ctx,fn,sample.a,sample.b,sample.result) : evalDispatch(ctx,fn,sample.a,sample.b,sample.result,cmres);
    } else {
        return fast ? invokeDispatch(ctx,fn,sample.seed,sample.n,sample.result) : evalDispatch(ctx,fn,sample.seed,sample.n,sample.result,cmres);
    }
}

int dispatch_probe(const char *script, uint32_t signature, uint32_t policy, const char *const *names, uint32_t count,
        zdas_dispatch_builder_v4 build, void *user, zdas_dispatch_summary_v4 &summary, char *diag, size_t cap, zdas_dispatch_times_v4 *times=nullptr) {
    const bool timing=times!=nullptr;
    auto start=monotonic_ns();
    TextWriter logs; ModuleGroup modules; auto access = make_smart<FsFileAccess>();
    const auto program = compileDaScript(script,access,logs,modules);
    if(timing) { times->frontend_ns=monotonic_ns()-start; start=monotonic_ns(); }
    if (!program || program->failed()) {
        diagnostic(diag,cap,program && !program->errors.empty() ? program->errors[0].what.c_str() : "dispatch frontend failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    const auto fail = [&](const char *why, int status = ZDAS_FRONTEND_INTERPRETER_FAILED) { diagnostic(diag,cap,why); return status; };
    std::array<Exported,ZDAS_MAX_PARAMS_V1> scalar;
    std::array<LoopExported,ZDAS_MAX_PARAMS_V1> loops;
    std::array<DispatchItem,ZDAS_MAX_PARAMS_V1> items;
    summary.requested = count;
    for (uint32_t i=0;i<count;++i) {
        auto fun = program->getThisModule()->findUniqueFunction(names[i]);
        if (!fun || fun->module != program->getThisModule() || fun->name != names[i]) return fail("missing/ambiguous dispatch function",ZDAS_FRONTEND_EXPORT_REFUSED);
        for (uint32_t j=0;j<i;++j) if (std::strcmp(names[i],names[j]) == 0) return fail("duplicate dispatch function",ZDAS_FRONTEND_EXPORT_REFUSED);
        const bool eligible = signature == ZDAS_DISPATCH_PAIR ? scalar[i].build(fun,true) : loops[i].buildLoop(fun);
        items[i].eligible = eligible;
        if (eligible) ++summary.eligible;
        else {
            // Only explicit hybrid fallback of a pure scalar fixture; unknown
            // provider errors, ABI mismatches or general effects are not hidden.
            if (policy != ZDAS_DISPATCH_HYBRID || signature != ZDAS_DISPATCH_PAIR || fun->hasObservableEffects() || fun->mayRaise() ||
                    !fun->exports || fun->arguments.size()!=2 || !uint_type(fun->arguments[0]->type) || !uint_type(fun->arguments[1]->type) || !uint_type(fun->result)) {
                return fail(signature==ZDAS_DISPATCH_PAIR ? scalar[i].reason : loops[i].reason,ZDAS_FRONTEND_EXPORT_REFUSED);
            }
            ++summary.fallback;
        }
    }
    if(timing) { times->export_ns=monotonic_ns()-start; start=monotonic_ns(); }
    Context ctx(program->getContextStackSize());
    if (!simulateProgram(program,ctx,logs)) return fail("dispatch stock simulation failed");
    // The guard is destroyed before Context; mappings are still owned by Zig.
    DispatchRestore guard{items,summary};
    for (uint32_t i=0;i<count;++i) {
        bool unique=false;
        auto fn=ctx.findFunction(names[i],unique);
        if (!unique || !interpretable(fn,modules,signature)) return fail("unsupported actual SimFunction ABI/flags");
        items[i].fn=fn; items[i].original=fn->code; items[i].flags=fn->flags;
        if (!timing && (signature==ZDAS_DISPATCH_PAIR ? !scalar[i].oracle(ctx,modules,fn) : !loops[i].loopOracle(ctx,modules,fn))) return fail("stock dispatch oracle failed");
    }
    // Caller stays interpreted. Compare it before/after native publication.
    bool unique=false;
    auto caller=ctx.findFunction(signature==ZDAS_DISPATCH_PAIR ? "zdas_runtime_caller" : "main",unique);
    Exported caller_oracle;
    if (!unique || !caller || caller->jit || caller->aot || caller->jitFunction || caller->aotFunction) return fail("stock interpreted caller unavailable");
    if (signature==ZDAS_DISPATCH_PAIR && (!interpretable(caller,modules,signature) || !caller_oracle.oracle(ctx,modules,caller))) return fail("stock scalar caller oracle failed");
    if(timing) {
        bool driver_unique=false;
        auto driver=ctx.findFunction("run_benchmark",driver_unique);
        if(!driver_unique || !driver || driver->jit || driver->aot || driver->jitFunction || driver->aotFunction)
            return fail("timed stock driver is not interpreted");
        times->simulate_ns=monotonic_ns()-start; start=monotonic_ns();
    }
    // Build all eligible entries before changing any SimFunction. A later
    // callback failure cannot partially publish an earlier mapping.
    for (uint32_t i=0;i<count;++i) if (items[i].eligible) {
        const auto id = signature==ZDAS_DISPATCH_PAIR ? scalar[i].snapshot.function_id : loops[i].loop_snapshot.function_id;
        zdas_dispatch_unit_v4 unit{ZDAS_DISPATCH_V4,uint32_t(sizeof(zdas_dispatch_unit_v4)),signature,0,id,
            signature==ZDAS_DISPATCH_PAIR ? &scalar[i].snapshot : nullptr,
            signature==ZDAS_DISPATCH_LOOP ? &loops[i].loop_snapshot : nullptr};
        ++summary.build_calls;
        if (build(user,names[i],&unit,&items[i].entry) || !native_entry_ok(items[i].entry,signature)) return fail("dispatch provider build/ABI failed",ZDAS_FRONTEND_CONSUMER_FAILED);
    }
    if(timing) { times->provider_ns=monotonic_ns()-start; start=monotonic_ns(); }
    for (uint32_t i=0;i<count;++i) if (items[i].eligible) {
        auto &item=items[i];
        dispatch_slots[i]={&ctx,item.fn,item.entry,signature,0,0};
        const auto info=*item.fn->getLineInfo();
        if (!das_instrument_jit(reinterpret_cast<void*>(dispatch_thunks[i]),Func(item.fn),info,ctx)) return fail("stock jit installation failed");
        item.installed=true; ++summary.installed;
        if (!item.fn->jit || item.fn->aot || item.fn->aotFunction || item.fn->jitFunction != reinterpret_cast<void*>(dispatch_thunks[i]) ||
                !item.fn->code->rtti_node_isJit() || !das_has_jit_fastpath(Func(item.fn))) return fail("stock jit node/mirror not installed");
    }
    if(timing) {
        times->install_ns=monotonic_ns()-start; start=monotonic_ns();
        ctx.evalWithCatch(caller,nullptr);
        times->caller_ns=monotonic_ns()-start;
        if(ctx.getException() || caller->jit || caller->jitFunction || caller->code->rtti_node_isJit())
            return fail("timed stock caller failed or unexpectedly native");
        summary.caller_checks=16; // independent external checksum/marker gate
        for(uint32_t i=0;i<count;++i)
            if(!items[i].eligible || dispatch_slots[i].calls!=8) return fail("timed wrapper call accounting mismatch");
        start=monotonic_ns();
        if(!guard.restore() || summary.restored!=summary.installed) return fail("timed restore failure");
        times->restore_ns=monotonic_ns()-start;
        diagnostic(diag,cap,"OK"); return ZDAS_FRONTEND_OK;
    }
    for (uint32_t i=0;i<count;++i) {
        auto &item=items[i];
        const auto cases = [&](const auto &list) {
            for (const auto &sample:list) {
                if (!checkDispatchCase(ctx,item.fn,sample,false) || !checkDispatchCase(ctx,item.fn,sample,true)) return false;
                if (item.eligible) { ++summary.native_eval_checks; ++summary.native_invoke_checks; }
                else summary.fallback_checks += 2;
            }
            if (item.eligible) {
                std::array<uint8_t,32> sentinel; sentinel.fill(0xa5);
                if (!checkDispatchCase(ctx,item.fn,list[0],false,sentinel.data())) return false;
                for (auto byte:sentinel) if(byte!=0xa5) return false;
                if (!dispatch_slots[i].cmres_seen) return false;
                ++summary.cmres_checks;
            } else if (item.fn->code!=item.original || item.fn->flags!=item.flags || item.fn->jitFunction || das_has_jit_fastpath(Func(item.fn))) return false;
            return true;
        };
        if (!(signature==ZDAS_DISPATCH_PAIR ? cases(scalar[i].cases) : cases(loops[i].loop_cases))) return fail("Context eval/invoke/CMRES result mismatch");
    }
    if (signature==ZDAS_DISPATCH_PAIR) {
        for (const auto &sample:caller_oracle.cases) {
            if (!checkDispatchCase(ctx,caller,sample,false)) return fail("interpreted caller native dispatch mismatch");
            ++summary.caller_checks;
        }
    } else {
        // Execute exact stock benchmark driver (8 calls of each function).
        ctx.evalWithCatch(caller,nullptr);
        if (ctx.getException()) return fail("stock loop benchmark caller failed");
        summary.caller_checks=16; // verified by external benchmark output gate
    }
    if (caller->jit || caller->jitFunction || caller->code->rtti_node_isJit()) return fail("stock caller unexpectedly native");
    const uint32_t expected_calls = (signature==ZDAS_DISPATCH_PAIR ? 2*ZDAS_FRONTEND_CASES_V1+1+ZDAS_FRONTEND_CASES_V1 : 2*ZDAS_FRONTEND_LOOP_CASES_V3+1+8);
    for (uint32_t i=0;i<count;++i) if (items[i].eligible && dispatch_slots[i].calls != expected_calls) return fail("native wrapper call accounting mismatch");
    if (!guard.restore() || summary.restored != summary.installed) return fail("failed to restore stock interpreter node/flags");
    // Validate ordinary stock calls AFTER restoration, before Zig frees code.
    for (uint32_t i=0;i<count;++i) {
        const auto restored = [&](const auto &list) {
            for (const auto &sample:list) {
                if (!checkDispatchCase(ctx,items[i].fn,sample,false)) return false;
                ++summary.restored_checks;
            }
            return true;
        };
        if (!(signature==ZDAS_DISPATCH_PAIR ? restored(scalar[i].cases) : restored(loops[i].loop_cases))) return fail("restored stock interpreter mismatch");
    }
    diagnostic(diag,cap,"OK"); return ZDAS_FRONTEND_OK;
}
// Explicit experimental runner, not a sandbox or automatic tier selector.
// It reuses the same ABI/thunk/restore contract as the functional probe.
// No fixture oracle, known export names, or hardcoded output expectations.
int run_selected(const char *script,uint32_t policy,const char *const *names,uint32_t count,
        zdas_dispatch_builder_v4 build,void *user,zdas_dispatch_summary_v4 &summary,char *diag,size_t cap) {
    summary.requested=count;
    TextWriter logs; ModuleGroup modules; auto access=make_smart<FsFileAccess>();
    const auto program=compileDaScript(script,access,logs,modules);
    if(!program || program->failed()) {
        if(program && !program->errors.empty()) {
            const auto &err=program->errors[0];
            if(diag && cap) std::snprintf(diag,cap,"source %u:%u: %s",unsigned(err.at.line),unsigned(err.at.column),err.what.c_str());
        } else diagnostic(diag,cap,"upstream compilation failed");
        return ZDAS_FRONTEND_COMPILE_FAILED;
    }
    if(program->options.getBoolOption("multiple_contexts",false) ||
            program->options.getBoolOption("threadlock_context",false) ||
            program->options.getBoolOption("solid_context",false)) {
        diagnostic(diag,cap,"runner requires one synchronous patchable Context"); return ZDAS_FRONTEND_EXPORT_REFUSED;
    }
    auto mod=program->getThisModule();
    const auto main_ast=mod->findUniqueFunction("main");
    if(!main_ast || main_ast->module!=mod || !main_ast->exports || !main_ast->arguments.empty() || !main_ast->result || !main_ast->result->isVoid()) {
        diagnostic(diag,cap,"requires unique exported main() : void"); return ZDAS_FRONTEND_EXPORT_REFUSED;
    }
    std::array<Exported,ZDAS_MAX_PARAMS_V1> scalar;
    std::array<LoopExported,ZDAS_MAX_PARAMS_V1> loops;
    std::array<SignedExported,ZDAS_MAX_PARAMS_V1> signed_pairs;
    std::vector<IntegerExported> integer_pairs(count);
    std::array<FloatExported,ZDAS_MAX_PARAMS_V1> float_pairs;
    std::array<DoubleExported,ZDAS_MAX_PARAMS_V1> double_pairs;
    std::array<DispatchItem,ZDAS_MAX_PARAMS_V1> items;
    std::array<uint32_t,ZDAS_MAX_PARAMS_V1> sig{};
    std::array<const Function*,ZDAS_MAX_PARAMS_V1> declarations{};
    std::array<const char*,ZDAS_MAX_PARAMS_V1> reasons{};
    const auto fail=[&](const char *why,int status=ZDAS_FRONTEND_INTERPRETER_FAILED) {
        diagnostic(diag,cap,why); return status;
    };
    const auto named_fail=[&](uint32_t i,const char *why,int status) {
        const auto f=declarations[i];
        if(diag && cap) std::snprintf(diag,cap,"export %s at %u:%u: %s",names[i],
            f?unsigned(f->at.line):0U,f?unsigned(f->at.column):0U,why?why:"unsupported");
        return status;
    };
    for(uint32_t i=0;i<count;++i) {
        if(std::strcmp(names[i],"main")==0) return named_fail(i,"main must remain interpreted",ZDAS_FRONTEND_EXPORT_REFUSED);
        for(uint32_t j=0;j<i;++j) if(std::strcmp(names[i],names[j])==0)
            return named_fail(i,"duplicate export",ZDAS_FRONTEND_BAD_ARGUMENT);
        const auto fun=mod->findUniqueFunction(names[i]);
        declarations[i]=fun;
        if(!fun || fun->module!=mod || fun->name!=names[i] || !fun->exports ||
                fun->builtIn || fun->generator || fun->lambda || fun->isClassMethod ||
                fun->copyOnReturn || fun->moveOnReturn || fun->hasObservableEffects() || fun->arguments.size()!=2)
            return named_fail(i,"requires unique exported pure scalar/loop signature",ZDAS_FRONTEND_EXPORT_REFUSED);
        if(double_type(fun->result) && double_type(fun->arguments[0]->type) && double_type(fun->arguments[1]->type))
            sig[i]=ZDAS_DISPATCH_DOUBLE_PAIR;
        else if(float_type(fun->result) && float_type(fun->arguments[0]->type) && float_type(fun->arguments[1]->type))
            sig[i]=ZDAS_DISPATCH_FLOAT_PAIR;
        else if(int_type(fun->result) && int_type(fun->arguments[0]->type) && int_type(fun->arguments[1]->type))
            sig[i]=ZDAS_DISPATCH_SIGNED_PAIR;
        else if(uint_type(fun->result) && uint_type(fun->arguments[0]->type) && uint_type(fun->arguments[1]->type))
            sig[i]=ZDAS_DISPATCH_PAIR;
        else if(uint_type(fun->result) && uint_type(fun->arguments[0]->type) && int_type(fun->arguments[1]->type))
            sig[i]=ZDAS_DISPATCH_LOOP;
        else return named_fail(i,"unsupported by-value signature",ZDAS_FRONTEND_EXPORT_REFUSED);
        // Only the V9 record carries a raise back to the Context.
        if(fun->mayRaise() && sig[i]!=ZDAS_DISPATCH_SIGNED_PAIR)
            return named_fail(i,"function may raise; only int(int,int) division is supported",ZDAS_FRONTEND_EXPORT_REFUSED);
        auto &item=items[i];
        item.eligible=sig[i]==ZDAS_DISPATCH_PAIR ? scalar[i].build(fun,true) : sig[i]==ZDAS_DISPATCH_SIGNED_PAIR ? signed_pairs[i].buildSigned(fun) : sig[i]==ZDAS_DISPATCH_FLOAT_PAIR ? float_pairs[i].buildFloat(fun) : sig[i]==ZDAS_DISPATCH_DOUBLE_PAIR ? double_pairs[i].buildFloat(fun) : loops[i].buildLoop(fun);
        reasons[i]=item.eligible ? "eligible" : sig[i]==ZDAS_DISPATCH_PAIR ? scalar[i].reason : sig[i]==ZDAS_DISPATCH_SIGNED_PAIR ? signed_pairs[i].reason : sig[i]==ZDAS_DISPATCH_FLOAT_PAIR ? float_pairs[i].reason : sig[i]==ZDAS_DISPATCH_DOUBLE_PAIR ? double_pairs[i].reason : loops[i].reason;
        if(!item.eligible && sig[i]==ZDAS_DISPATCH_SIGNED_PAIR) { // V6 first, V9 for the operations V6 refuses
            item.eligible=integer_pairs[i].buildInteger(fun);
            reasons[i]=item.eligible?"eligible":integer_pairs[i].reason;
            if(item.eligible) sig[i]=ZDAS_DISPATCH_INTEGER_PAIR;
        }
        if(item.eligible) ++summary.eligible;
        else if(policy==ZDAS_DISPATCH_HYBRID && !fun->mayRaise() && sig[i]!=ZDAS_DISPATCH_FLOAT_PAIR && sig[i]!=ZDAS_DISPATCH_DOUBLE_PAIR) ++summary.fallback;
        else return named_fail(i,reasons[i],ZDAS_FRONTEND_EXPORT_REFUSED);
    }
    // All AST eligibility is decided before simulation, provider creation,
    // publication and main. Stock compilation/init is not a sandbox.
    Context ctx(program->getContextStackSize());
    if(!simulateProgram(program,ctx,logs)) return fail("stock simulation failed");
    DispatchRestore guard{items,summary};
    for(uint32_t i=0;i<count;++i) {
        bool unique=false;
        auto fn=ctx.findFunction(names[i],unique);
        if(!unique || !interpretable(fn,modules,sig[i])) return named_fail(i,"actual SimFunction ABI/flags refused",ZDAS_FRONTEND_INTERPRETER_FAILED);
        items[i].fn=fn; items[i].original=fn->code; items[i].flags=fn->flags;
    }
    bool unique=false;
    auto main=ctx.findFunction("main",unique);
    if(!unique || !main || !main->code || main->jit || main->aot || main->jitFunction ||
            main->aotFunction || main->code->rtti_node_isJit() || main->builtin || main->pinvoke ||
            main->cmres || main->wide || !verifyCall<void>(main->debugInfo,modules))
        return fail("stock interpreted main ABI unavailable");
    // Expose every selection decision, including all-hybrid fallback.
    for(uint32_t i=0;i<count;++i)
        std::fprintf(stderr,"ZDAS_RUN_EXPORT|%s|%s|%s\n",names[i],items[i].eligible?"native":"interpreter",reasons[i]?reasons[i]:"unsupported");
    for(uint32_t i=0;i<count;++i) if(items[i].eligible) {
        auto &item=items[i];
        const auto pair=sig[i]==ZDAS_DISPATCH_PAIR?&scalar[i].snapshot:sig[i]==ZDAS_DISPATCH_SIGNED_PAIR?&signed_pairs[i].snapshot:sig[i]==ZDAS_DISPATCH_INTEGER_PAIR?&integer_pairs[i].snapshot:sig[i]==ZDAS_DISPATCH_FLOAT_PAIR?&float_pairs[i].snapshot:sig[i]==ZDAS_DISPATCH_DOUBLE_PAIR?&double_pairs[i].snapshot:nullptr;
        const auto id=pair?pair->function_id:loops[i].loop_snapshot.function_id;
        zdas_dispatch_unit_v4 unit{ZDAS_DISPATCH_V4,uint32_t(sizeof(zdas_dispatch_unit_v4)),sig[i],0,id,
            pair,pair?nullptr:&loops[i].loop_snapshot};
        ++summary.build_calls;
        if(build(user,names[i],&unit,&item.entry) || !native_entry_ok(item.entry,sig[i]))
            return named_fail(i,"provider build/ABI failed; no fallback",ZDAS_FRONTEND_CONSUMER_FAILED);
    }
    for(uint32_t i=0;i<count;++i) if(items[i].eligible) {
        auto &item=items[i];
        const auto info=item.fn->getLineInfo();
        if(!info) return named_fail(i,"missing stock line info",ZDAS_FRONTEND_INTERPRETER_FAILED);
        dispatch_slots[i]={&ctx,item.fn,item.entry,sig[i],0,0,sig[i]==ZDAS_DISPATCH_INTEGER_PAIR?&integer_pairs[i]:nullptr};
        if(!das_instrument_jit(reinterpret_cast<void*>(dispatch_thunks[i]),Func(item.fn),*info,ctx))
            return named_fail(i,"stock JIT installation failed",ZDAS_FRONTEND_INTERPRETER_FAILED);
        item.installed=true; ++summary.installed;
        if(!item.fn->jit || item.fn->aot || item.fn->aotFunction ||
                item.fn->jitFunction!=reinterpret_cast<void*>(dispatch_thunks[i]) ||
                !item.fn->code->rtti_node_isJit() || !das_has_jit_fastpath(Func(item.fn)))
            return named_fail(i,"stock JIT node/mirror not installed",ZDAS_FRONTEND_INTERPRETER_FAILED);
    }
    ctx.evalWithCatch(main,nullptr);
    const bool ok=!ctx.getException();
    if(!ok) diagnostic(diag,cap,ctx.getException());
    if(main->jit || main->jitFunction || main->code->rtti_node_isJit())
        return fail("main unexpectedly native");
    for(uint32_t i=0;i<count;++i) if(!items[i].eligible) {
        const auto &item=items[i];
        if(item.fn->code!=item.original || item.fn->flags!=item.flags || item.fn->jitFunction || das_has_jit_fastpath(Func(item.fn)))
            return named_fail(i,"explicit interpreted fallback changed outside runner",ZDAS_FRONTEND_INTERPRETER_FAILED);
    }
    if(!guard.restore() || summary.restored!=summary.installed) return fail("stock interpreter restore failed");
    if(!ok) return ZDAS_FRONTEND_INTERPRETER_FAILED; // never replay main after effects
    summary.caller_checks=1;
    diagnostic(diag,cap,"OK"); return ZDAS_FRONTEND_OK;
}

#endif

struct Shutdown {
    ~Shutdown() { Module::Shutdown(); }
};

} // namespace

#if defined(_WIN32)
#define ZDAS_EXPORT __declspec(dllexport)
#else
#define ZDAS_EXPORT __attribute__((visibility("default")))
#endif
static int frontend_probe(const char *root, const char *script,
        const char *const *names, uint32_t count, zdas_frontend_consumer_v1 consume,
        void *user, char *diag, size_t cap, bool allow_v2) {
    if (!root || !*root || !script || !*script || !names || count == 0 ||
            count > ZDAS_MAX_PARAMS_V1 || !consume) {
        diagnostic(diag, cap, "invalid probe arguments");
        return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for (uint32_t i = 0; i < count; ++i) if (!names[i] || !*names[i]) {
        diagnostic(diag, cap, "missing function name");
        return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    if (invoked.exchange(true)) {
        diagnostic(diag, cap, "probe accepts one invocation per process");
        return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    try {
        setDasRoot(root);
        register_builtin_modules();
        Module::Initialize();
        Shutdown cleanup;
        return compile_and_probe(script, names, count, consume, user, diag, cap, allow_v2);
    } catch (const std::exception &error) {
        diagnostic(diag, cap, error.what());
        return ZDAS_FRONTEND_HOST_ERROR;
    } catch (...) {
        diagnostic(diag, cap, "unexpected C++ host error");
        return ZDAS_FRONTEND_HOST_ERROR;
    }
}

extern "C" ZDAS_EXPORT int zdas_frontend_probe_v1(const char *root, const char *script,
        const char *const *names, uint32_t count, zdas_frontend_consumer_v1 consume,
        void *user, char *diag, size_t cap) {
    return frontend_probe(root, script, names, count, consume, user, diag, cap, false);
}

extern "C" ZDAS_EXPORT int zdas_frontend_probe_v2(const char *root, const char *script,
        const char *const *names, uint32_t count, zdas_frontend_consumer_v1 consume,
        void *user, char *diag, size_t cap) {
    return frontend_probe(root, script, names, count, consume, user, diag, cap, true);
}

extern "C" ZDAS_EXPORT int zdas_frontend_loop_probe_v3(const char *root, const char *script,
        const char *const *names, uint32_t count, zdas_loop_consumer_v3 consume,
        void *user, char *diag, size_t cap) {
    if (!root || !*root || !script || !*script || !names || count == 0 || count > ZDAS_MAX_PARAMS_V1 || !consume) {
        diagnostic(diag, cap, "invalid V3 arguments"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for (uint32_t i = 0; i < count; ++i) if (!names[i] || !*names[i]) { diagnostic(diag, cap, "missing V3 function name"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    if (invoked.exchange(true)) { diagnostic(diag, cap, "probe accepts one invocation per process"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    try {
        setDasRoot(root); register_builtin_modules(); Module::Initialize(); Shutdown cleanup;
        return compile_loop_and_probe(script, names, count, consume, user, diag, cap);
    } catch (const std::exception &error) { diagnostic(diag, cap, error.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch (...) { diagnostic(diag, cap, "unexpected V3 host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT uint64_t zdas_loop_now_ns_v3() { return monotonic_ns(); }

extern "C" ZDAS_EXPORT int zdas_frontend_loop_prepare_v3(const char *root, const char *script,
        const char *const *names, uint32_t count, zdas_loop_prepare_consumer_v3 consume,
        void *user, zdas_loop_prepare_times_v3 *times, char *diag, size_t cap) {
    if (!root || !*root || !script || !*script || !names || count == 0 || count > ZDAS_MAX_PARAMS_V1 || !consume || !times) {
        diagnostic(diag, cap, "invalid V3 prepare arguments"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for (uint32_t i = 0; i < count; ++i) if (!names[i] || !*names[i]) { diagnostic(diag, cap, "missing V3 function name"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    if (invoked.exchange(true)) { diagnostic(diag, cap, "probe accepts one invocation per process"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    *times = {};
    try {
        const auto start = monotonic_ns();
        setDasRoot(root); register_builtin_modules(); Module::Initialize();
        times->initialize_ns = monotonic_ns() - start;
        int status;
        uint64_t shutdown_start;
        {
            Shutdown cleanup;
            status = compile_loop_prepare(script, names, count, consume, user, *times, diag, cap);
            shutdown_start = monotonic_ns();
        }
        times->shutdown_ns = monotonic_ns() - shutdown_start;
        return status;
    } catch (const std::exception &error) { diagnostic(diag, cap, error.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch (...) { diagnostic(diag, cap, "unexpected V3 prepare host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

#if defined(ZDAS_ENABLE_CONTEXT_DISPATCH)
extern "C" ZDAS_EXPORT int zdas_frontend_dispatch_probe_v4(const char *root, const char *script,
        uint32_t signature, uint32_t policy, const char *const *names, uint32_t count,
        zdas_dispatch_builder_v4 build, void *user, zdas_dispatch_summary_v4 *summary,
        char *diag, size_t cap) {
    if (!root || !*root || !script || !*script || !names || count==0 || count>ZDAS_MAX_PARAMS_V1 || !build || !summary ||
            (signature!=ZDAS_DISPATCH_PAIR && signature!=ZDAS_DISPATCH_LOOP) || policy>ZDAS_DISPATCH_HYBRID) {
        diagnostic(diag,cap,"invalid dispatch arguments"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for(uint32_t i=0;i<count;++i) if (!names[i] || !*names[i]) { diagnostic(diag,cap,"missing dispatch name"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    if(invoked.exchange(true)) { diagnostic(diag,cap,"probe accepts one invocation per process"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    *summary={};
    try { setDasRoot(root); register_builtin_modules(); Module::Initialize(); Shutdown cleanup;
        return dispatch_probe(script,signature,policy,names,count,build,user,*summary,diag,cap);
    } catch(const std::exception &error) { diagnostic(diag,cap,error.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"unexpected dispatch host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_dispatch_bench_v4(const char *root,const char *script,
        zdas_dispatch_builder_v4 build,void *user,zdas_dispatch_summary_v4 *summary,
        zdas_dispatch_times_v4 *times,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || !build || !summary || !times || invoked.exchange(true)) {
        diagnostic(diag,cap,"invalid/duplicate timed dispatch invocation"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    *summary={}; *times={};
    try {
        auto start=monotonic_ns();
        setDasRoot(root); register_builtin_modules(); Module::Initialize();
        times->initialize_ns=monotonic_ns()-start;
        int status;
        uint64_t shutdown_start;
        {
            Shutdown cleanup;
            const char *names[]={"scalar_loop","branch_loop"};
            status=dispatch_probe(script,ZDAS_DISPATCH_LOOP,ZDAS_DISPATCH_STRICT,names,2,build,user,*summary,diag,cap,times);
            shutdown_start=monotonic_ns();
        }
        times->shutdown_ns=monotonic_ns()-shutdown_start; return status;
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"unexpected timed dispatch host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_run_v4(const char *root,const char *script,uint32_t policy,
        const char *const *names,uint32_t count,zdas_dispatch_builder_v4 build,void *user,
        zdas_dispatch_summary_v4 *summary,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || !names || count==0 || count>ZDAS_MAX_PARAMS_V1 ||
            policy>ZDAS_DISPATCH_HYBRID || !build || !summary) {
        diagnostic(diag,cap,"invalid runner arguments"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    *summary={};
    for(uint32_t i=0;i<count;++i) if(!names[i] || !*names[i]) {
        diagnostic(diag,cap,"missing export name"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    if(invoked.exchange(true)) { diagnostic(diag,cap,"runner accepts one invocation per process"); return ZDAS_FRONTEND_BAD_ARGUMENT; }
    try { setDasRoot(root); register_builtin_modules(); Module::Initialize(); Shutdown cleanup;
        return run_selected(script,policy,names,count,build,user,*summary,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"unexpected runner host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}
#endif

extern "C" ZDAS_EXPORT int zdas_frontend_memory_probe_v1(const char *root, const char *script,
        uint32_t persistent, char *diag, size_t cap) {
    if (!root || !*root || !script || !*script || persistent > 1 || invoked.exchange(true)) {
        diagnostic(diag, cap, "invalid/duplicate memory probe invocation");
        return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    try {
        setDasRoot(root);
        register_builtin_modules();
        Module::Initialize();
        Shutdown cleanup;
        return memory_probe(script, persistent != 0, diag, cap);
    } catch (const std::exception &error) {
        diagnostic(diag, cap, error.what());
        return ZDAS_FRONTEND_HOST_ERROR;
    } catch (...) {
        diagnostic(diag, cap, "unexpected C++ memory host error");
        return ZDAS_FRONTEND_HOST_ERROR;
    }
}

extern "C" ZDAS_EXPORT int zdas_frontend_managed_inventory(const char *root, const char *script, char *diag, size_t cap) {
    if(!root || !*root || !script || !*script || invoked.exchange(true)) {
        diagnostic(diag,cap,"invalid/duplicate inventory invocation"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    try { setDasRoot(root); register_builtin_modules(); Module::Initialize(); Shutdown cleanup;
        return managed_inventory(script,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"unexpected inventory host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_managed_export_v5(const char *root,const char *script,
        zdas_managed_v5 *out,char *diag,size_t cap) {
    if(!out || !root || !*root || !script || !*script || invoked.exchange(true)) {
        diagnostic(diag,cap,"invalid/duplicate managed export invocation"); return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    *out={};
    try { setDasRoot(root); register_builtin_modules(); Module::Initialize(); Shutdown cleanup;
        return managed_export(script,*out,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"unexpected managed export error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_signed_probe_v6(const char *root,const char *script,const char *const *names,
        uint32_t count,zdas_signed_consumer_v6 consume,void *user,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || !names || !count || count>ZDAS_MAX_PARAMS_V1 || !consume) {
        diagnostic(diag,cap,"invalid signed probe args");return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for(uint32_t i=0;i<count;++i) if(!names[i] || !*names[i]) return ZDAS_FRONTEND_BAD_ARGUMENT;
    if(invoked.exchange(true)) return ZDAS_FRONTEND_BAD_ARGUMENT;
    try { setDasRoot(root);register_builtin_modules();Module::Initialize();Shutdown cleanup;
        return compile_signed_probe(script,names,count,consume,user,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"signed probe host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_integer_probe_v9(const char *root,const char *script,const char *const *names,
        uint32_t count,zdas_integer_consumer_v9 consume,void *user,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || !names || !count || count>ZDAS_MAX_PARAMS_V1 || !consume) {
        diagnostic(diag,cap,"invalid integer probe args");return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for(uint32_t i=0;i<count;++i) if(!names[i] || !*names[i]) return ZDAS_FRONTEND_BAD_ARGUMENT;
    if(invoked.exchange(true)) return ZDAS_FRONTEND_BAD_ARGUMENT;
    try { setDasRoot(root);register_builtin_modules();Module::Initialize();Shutdown cleanup;
        return compile_integer_probe(script,names,count,consume,user,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"integer probe host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_float_probe_v7(const char *root,const char *script,const char *const *names,
        uint32_t count,zdas_float_consumer_v7 consume,void *user,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || !names || !count || count>ZDAS_MAX_PARAMS_V1 || !consume) {
        diagnostic(diag,cap,"invalid float probe args");return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for(uint32_t i=0;i<count;++i) if(!names[i] || !*names[i]) return ZDAS_FRONTEND_BAD_ARGUMENT;
    if(invoked.exchange(true)) return ZDAS_FRONTEND_BAD_ARGUMENT;
    try { setDasRoot(root);register_builtin_modules();Module::Initialize();Shutdown cleanup;
        return compile_fp_probe<float>(script,names,count,consume,user,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"float probe host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_double_probe_v8(const char *root,const char *script,const char *const *names,
        uint32_t count,zdas_double_consumer_v8 consume,void *user,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || !names || !count || count>ZDAS_MAX_PARAMS_V1 || !consume) {
        diagnostic(diag,cap,"invalid double probe args");return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    for(uint32_t i=0;i<count;++i) if(!names[i] || !*names[i]) return ZDAS_FRONTEND_BAD_ARGUMENT;
    if(invoked.exchange(true)) return ZDAS_FRONTEND_BAD_ARGUMENT;
    try { setDasRoot(root);register_builtin_modules();Module::Initialize();Shutdown cleanup;
        return compile_fp_probe<double>(script,names,count,consume,user,diag,cap);
    } catch(const std::exception &err) { diagnostic(diag,cap,err.what()); return ZDAS_FRONTEND_HOST_ERROR; }
    catch(...) { diagnostic(diag,cap,"double probe host error"); return ZDAS_FRONTEND_HOST_ERROR; }
}

extern "C" ZDAS_EXPORT int zdas_frontend_managed_execute_probe_v5(const char *root,const char *script,uint32_t persistent,
        zdas_managed_exec_consumer_v5 consume,void *user,zdas_managed_exec_summary_v5 *summary,char *diag,size_t cap) {
    if(!root || !*root || !script || !*script || persistent>1 || !consume || !summary || invoked.exchange(true)) {
        diagnostic(diag,cap,"invalid/duplicate managed execution probe");return ZDAS_FRONTEND_BAD_ARGUMENT;
    }
    *summary={};
    try {setDasRoot(root);register_builtin_modules();Module::Initialize();Shutdown cleanup;
        return managed_execute_probe(script,persistent!=0,consume,user,*summary,diag,cap);
    } catch(const std::exception &err) {diagnostic(diag,cap,err.what());return ZDAS_FRONTEND_HOST_ERROR;}
    catch(...) {diagnostic(diag,cap,"managed execution host error");return ZDAS_FRONTEND_HOST_ERROR;}
}
