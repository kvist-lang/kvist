package kvist

import "core:strings"

// The declaration lookup does not know a caller's local bindings. Only
// consult it at the outer call of a top-level unannotated def initializer.
function_initializer_span :: proc(form: CST_Form) -> Span {
    head := decl_head_name(form)
    if head != "def" && head != "def-" { return {} }
    n := len(form.items)
    if n != 3 && !(n == 4 && form.items[2].kind == .String) { return {} }
    if strings.has_suffix(form.items[1].text, ":") { return {} }
    return form.items[n-1].span
}

// Earlier expansions include composed functions. Original declarations also
// allow forward references to defn. Never run a macro to discover its type.
unary_function_declaration :: proc(index: ^Macro_Lookup_Index, name: string) -> (CST_Top_Form, bool) {
    for forms in ([][]CST_Top_Form{index.expanded, index.declarations}) {
        for top in forms {
            if len(top.form.items) < 2 || !is_symbol(top.form.items[1], name) { continue }
            switch decl_head_name(top.form) {
            case "defn", "defn-", "def", "def-": return top, true
            }
        }
    }
    return {}, false
}

macro_unary_signature :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "expected a named unary function with an explicit concrete result", span = form.span}
    if len(form.items) != 2 || active_macro_lookup_index == nil { return {}, err, false }
    if !active_macro_call_span_set || active_macro_lookup_index.initializer == {} ||
       active_macro_call_span != active_macro_lookup_index.initializer {
        return {}, {message = "function composition requires a top-level def initializer", span = active_macro_call_span}, false
    }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if arg.kind != .Form { return {}, err, false }
    err.span = arg.form.span
    if arg.form.kind != .Symbol || arg.form.local_call { return {}, err, false }
    top, found := unary_function_declaration(active_macro_lookup_index, arg.form.text)
    if !found { return {}, err, false }
    decl, issue, parsed := parse_decl(top)
    if !parsed { return {}, issue, false }
    fn := &decl.proc_decl
    if decl.kind != .Proc || len(fn.params) != 1 || fn.returns.kind != .Single { return {}, err, false }
    param := fn.params[0]
    if param.has_default || param.ownership == .Owned || param.mutable ||
       strings.has_prefix(param.name, "$") || strings.contains(param.ty, "$") ||
       strings.contains(fn.returns.single_ty, "$") || len(fn.where_constraints) != 0 {
        return {}, err, false
    }
    result := CST_Form{kind = .Vector, span = arg.form.span}
    for ty in ([]string{param.ty, fn.returns.single_ty}) {
        append(&result.items, CST_Form{kind = .Symbol, text = strings.clone(ty), span = arg.form.span})
    }
    return macro_owned_form_value(result), {}, true
}
