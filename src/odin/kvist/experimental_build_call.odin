package kvist

import "core:fmt"
import "core:strings"

// Only a derivation may evaluate a helper. No native fallback or live REPL
// state is available. All declarations and plans belong to this expansion.
EXPERIMENTAL_BUILD_CALL :: EXPERIMENTAL_DERIVATION && #config(KVIST_EXPERIMENTAL_BUILD_CALL, false)
BUILD_MAX_FRAMES :: 32
BUILD_MAX_STEPS :: 4096

Build_Helpers :: struct {
    procedures: map[string]CST_Form,
    plans: map[string]^Build_String_Plan,
    stack: [dynamic]string,
    imported_macro: bool,
}

Build_String_Plan :: struct {
    declaration: Proc_Decl,
    ir: Semantic_Expression_IR,
    callees: map[string]^Build_String_Plan,
    frames, steps: int,
}

build_helpers_delete :: proc(helpers: ^Build_Helpers) {
    for _, plan in helpers.plans {
        semantic_expression_ir_delete(&plan.ir)
        delete(plan.callees)
        free(plan)
    }
    delete(helpers.stack)
    delete(helpers.procedures)
    delete(helpers.plans)
}

// Collect every call site, including duplicates and both branches, before
// descending into other procedures. Never interleave the two recursion limits.
build_string_expression :: proc(
    form: CST_Form, parameter: string, remaining: ^int, calls: ^[dynamic]CST_Form, depth := 0,
) -> bool {
    if remaining^ <= 0 || depth > 64 { return false }
    remaining^ -= 1
    if form.kind == .String { return true }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        return name == parameter
    }
    switch decl_head_name(form) {
    case "if":
        if len(form.items) != 4 { return false }
    case "=", "==", "!=":
        if len(form.items) != 3 { return false }
    case "":
        return false
    case:
        if len(form.items) != 2 { return false }
        append(calls, form.items[0])
    }
    for item in form.items[1:] {
        if !build_string_expression(item, parameter, remaining, calls, depth+1) { return false }
    }
    return true
}

build_helper_label :: proc(name: string) -> string {
    label, _ := strings.replace_all(name, "__", ".", context.temp_allocator)
    return label
}

build_string_plan :: proc(helpers: ^Build_Helpers, reference: CST_Form, imported: bool) -> (^Build_String_Plan, string) {
    name := reference.text
    form, found := helpers.procedures[name]
    // Check visibility even on a cache hit. A trusted expansion may already
    // have prepared a private helper whose internal spelling a caller guessed.
    // Calls from imported code must also have passed package resolution.
    // A missing library helper must never bind to an entry-file procedure.
    if !found || unresolved_package_name(form, reference) || (imported && reference.source_text == "") {
        if len(helpers.stack) == 0 {
            return nil, fmt.tprintf("build-call needs an ordinary defn available before derivation: %s", build_helper_label(name))
        }
        return nil, fmt.tprintf("unsupported call to %s", build_helper_label(name))
    }
    if plan, prepared := helpers.plans[name]; prepared { return plan, "" }
    if contains_text(helpers.stack[:], name) {
        path: [dynamic]string
        defer delete(path)
        for entry in helpers.stack { append(&path, build_helper_label(entry)) }
        append(&path, build_helper_label(name))
        return nil, fmt.tprintf("cyclic build-call: %s", strings.join(path[:], " -> ", context.temp_allocator))
    }
    if len(helpers.stack) >= BUILD_MAX_FRAMES { return nil, "call depth exceeds 32 helpers" }
    append(&helpers.stack, name)
    defer pop(&helpers.stack)

    helper, _, parsed := parse_proc_decl(form)
    if !parsed || len(helper.params) != 1 || len(helper.body) != 1 ||
       helper.params[0].ty != "string" || helper.params[0].has_default ||
       helper.returns.kind != .Single || helper.returns.single_ty != "string" ||
       helper.calling_convention != "" || len(helper.where_constraints) != 0 {
        return nil, fmt.tprintf("invalid signature or body of %s", build_helper_label(name))
    }
    parameter := helper.params[0].name
    calls: [dynamic]CST_Form
    defer delete(calls)
    remaining := 512
    if !build_string_expression(helper.body[0], parameter, &remaining, &calls) {
        return nil, fmt.tprintf("unsupported or excessive expression in %s", build_helper_label(name))
    }

    // Give the ordinary semantic analyzer only verified direct dependencies.
    // A repeated edge shares the plan but still incurs its full execution cost.
    decls: [dynamic]IR_Decl
    names: [dynamic]string
    defer delete(decls)
    defer delete(names)
    plan := new(Build_String_Plan)
    plan.declaration = helper
    plan.frames, plan.steps = 1, 512 - remaining
    complete := false
    defer if !complete {
        delete(plan.callees)
        free(plan)
    }
    for call in calls {
        child, failure := build_string_plan(helpers, call, form.items[1].source_text != "")
        if child == nil { return nil, failure }
        plan.steps += child.steps
        plan.frames = max(plan.frames, child.frames + 1)
        if plan.steps > BUILD_MAX_STEPS { return nil, "evaluation exceeds 4096 expression visits" }
        if plan.frames > BUILD_MAX_FRAMES { return nil, "call depth exceeds 32 helpers" }
        resolved := child.declaration.name
        if existing, seen := plan.callees[resolved]; seen {
            if existing != child { return nil, fmt.tprintf("ambiguous helper %s", build_helper_label(call.text)) }
            continue
        }
        plan.callees[resolved] = child
        append(&decls, IR_Decl{kind = .Proc, proc_decl = child.declaration})
        append(&names, resolved)
    }
    features: Emitter_Features
    emitter := Emitter{features = &features, decls = decls[:]}
    bind_local_type(&emitter, parameter, "string")
    defer delete(emitter.local_types)
    analyzer := Repl_Semantic_Analyzer{emitter = &emitter, next_local = 1, program_proc_names = names[:]}
    append(&analyzer.locals, Repl_Semantic_Local{name = parameter, slot = 0, value = {kind = .String}})
    append(&analyzer.local_kinds, Semantic_Value_Kind.String)
    defer delete(analyzer.locals)
    defer delete(analyzer.local_kinds)
    root, valid := semantic_analyze_expr(&analyzer, helper.body[0], .String)
    if !valid || analyzer.ir.expressions[root].value.kind != .String {
        semantic_expression_ir_delete(&analyzer.ir)
        return nil, fmt.tprintf("ill-typed expression in %s", build_helper_label(name))
    }
    analyzer.ir.result_expr = root
    plan.ir = analyzer.ir
    helpers.plans[name] = plan
    complete = true
    return plan, ""
}

Build_Value :: struct { text: string, flag: bool }

// The typed analyzer stores each child before its parent. A callee uses the
// tail of its caller's scratch space. Only the final string escapes the plan.
build_string_result :: proc(plan: ^Build_String_Plan, input: string, scratch: []Build_Value) -> (string, bool) {
    ir := &plan.ir
    if len(ir.expressions) > len(scratch) { return "", false }
    values := scratch[:len(ir.expressions)]
    for expr, i in ir.expressions {
        children := ir.child_indices[expr.children_start:][:expr.children_count]
        #partial switch expr.kind {
        case .Local:
            if expr.operand != 0 { return "", false }
            values[i].text = input
        case .String_Literal:
            values[i].text = expr.string_value
        case .Program_Call:
            child := plan.callees[expr.resolved_name]
            if child == nil || len(children) != 1 { return "", false }
            result, ok := build_string_result(child, values[children[0]].text, scratch[len(values):])
            if !ok { return "", false }
            values[i].text = result
        case .If:
            values[i] = values[children[1]] if values[children[0]].flag else values[children[2]]
        case .Equal, .Not_Equal:
            left, right := values[children[0]], values[children[1]]
            equal := left.text == right.text if ir.expressions[children[0]].value.kind == .String else left.flag == right.flag
            values[i].flag = equal if expr.kind == .Equal else !equal
        case: return "", false
        }
    }
    return values[ir.result_expr].text, true
}

macro_build_call :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "build-call expects a helper and one string inside derive", span = macro_generated_span(form.span)}
    if active_derivation == nil || len(form.items) != 3 || form.items[1].kind != .Symbol { return {}, err, false }
    helpers := active_derivation.helpers
    plan, reason := build_string_plan(helpers, form.items[1], helpers.imported_macro)
    if plan == nil {
        err.message = reason
        if !strings.has_prefix(reason, "build-call needs") {
            err.message = fmt.tprintf("build-call requires a pure string -> string helper: %s", reason)
        }
        return {}, err, false
    }
    arg, failure, ok := macro_eval_expr(form.items[2], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if arg.kind != .String { return {}, err, false }
    scratch := make([]Build_Value, plan.steps)
    defer delete(scratch)
    result, evaluated := build_string_result(plan, arg.string_value, scratch)
    if !evaluated { return {}, err, false }
    return macro_owned_string_value(strings.clone(result)), {}, true
}
