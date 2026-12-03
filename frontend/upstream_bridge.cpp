// Narrow, fail-closed adapter for pinned Daslang 3549930. No parser or inference
// in this file. The interpreter oracle executes the exact upstream Program.
#include "frontend_probe_v1.h"
#include "daScript/daScript.h"
#include "daScript/ast/ast_expressions.h"

#include <array>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <exception>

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

    bool reject(const char *why) { reason = why; return false; }

    bool append(const Expression *source, uint32_t op, uint32_t lhs, uint32_t rhs,
            uint64_t immediate, uint32_t &id, uint32_t type = ZDAS_TYPE_U32) {
        if (node_count >= nodes.size()) return reject("node limit");
        id = node_count++;
        nodes[id] = {op, type, lhs, rhs, source->at.line, source->at.column, immediate};
        return true;
    }

    bool readParam(const Function *fun, const ExprVar *expr, uint32_t &id) {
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
