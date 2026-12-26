package kvist

import "core:fmt"
import "core:strings"

// M7 trial. Only a derivation may evaluate a helper. There is no native
// fallback, host initialization, worker, or reference to live REPL state.
EXPERIMENTAL_BUILD_CALL :: EXPERIMENTAL_DERIVATION && #config(KVIST_EXPERIMENTAL_BUILD_CALL, false)

Build_Helpers :: struct {
    procedures: map[string]CST_Form,
    plans: map[string]Semantic_Expression_IR,
}

// Reject unsupported operations before analyzing calls. Check both branches,
// including the one a particular input won't take.
build_string_expression :: proc(form: CST_Form, parameter: string, remaining: ^int, depth := 0) -> bool {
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
    case: return false
    }
    for item in form.items[1:] {
        if !build_string_expression(item, parameter, remaining, depth+1) { return false }
    }
    return true
}

build_string_plan :: proc(form: CST_Form) -> (Semantic_Expression_IR, bool) {
    helper, _, parsed := parse_proc_decl(form)
    if !parsed || len(helper.params) != 1 || len(helper.body) != 1 ||
       helper.params[0].ty != "string" || helper.params[0].has_default ||
       helper.returns.kind != .Single || helper.returns.single_ty != "string" ||
       helper.calling_convention != "" || len(helper.where_constraints) != 0 { return {}, false }
    parameter := helper.params[0].name
    remaining := 512
    if !build_string_expression(helper.body[0], parameter, &remaining) { return {}, false }

    features: Emitter_Features
    emitter := Emitter{features = &features}
    bind_local_type(&emitter, parameter, "string")
    analyzer := Repl_Semantic_Analyzer{emitter = &emitter, next_local = 1}
    append(&analyzer.locals, Repl_Semantic_Local{name = parameter, slot = 0, value = {kind = .String}})
    append(&analyzer.local_kinds, Semantic_Value_Kind.String)
    root, valid := semantic_analyze_expr(&analyzer, helper.body[0], .String)
    if !valid || analyzer.ir.expressions[root].value.kind != .String { return {}, false }
    analyzer.ir.result_expr = root
    return analyzer.ir, true
}

// The typed analyzer stores each child before its parent. String values
// borrow either the input or a literal until the final copy into macro data.
build_string_result :: proc(plan: Semantic_Expression_IR, input: string) -> (Macro_Value, bool) {
    Value :: struct { text: string, flag: bool }
    values := make([]Value, len(plan.expressions))
    defer delete(values)
    for expr, i in plan.expressions {
        children := plan.child_indices[expr.children_start:][:expr.children_count]
        #partial switch expr.kind {
        case .Local:
            if expr.operand != 0 { return {}, false }
            values[i].text = input
        case .String_Literal:
            values[i].text = expr.string_value
        case .If:
            values[i] = values[children[1]] if values[children[0]].flag else values[children[2]]
        case .Equal, .Not_Equal:
            left, right := values[children[0]], values[children[1]]
            equal := left.text == right.text if plan.expressions[children[0]].value.kind == .String else left.flag == right.flag
            values[i].flag = equal if expr.kind == .Equal else !equal
        case: return {}, false
        }
    }
    return macro_owned_string_value(strings.clone(values[plan.result_expr].text)), true
}

macro_build_call :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "build-call expects a helper and one string inside derive", span = macro_generated_span(form.span)}
    if active_derivation == nil || len(form.items) != 3 || form.items[1].kind != .Symbol { return {}, err, false }
    helpers := active_derivation.helpers
    name := form.items[1].text
    helper, found := helpers.procedures[name]
    if !found || unresolved_package_name(helper, form.items[1]) {
        err.message = fmt.tprintf("build-call needs an ordinary defn available before derivation: %s", display_head_name(name))
        return {}, err, false
    }
    plan, prepared := helpers.plans[name]
    if !prepared {
        plan, prepared = build_string_plan(helper)
        if !prepared {
            err.message = fmt.tprintf("build-call requires a pure string -> string helper using only literals, its argument, if and equality: %s", display_head_name(name))
            return {}, err, false
        }
        helpers.plans[name] = plan
    }
    arg, failure, ok := macro_eval_expr(form.items[2], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if arg.kind != .String { return {}, err, false }
    result, evaluated := build_string_result(plan, arg.string_value)
    if !evaluated { return {}, err, false }
    return result, {}, true
}
