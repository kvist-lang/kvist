package kvist

projected_key_root :: proc(source: CST_Form) -> CST_Form {
    root := source
    for len(root.items) >= 2 && (decl_head_name(root) == "__kvist_slice" || decl_head_name(root) == "odin-slice") {
        root = root.items[1]
    }
    return root
}

projected_data_source :: proc(ty: string) -> bool {
    return ty == "Data" || ty == "[dynamic]Data" || ty == "[]Data"
}

// Resolve an allocating wrapper by the store into its returned map.
// This evidence of dependency never establishes independent ownership.
projected_key_slot :: proc(e: ^Emitter, form: CST_Form, selected: ^Proc_Decl = nil, depth := 0) -> int {
    if e == nil || depth > 12 || form.kind != .List || len(form.items) < 2 ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return 0 }
    fn := selected
    if fn == nil { fn = direct_arguments(e, form).decl }
    if !direct_map_return(fn) { return 0 }
    record_view_dependency(e, fn.name)
    body := fn.body[0]
    if decl_head_name(body) == "return" && len(body.items) == 2 { body = body.items[1] }
    slot := 0
    if decl_head_name(body) == "let" {
        if len(body.items) != 4 { return 0 }
        bindings, write, result := body.items[1], body.items[2], body.items[3]
        if decl_head_name(result) == "return" && len(result.items) == 2 { result = result.items[1] }
        if len(bindings.items) != 2 || bindings.items[0].kind != .Symbol ||
           !is_symbol(result, bindings.items[0].text) || decl_head_name(bindings.items[1]) != "make" { return 0 }
        dst := map_name(result.text)
        defer delete(dst)
        if decl_head_name(write) == "discard" && len(write.items) == 2 { write = write.items[1] }
        if decl_head_name(write) == "for" {
            slot = projected_loop_slot(e, form, fn, write, dst)
        } else {
            slot = forwarded_store_slot(e, form, fn, write, dst, true, depth)
        }
    } else {
        call := forwarded_callbacks(e, form, fn, body)
        inner := projected_key_slot(e, call, nil, depth+1)
        if inner > 0 { slot = forwarded_key_source(e, form, fn, body.items[inner]) }
    }
    if slot > 0 && depth == 0 {
        ty, known := obvious_form_type(e, projected_key_root(form.items[slot]))
        if !known || !projected_data_source(ty) { return 0 }
    }
    return slot
}

// Native slice loops can store a projected item directly in an indexed
// update without going through a protocol consumer.
projected_loop_slot :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, loop: CST_Form, dst: string) -> int {
    if len(loop.items) != 3 || len(loop.items[1].items) != 2 { return 0 }
    iter, update := loop.items[1], loop.items[2]
    if decl_head_name(update) != "mut!" || len(update.items) < 3 { return 0 }
    place := update.items[1]
    if decl_head_name(place) != "__kvist_index" || len(place.items) != 3 ||
       !result_symbol_maps_to_name(place.items[1], dst) { return 0 }
    project := place.items[2]
    if len(project.items) != 2 || !is_symbol(project.items[1], iter.items[0].text) { return 0 }
    callback := forwarded_key_source(e, form, fn, project.items[0])
    if callback == 0 || !reduction_callback_borrows(e, form.items[callback], 1, 1, data_views = true) { return 0 }
    return forwarded_key_source(e, form, fn, iter.items[1])
}

// The table owns its buckets independently of the bytes behind each
// string. A retained alias of an unmodified caller input is still safe.
projected_keys_expire :: proc(e: ^Emitter, form: CST_Form) -> (Span, bool) {
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        local := lookup_local_binding(e, name)
        return form.span, local != nil && local.local_key_borrow
    }
    slot := projected_key_slot(e, form)
    if slot == 0 { return {}, false }
    return projected_source_expires(e, form.items[slot])
}

projected_source_expires :: proc(e: ^Emitter, arg: CST_Form) -> (Span, bool) {
    source := projected_key_root(arg)
    if source.kind != .Symbol {
        ty, known := obvious_form_type(e, source)
        return source.span, known && (form_produces_owned_managed_type(e, source, ty) ||
                                      (ty == "[dynamic]Data" && form_produces_owned_value(source, e)))
    }
    name := map_name(source.text)
    defer delete(name)
    local := lookup_local_binding(e, name)
    return source.span, local != nil && !local.caller_backed_data &&
                        (local.owner_flag != "" || local.ownership == .Owned)
}

projected_key_return_error :: proc(e: ^Emitter, form: CST_Form) -> Compile_Error {
    if span, expires := projected_keys_expire(e, form); expires {
        return {message = "returned map keys borrow text from local Data. Keep the source alive in the caller or use managed Data keys", span = span}
    }
    return {}
}
