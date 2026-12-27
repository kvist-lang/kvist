package kvist

import "core:fmt"

// Consume one argument. Caller syntax must cross the bounded expression
// evaluator before it can become a scalar. Values already computed by a
// nested macro keep their kind, without a round trip through printed syntax.
macro_typed_argument :: proc(
    kind: Macro_Param_Kind, argument: Macro_Value, span: Span,
) -> (Macro_Value, Compile_Error, bool) {
    value := argument
    expected: Semantic_Value_Kind
    switch kind {
    case .Untyped, .Form, .Raw_Form: return value, {}, true
    case .Symbol, .Type:
        if value.kind == .Form && value.form.kind == .Symbol { return value, {}, true }
        macro_value_delete_backing(&value)
        label := "Symbol" if kind == .Symbol else "Type"
        return {}, {message = fmt.tprintf("expected a %s argument", label), span = span}, false
    case .String:
        if value.kind == .String { return value, {}, true }
        expected = .String
    case .Bool:
        if value.kind == .Bool { return value, {}, true }
        expected = .Bool
    case .Int:
        if value.kind == .Int {
            wide := false
            build_check_width(&wide, value.int_value)
            if wide { return {}, {message = COMPILE_TIME_WIDTH_ERROR, span = span}, false }
            return value, {}, true
        }
        expected = .Int
    }
    defer macro_value_delete_backing(&value)
    if value.kind == .Form {
        return evaluate_compile_time_expression(active_compile_helpers, value.form, expected)
    }
    return {}, {
        message = fmt.tprintf("expected a compile-time %s", semantic_type_for_value_kind(expected)),
        span = span,
    }, false
}

macro_nested_argument :: proc(
    kind: Macro_Param_Kind, arg: CST_Form, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    if kind == .Untyped { return macro_eval_expr(arg, macros, bindings) }
    if kind == .Raw_Form || kind == .Form {
        if arg.kind == .Symbol {
            if value, found := macro_lookup_binding(bindings, arg.text); found {
                if value.kind == .Form { return value, {}, true }
                defer macro_value_delete_backing(&value)
                if kind == .Form {
                    // A scalar argument can be forwarded as literal syntax.
                    form, err, valid := macro_take_form(&value, arg.span)
                    if !valid { return {}, err, false }
                    return macro_owned_form_value(form), {}, true
                }
            }
        }
        return macro_form_value(arg), {}, true
    }
    if kind == .Symbol || kind == .Type {
        if arg.kind == .Symbol {
            if value, found := macro_lookup_binding(bindings, arg.text); found {
                return macro_typed_argument(kind, value, arg.span)
            }
            return macro_form_value(arg), {}, true
        }
    }
    // Retain the literal until the checked decoder has seen it.
    if arg.kind == .Number || arg.kind == .String || arg.kind == .Bool {
        return macro_typed_argument(kind, macro_form_value(arg), arg.span)
    }
    value, err, valid := macro_eval_expr(arg, macros, bindings)
    if !valid { return {}, err, false }
    return macro_typed_argument(kind, value, arg.span)
}
