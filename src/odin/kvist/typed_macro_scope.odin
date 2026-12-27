package kvist

import "core:fmt"

// Each expansion borrows one declaration snapshot. Cache plans only within
// that snapshot, including when an editor reuses the surrounding context.
@(thread_local)
active_compile_helpers: ^Build_Helpers
@(thread_local)
active_compile_declarations: []CST_Top_Form
@(thread_local)
active_typed_macro: bool

typed_macro_declarations :: proc() -> []CST_Top_Form {
    return active_compile_declarations
}

Compile_Time_Scope :: struct {
    helpers: Build_Helpers,
    outer: ^Build_Helpers,
    outer_declarations: []CST_Top_Form,
    outer_typed: bool,
}

begin_compile_time_scope :: proc(scope: ^Compile_Time_Scope, forms: []CST_Top_Form) {
    when EXPERIMENTAL_TYPED_MACROS {
        scope.outer = active_compile_helpers
        scope.outer_declarations = active_compile_declarations
        scope.outer_typed = active_typed_macro
        active_typed_macro = false
        active_compile_declarations = forms
        active_compile_helpers = &scope.helpers
        scope.helpers.core_count, scope.helpers.core_slice = true, true
        for top in forms {
            switch decl_head_name(top.form) {
            case "defmacro", "defmacro-":
                if name, ok := decl_symbol_name(top.form); ok {
                    switch name {
                    case "case": scope.helpers.case_shadowed = true
                    case "count": scope.helpers.core_count = false
                    case "slice": scope.helpers.core_slice = false
                    }
                }
            case "defn", "defn-":
                if name, ok := decl_symbol_name(top.form); ok {
                    scope.helpers.procedures[name] = top
                }
            case "import":
                if entry, ok := import_entry_from_form(top.form); ok {
                    prev, seen := scope.helpers.string_imports[entry.alias]
                    scope.helpers.string_imports[entry.alias] = entry.path == "core:strings" && (!seen || prev)
                }
            }
        }
    }
}

end_compile_time_scope :: proc(scope: ^Compile_Time_Scope) {
    when EXPERIMENTAL_TYPED_MACROS {
        active_compile_helpers = scope.outer
        active_compile_declarations = scope.outer_declarations
        active_typed_macro = scope.outer_typed
        build_helpers_delete(&scope.helpers)
    }
}

expand_comptime :: proc(form: CST_Form) -> (CST_Form, Compile_Error, bool) {
    if len(form.items) != 2 {
        return {}, {message = "comptime expects exactly one expression", span = form.span}, false
    }
    value, issue, ok := evaluate_compile_time_expression(active_compile_helpers, form.items[1], .Invalid)
    if !ok { return {}, issue, false }
    defer macro_value_delete_backing(&value)
    return macro_take_form(&value, form.span)
}

// Evaluate operands by the macro's lexical rules. Only scalar results
// become literals in the checked arithmetic plan. A Form never becomes an
// executable expression just because it happens to contain a list.
typed_macro_arithmetic :: proc(
    form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    span := macro_generated_span(form.span)
    expr := CST_Form{kind = .List, span = span}
    defer delete_cst_form(&expr)
    append(&expr.items, clone_cst_form(form.items[0]))
    for item in form.items[1:] {
        value, err, ok := macro_eval_expr(item, macros, bindings)
        if !ok { return {}, err, false }
        defer macro_value_delete_backing(&value)
        if value.kind != .Int {
            return {}, {message = fmt.tprintf("%s expects compile-time integers", form.items[0].text), span = span}, false
        }
        literal, failure, valid := macro_take_form(&value, span)
        if !valid { return {}, failure, false }
        append(&expr.items, literal)
    }
    return evaluate_compile_time_expression(active_compile_helpers, expr, .Int)
}
