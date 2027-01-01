package kvist

// A temporary record passed by value has no binding to clean up its
// fields. For a proven reader, keep the caller's existing string owners
// alive. A bound record, an owned parameter or an opaque call continues
// to use the usual aggregate transfer rules.
inline_text_record :: proc(e: ^Emitter, value: CST_Form) -> ^Struct_Decl {
    if value.kind != .List || len(value.items) < 2 || value.items[0].kind != .Symbol ||
       value.items[0].local_call { return nil }
    name := map_name(value.items[0].text)
    defer delete(name)
    record, found := find_struct_decl(e, name)
    if !found { return nil }
    text := false
    for field in record.fields {
        if field.ty == "string" && !field.owns_string { text = true }
        else if !type_text_is_plain_value(e, field.ty) { return nil }
    }
    return record if text else nil
}

inline_text_input :: proc(e: ^Emitter, call: CST_Form, actual: int) -> bool {
    value := call.items[actual+1]
    record := inline_text_record(e, value)
    if record == nil { return false }
    // Keep opaque or consuming initializers on the normal lowering path.
    for arg in value.items[1:] {
        if !record_read_interval(e, arg) { return false }
    }
    return text_record_reader(e, call, actual, record, 0)
}

// A fresh allocation inside the constructor has no existing owner to
// keep alive. Reject it even if the reader projects a different field.
inline_text_input_error :: proc(e: ^Emitter, call: CST_Form) -> Compile_Error {
    for arg, i in call.items[1:] {
        if arg.kind != .List || len(arg.items) < 2 { continue }
        for value, j in arg.items[1:] {
            if value.kind != .List { continue }
            record := inline_text_record(e, arg)
            if record == nil { break }
            member, found := ownership_ir_struct_field_for_call_arg(e, arg, j+1)
            if !found || member.ty != "string" || !optional_value_may_own(e, value, member.ty) { continue }
            if text_record_reader(e, call, i, record, 0) {
                return {message = "an inline record passed to a text reader cannot clean up an owned string. Bind the record separately and keep it alive while using the text", span = value.span}
            }
            break
        }
    }
    return {}
}

// Prove observation independently of the dependency query. Knowing
// which field supplies the result says nothing about whether the
// procedure also deletes a sibling. Follow only unchanged forwarding.
text_record_reader :: proc(e: ^Emitter, call: CST_Form, actual: int, record: ^Struct_Decl, depth: int) -> bool {
    if depth > 12 || len(call.items) < 2 || call.items[0].kind != .Symbol || call.items[0].local_call { return false }
    args := call.items[1:]
    _, fn, _ := resolve_direct_source_call(e, call.items[0].text, args)
    if fn == nil { fn, _ = named_result_call_decl(e, call) }
    if fn == nil || len(fn.body) == 0 { return false }
    fn = selected_text_wrapper(e, fn, args)
    if fn.returns.kind == .Named {
        if len(fn.returns.named) != 2 || fn.returns.named[0].ty != "string" ||
           fn.returns.named[1].ty != "bool" || fn.returns.named[0].ownership != .Default { return false }
    } else if fn.returns.kind != .Single || fn.returns.single_ty != "string" || fn.owns_result { return false }
    slot, known := call_parameter_index(selected_arguments(fn, args, e), actual)
    if !known || fn.params[slot].ownership == .Owned { return false }
    param := fn.params[slot]
    declared, ok := find_struct_decl(e, param.ty)
    if !ok || declared != record { return false }
    for p in fn.params { if p.has_default { return false } }
    record_view_dependency(e, fn.name)
    // A reader can return early on a hit. Check every condition
    // and exit before treating its parameter as read-only.
    for stmt in fn.body[:len(fn.body)-1] {
        if !record_read_interval(e, stmt) { return false }
    }
    body := fn.body[len(fn.body)-1]
    if record_read_interval(e, body) { return true }
    if len(fn.body) != 1 { return false }
    if reader := optional_value_call(body); reader != nil {
        if !record_read_interval(e, body.items[3]) { return false }
        body = reader^
    }
    if body.kind != .List || len(body.items) < 2 { return false }
    forwarded := -1
    for arg, i in body.items[1:] {
        if result_symbol_maps_to_name(arg, param.name) {
            if forwarded >= 0 { return false }
            forwarded = i
        } else if record_mentions(arg, param.name) || len(arg.items) > 0 { return false }
    }
    if forwarded < 0 { return false }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in fn.params { bind_local_type(e, p.name, p.ty) }
    return text_record_reader(e, body, forwarded, record, depth+1)
}
