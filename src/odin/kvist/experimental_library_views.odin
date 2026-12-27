package kvist

import "core:strings"

// Reuse the return-path visitor for explicit returns and implicit tails.
// Every non-nil offer must slice a fixed or dynamic array field of the
// original state. Feed can also forward the checked finish call.
library_view_result :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string, count: int) -> bool {
    if count == 1 && form.kind == .Nil { return true }
    if frame.key.parameters == 0 { return false }
    state := frame.key.decl.params[0]
    if _, shadowed := result_path_lookup(frame, state.name); shadowed { return false }
    if count == len(frame.proof.library_finish.returns.named) && frame.key.decl != frame.proof.library_finish {
        target, found := result_path_call(frame, form)
        return found && target == frame.proof.library_finish && result_symbol_maps_to_name(form.items[1], state.name)
    }
    if count != 1 || decl_head_name(form) != "__kvist_slice" || len(form.items) < 2 || form.items[1].kind != .Symbol {
        return false
    }
    base := map_value_path(form.items[1].text)
    defer delete(base)
    dot := strings.index(base, ".")
    if dot < 1 || base[:dot] != state.name { return false }
    field, ok := struct_field_type_for_update(frame.proof.e, state.ty, base[dot+1:])
    if !ok || !(type_text_is_fixed_array(field) || type_text_is_dynamic_array(field)) { return false }
    elem, array := collection_element_type(field)
    return array && elem == ty[2:]
}

check_library_view_storage :: proc(e: ^Emitter, feed, finish: ^Proc_Decl, step: Transform_Step) -> Compile_Error {
    proof := Result_Path_Proof{e = e, seen = make(map[Result_Dependency_Key]bool), library_finish = finish}
    defer delete(proof.seen)
    for decl, i in ([]^Proc_Decl{feed, finish}) {
        if !result_path_proc(&proof, {decl = decl, parameters = 1}) {
            return {message = "borrowed library view must directly slice a state array field or return nil. Feed may forward finish on the same state", span = step.callback.items[i+1].span}
        }
    }
    return {}
}

// The step owns the backing storage until its next call or close. A plain
// return type alone cannot prevent a callback from publishing the slice
// through a field or another function. Prove the hand-off by accepting only
// direct, by-value iteration over the view in the projection.
library_view_read_error :: proc(form: CST_Form, name: string) -> Compile_Error {
    if form.kind == .Symbol {
        symbol := form
        symbol.text = strings.trim_left(form.text, "&^")
        if !result_dependency_name(symbol, {name}) { return {} }
        return {message = "borrowed library view can only be read directly in a for loop. Copy its elements into a plain value or use owned groups", span = form.span}
    }
    if decl_head_name(form) == "for" && len(form.items) >= 3 {
        bindings := form.items[1]
        n := len(bindings.items)
        if bindings.kind == .Vector && (n == 2 || n == 3) &&
           result_symbol_maps_to_name(bindings.items[n-1], name) {
            for item in bindings.items[:n-1] {
                binding := map_name(item.text)
                defer delete(binding)
                if item.kind != .Symbol || !is_plain_identifier_text(binding) || binding == name {
                    return {message = "borrowed library view requires a simple by-value loop binding", span = item.span}
                }
            }
            for item in form.items[2:] {
                if err := library_view_read_error(item, name); err.message != "" { return err }
            }
            return {}
        }
    }
    for item in form.items {
        if err := library_view_read_error(item, name); err.message != "" { return err }
    }
    return {}
}

check_library_projection :: proc(e: ^Emitter, view: string, suffix: []Transform_Step, span: Span) -> Compile_Error {
    if len(suffix) == 0 || suffix[0].kind != .Map || suffix[0].callback.kind != .Symbol {
        return {message = "borrowed library view requires an immediate (map projection) with a named function. Use owned groups to keep the contents", span = span}
    }
    callback := suffix[0].callback
    name := map_name(callback.text)
    defer delete(name)
    if _, shadowed := lookup_local_type(e, name); shadowed && !callback.bound_transform {
        return {message = "borrowed library view projection is a local binding. Use a named package function", span = callback.span}
    }
    decl, ok := find_proc_decl(e, name)
    if !ok || len(decl.body) == 0 || len(decl.params) != 1 || decl.params[0].ty != view ||
       decl.returns.kind != .Single || !type_text_is_plain_value(e, decl.returns.single_ty) {
        return {message = "borrowed library view projection must accept the view and return a plain value", span = span}
    }
    if err := scratch_callback(e, callback); err.message != "" { return err }
    for form in decl.body {
        if err := library_view_read_error(form, decl.params[0].name); err.message != "" {
            return scratch_diagnostic(e, name, err)
        }
    }
    return {}
}
