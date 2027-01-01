package kvist

import "core:fmt"

Map_Part :: enum { Key, Value }
map_part_name :: proc(part: Map_Part) -> string { return "keys" if part == .Key else "values" }
Expiring_Text :: enum u8 { None, Data, Cleanup }

map_contains_text :: proc(ty: string, part: Map_Part) -> bool {
    key, value, table := map_type_parts(ty)
    return table && (key if part == .Key else value) == "string"
}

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
projected_map_slot :: proc(e: ^Emitter, form: CST_Form, part: Map_Part, selected: ^Proc_Decl = nil, depth := 0) -> int {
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
            if part == .Key { slot = projected_loop_slot(e, form, fn, write, dst) }
        } else {
            slot = forwarded_store_slot(e, form, fn, write, dst, true, part, depth)
        }
    } else {
        call := forwarded_callbacks(e, form, fn, body)
        inner := projected_map_slot(e, call, part, nil, depth+1)
        if inner > 0 { slot = forwarded_key_source(e, form, fn, body.items[inner]) }
    }
    if slot > 0 && depth == 0 {
        if form.items[slot].kind == .String { return 0 }
        ty, known := obvious_form_type(e, projected_key_root(form.items[slot]))
        if !known || !(projected_data_source(ty) || ty == "string") { return 0 }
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

// Buckets, keys and values have independent storage. Track the part
// that outlives its source, including through an allocating wrapper.
projected_map_origin :: proc(e: ^Emitter, form: CST_Form, part: Map_Part) -> (Span, Expiring_Text) {
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        if local := lookup_local_binding(e, name); local != nil { return form.span, local.map_borrows[part] }
        return {}, .None
    }
    slot := projected_map_slot(e, form, part)
    if slot == 0 { return {}, .None }
    return form.items[slot].span, projected_source_origin(e, form.items[slot])
}

local_text_backing :: proc(local: ^Param) -> Expiring_Text {
    if local.ty == "string" {
        if local.ownership == .Owned { return .Cleanup }
        return local.text_borrow
    }
    if projected_data_source(local.ty) && !local.caller_backed_data &&
       (local.owner_flag != "" || local.ownership == .Owned) { return .Data }
    return .None
}

// A Data child or a text alias can supply a single update. Only trace
// visible bindings, using the same result walk as the reduction step.
local_text_origin :: proc(e: ^Emitter, value: CST_Form) -> Expiring_Text {
    if value.kind == .Symbol {
        name := map_name(value.text)
        defer delete(name)
        if local := lookup_local_binding(e, name); local != nil { return local_text_backing(local) }
        return .None
    }
    if value.kind != .List { return .None }
    for i := len(e.local_types)-1; i >= 0; i -= 1 {
        local := &e.local_types[i]
        origin := local_text_backing(local)
        if origin == .None || lookup_local_binding(e, local.name) != local { continue }
        query := Result_Dependency_Query{projected = true, data_views = true}
        defer delete(query.states)
        if result_dependency_expr(e, value, []string{local.name}, "string", 0, 1, &query, 0) &&
           !query.uncertain { return origin }
    }
    return .None
}

projected_source_origin :: proc(e: ^Emitter, arg: CST_Form) -> Expiring_Text {
    source := projected_key_root(arg)
    if source.kind != .Symbol {
        ty, known := obvious_form_type(e, source)
        if known && (form_produces_owned_managed_type(e, source, ty) ||
                     (ty == "[dynamic]Data" && form_produces_owned_value(source, e))) { return .Data }
    }
    return local_text_origin(e, source)
}

projected_map_return_error :: proc(e: ^Emitter, form: CST_Form) -> Compile_Error {
    for part in Map_Part {
        span, origin := projected_map_origin(e, form, part)
        if origin == .None { continue }
        return map_borrow_error("returned", part, origin, span)
    }
    return {}
}

map_borrow_error :: proc(where_: string, part: Map_Part, origin: Expiring_Text, span: Span) -> Compile_Error {
    source := "local Data" if origin == .Data else "storage released in this scope"
    return {message = fmt.tprintf("%s map %s borrow text from %s. Keep the source alive in the caller or store an independent copy",
                                 where_, map_part_name(part), source), span = span}
}
