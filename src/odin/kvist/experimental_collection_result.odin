package kvist

import "core:strings"

// A library may choose a concrete destination when the callback declares
// a collection result. Never infer an overloaded or shadowed name from
// the first matching global. The normal transform checks the actual call.
macro_unary_collection_result :: proc(
    form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 2 {
        return {}, {message = "expected one callback", span = form.span}, false
    }
    arg, err, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, err, false }
    defer macro_value_delete_backing(&arg)
    unknown := macro_nil_value()
    if arg.kind != .Form { return unknown, {}, true }
    callback := arg.form
    result: Return_Spec
    if callback.kind == .Symbol && !callback.local_call && active_macro_lookup_index != nil {
        top, found := unary_function_declaration(active_macro_lookup_index, callback.text)
        if !found { return unknown, {}, true }
        decl, _, parsed := parse_decl(top)
        if !parsed || decl.kind != .Proc || len(decl.proc_decl.params) != 1 { return unknown, {}, true }
        if strings.contains(decl.proc_decl.params[0].ty, "$") { return unknown, {}, true }
        result = decl.proc_decl.returns
    } else if decl_head_name(callback) == "fn" {
        fn, _, parsed := parse_proc_literal_form(callback)
        if !parsed || len(fn.params) != 1 { return unknown, {}, true }
        result = fn.returns
    } else {
        return unknown, {}, true
    }
    if result.kind != .Single || strings.contains(result.single_ty, "$") { return unknown, {}, true }
    element, array := collection_element_type(result.single_ty)
    if result.single_ty == "Data" { element = "Data" } else if !array { return unknown, {}, true }
    shape := CST_Form{kind = .Vector, span = callback.span}
    for ty in ([]string{result.single_ty, element}) {
        append(&shape.items, CST_Form{kind = .Symbol, text = strings.clone(ty), span = callback.span})
    }
    return macro_owned_form_value(shape), {}, true
}
