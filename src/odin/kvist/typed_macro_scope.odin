package kvist

import "core:fmt"

// Each expansion borrows one declaration snapshot. Cache plans only within
// that snapshot, including when an editor reuses the surrounding context.
@(thread_local)
active_compile_helpers: ^Build_Helpers
@(thread_local)
active_compile_scope: ^Compile_Time_Scope
@(thread_local)
active_typed_macro: bool

Compile_Time_Scope :: struct {
    helpers: Build_Helpers,
    outer: ^Compile_Time_Scope,
    declarations: []CST_Top_Form,
    generated_types: []CST_Top_Form,
    generator_path: string,
    positions: map[string]u32,
    outer_typed: bool,
    pattern_macros: [dynamic]User_Macro,
    planning_match: bool,
    imported_declarations: []CST_Top_Form,
    package_path: string,
}

begin_compile_time_scope :: proc(scope: ^Compile_Time_Scope, forms: []CST_Top_Form, macros: []User_Macro) {
    // Native constructor patterns share the declaration index. Build
    // that index and load the planner only on first use.
    scope.outer = active_compile_scope
    scope.declarations = forms
    active_compile_scope = scope
    when EXPERIMENTAL_TYPED_MACROS {
        scope.outer_typed = active_typed_macro
        active_typed_macro = false
        active_compile_helpers = &scope.helpers
        // Match macro lookup order, including a later local override.
        for m in macros {
            record_core_string_op(&scope.helpers, m)
        }
        for top in forms {
            switch decl_head_name(top.form) {
            case "defmacro", "defmacro-":
                if name, ok := decl_symbol_name(top.form); ok && name == "case" {
                    scope.helpers.case_shadowed = true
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
    active_compile_scope = scope.outer
    delete(scope.positions)
    delete_user_macro_slice(&scope.pattern_macros)
    when EXPERIMENTAL_TYPED_MACROS {
        active_compile_helpers = &scope.outer.helpers if scope.outer != nil else nil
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
