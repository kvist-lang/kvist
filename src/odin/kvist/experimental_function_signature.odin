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

// An optional query lets a library defer to the existing transform
// grammar. A declaration alone never authorizes a local signature lookup.
macro_declared_proc :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 2 {
        return {}, {message = "expected one function name", span = form.span}, false
    }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if active_macro_lookup_index == nil || arg.kind != .Form || arg.form.kind != .Symbol || arg.form.local_call {
        return macro_bool_value(false), {}, true
    }
    top, known := unary_function_declaration(active_macro_lookup_index, arg.form.text)
    if !known { return macro_bool_value(false), {}, true }
    head := decl_head_name(top.form)
    items := top.form.items[:]
    literal := function_initializer_span(top.form) != {} && decl_head_name(items[len(items)-1]) == "fn"
    return macro_bool_value(head == "defn" || head == "defn-" || literal), {}, true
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

// Resolve only the head. Operands are still expanded, bound and type
// checked where the library macro was called.
macro_transform_head :: proc(form: CST_Form) -> (Macro_Value, Compile_Error, bool) {
    issue := Compile_Error{message = "expected a built-in transform name", span = macro_generated_span(form.span)}
    if len(form.items) != 2 || form.items[1].kind != .String { return {}, issue, false }
    name := unquote_string(form.items[1].text)
    if kind, step := transform_step_kind(name); name != "comp" && (!step || kind == .Library) {
        return {}, issue, false
    }
    return macro_owned_form_value({kind = .Symbol, text = strings.clone(name), span = issue.span, resolved_transform_head = true}), {}, true
}
