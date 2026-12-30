package kvist

import "core:strings"

// A direct constructor may return text from one input while the procedure
// appends to a different caller-owned buffer. Follow each text field to
// its actual argument. A nested call or assignment could change that
// origin, so only admit simple operands and native appends before the tail.
deferred_record_inputs_independent :: proc(e: ^Emitter, bindings: []Binding, index: int, body: []CST_Form) -> bool {
    owner := bindings[index]
    if !owner.deferred_delete || owner.defer_with_cleanup || owner.name == "" ||
       decl_head_name(owner.value) != "make" || len(owner.value.items) != 2 || len(body) != 1 { return false }
    // No intervening statement may assign a view of the new allocation
    // to another argument or to the returned record.
    call := body[0]
    if decl_head_name(call) == "return" && len(call.items) == 2 { call = call.items[1] }
    if index+2 == len(bindings) {
        result := bindings[index+1]
        if result.name == "" || result.name == owner.name || result.deferred_delete || result.defer_with_cleanup ||
           !result_symbol_maps_to_name(call, result.name) { return false }
        call = result.value
    } else if index+1 != len(bindings) { return false }
    if decl_head_name(call) == "" || call.items[0].local_call { return false }
    _, fn, _ := resolve_direct_source_call(e, call.items[0].text, call.items[1:])
    if fn == nil || fn.returns.kind != .Single || len(fn.body) == 0 { return false }
    if _, local := lookup_local_type(e, fn.name); local { return false }
    record, known := proc_single_struct_return(e, fn)
    if !known { return false }
    tail := fn.body[len(fn.body)-1]
    if decl_head_name(tail) == "return" && len(tail.items) == 2 { tail = tail.items[1] }
    if tail.kind != .List || len(tail.items) < 2 || tail.items[0].local_call ||
       !result_symbol_maps_to_name(tail.items[0], record.name) { return false }
    if _, shadowed := find_proc_param(fn, record.name); shadowed { return false }
    for field in record.fields {
        if field.has_default || field.owns_string || field.owns_dynamic_array ||
           (field.ty != "string" && !type_text_is_plain_value(e, field.ty)) { return false }
    }
    positions, fallback := direct_call_arguments(e, fn, call.items[1:])
    defer delete(fallback)
    if len(positions) == 0 || len(positions) != len(fn.params) { return false }
    scratch := -1
    for param, i in fn.params {
        if param.ownership == .Owned || param.has_default ||
           positions[i] <= 0 || positions[i] >= len(call.items) { return false }
        arg := call.items[positions[i]]
        if result_dependency_name(arg, {owner.name}) {
            if scratch >= 0 || !strings.has_prefix(param.ty, "^[dynamic]") ||
               decl_head_name(arg) != "addr" || len(arg.items) != 2 ||
               !result_symbol_maps_to_name(arg.items[1], owner.name) { return false }
            scratch = i
        } else if !deferred_record_atom(arg) {
            return false
        }
    }
    if scratch < 0 { return false }
    for form in fn.body[:len(fn.body)-1] {
        if !form_is_native_append(e, form) || len(form.items) < 3 ||
           !result_symbol_maps_to_name(form.items[1], fn.params[scratch].name) { return false }
        for item in form.items[2:] {
            if !deferred_record_atom(item) { return false }
        }
    }
    for item, i in tail.items[1:] {
        if item.kind == .Keyword { continue }
        if !deferred_record_atom(item) { return false }
        field, found := ownership_ir_struct_field_for_call_arg(e, tail, i+1)
        if !found { return false }
        if field.ty != "string" || item.kind == .String { continue }
        parameter := false
        for param, j in fn.params {
            if param.ty != "string" || !result_symbol_maps_to_name(item, param.name) { continue }
            arg := call.items[positions[j]]
            if arg.kind == .String { parameter = true; break }
            if arg.kind != .Symbol { return false }
            name := map_name(arg.text)
            defer delete(name)
            ty, bound := lookup_local_type(e, name)
            parameter = bound && ty == "string"
            break
        }
        if !parameter { return false }
    }
    record_view_dependency(e, fn.name)
    return true
}

deferred_record_atom :: proc(form: CST_Form) -> bool {
    return form.kind == .Symbol || form.kind == .String || form.kind == .Bool || form.kind == .Number
}
