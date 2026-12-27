package kvist

import "core:fmt"
import "core:strings"

// A typed macro argument and a standalone comptime expression have no
// generated procedure on which to place the derivation width assertion.
// Reject executed values that would depend on a wide target int.
COMPILE_TIME_WIDTH_ERROR :: "compile-time expression requires an int wider than 32 bits"

compile_time_result :: proc(value: Build_Value, kind: Semantic_Value_Kind) -> Macro_Value {
    #partial switch kind {
    case .Bool:   return macro_bool_value(value.flag)
    case .Int:    return macro_int_value(value.number)
    case .String: return macro_owned_string_value(strings.clone(value.text))
    }
    return {}
}

// Accept caller expressions only through the scalar analyzer. In particular,
// a list in this position cannot run macro builtins such as read-file.
evaluate_compile_time_expression :: proc(
    helpers: ^Build_Helpers, expr: CST_Form, expected: Semantic_Value_Kind,
) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{span = expr.span, message = "expected a compile-time int, bool or string"}
    #partial switch expected {
    case .Invalid:
    case .Int:    err.message = "expected a compile-time int"
    case .Bool:   err.message = "expected a compile-time bool"
    case .String: err.message = "expected a compile-time string"
    case: return {}, err, false
    }

    // Most arguments are literals. Preserve the same checked decoding as
    // nested expressions without preparing an IR plan for each one.
    #partial switch expr.kind {
    case .Bool:
        if expected != .Invalid && expected != .Bool { return {}, err, false }
        return macro_bool_value(expr.text == "true"), {}, true
    case .Number:
        if expected != .Invalid && expected != .Int { return {}, err, false }
        n, parsed := repl_plan_parse_int(expr.text)
        if !parsed {
            if number_literal_type(expr.text) == "int" {
                err.message = fmt.tprintf("%s: invalid or out-of-range integer literal", err.message)
            }
            return {}, err, false
        }
        wide := false
        build_check_width(&wide, n)
        if wide { return {}, {message = COMPILE_TIME_WIDTH_ERROR, span = expr.span}, false }
        return macro_int_value(n), {}, true
    case .String:
        if expected != .Invalid && expected != .String { return {}, err, false }
        s, owned, ok := unquote_odin_string(expr.text)
        if !ok { return {}, err, false }
        if !owned { s = strings.clone(s) }
        return macro_owned_string_value(s), {}, true
    case .Symbol:
        err.message = fmt.tprintf("%s: unknown compile-time symbol %s", err.message, expr.text)
        return {}, err, false
    case .List:
    case: return {}, err, false
    }

    local: Build_Helpers
    scope := helpers
    if scope == nil { scope = &local }
    defer if helpers == nil { build_helpers_delete(&local) }
    plan: Build_Plan
    defer build_plan_delete(&plan)
    reason := plan_build_expression(scope, &plan, expr, expected, scope.imported_macro)
    if reason != "" {
        err.message = fmt.tprintf("%s: %s", err.message, reason)
        return {}, err, false
    }
    result_kind := plan.ir.expressions[plan.ir.result_expr].value.kind
    if !build_scalar_type(semantic_type_for_value_kind(result_kind)) { return {}, err, false }
    if len(scope.scratch) < plan.steps { resize(&scope.scratch, plan.steps) }
    wide := false
    storage: Build_String_Storage
    defer build_string_storage_delete(&storage)
    result, failure, evaluated := evaluate_build_plan(&plan, nil, scope.scratch[:plan.steps], &wide, &storage)
    if !evaluated {
        if failure.note != nil { failure.span = expr.span }
        return {}, failure, false
    }
    if wide { return {}, {message = COMPILE_TIME_WIDTH_ERROR, span = expr.span}, false }
    return compile_time_result(result, result_kind), {}, true
}
