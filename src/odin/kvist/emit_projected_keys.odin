package kvist

import "core:strings"

// A key projection must actually return its input's text. Its signature
// alone would also match a constant, a clone, or a captured string.
data_key_projection :: proc(e: ^Emitter, callback: CST_Form, depth := 0) -> bool {
    if depth > 12 || callback.local_call { return false }
    body: CST_Form
    param: string
    if callback.kind == .Symbol {
        _, fn, ok := resolve_proc_call_decl(e, callback.text)
        if !ok || fn == nil || len(fn.params) != 1 || fn.params[0].ty != "Data" ||
           fn.returns.kind != .Single || fn.returns.single_ty != "string" || len(fn.body) != 1 { return false }
        record_view_dependency(e, fn.name)
        body, param = fn.body[0], fn.params[0].name
    } else if decl_head_name(callback) == "fn" {
        literal, _, ok := parse_proc_literal_form(callback)
        if !ok { return false }
        defer delete(literal.params)
        defer delete(literal.body)
        defer delete(literal.returns.named)
        if len(literal.params) != 1 || literal.params[0].ty != "Data" ||
           literal.returns.kind != .Single || literal.returns.single_ty != "string" || len(literal.body) != 1 { return false }
        body, param = literal.body[0], literal.params[0].name
    } else {
        return false
    }
    if body.kind != .List || len(body.items) < 2 || body.items[0].local_call { return false }
    if known_odin_call_lifetime(body) == .Borrowed {
        return len(body.items) == 3 && result_symbol_maps_to_name(body.items[2], param)
    }
    return len(body.items) == 2 && result_symbol_maps_to_name(body.items[1], param) &&
           data_key_projection(e, body.items[0], depth+1)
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

// The installed reducer writes exactly the projected key into a fresh
// table. Resolve the declaration before applying its contract. A user's
// count-by or an arbitrary Reducible need not have this ownership model.
// This is evidence of a dependency only, never a proof of independence.
projected_key_slot :: proc(e: ^Emitter, form: CST_Form, selected: ^Proc_Decl = nil, depth := 0) -> int {
    if e == nil || depth > 12 || form.kind != .List || len(form.items) < 2 ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return 0 }
    args := form.items[1:]
    fn := selected
    if fn == nil { _, fn, _ = resolve_direct_source_call(e, form.items[0].text, args) }
    if !direct_map_return(fn) { return 0 }
    positions, fallback := direct_call_arguments(e, fn, args)
    defer delete(fallback)
    if len(positions) == 0 { return 0 }
    record_view_dependency(e, fn.name)
    body := fn.body[0]
    if decl_head_name(body) == "let" {
        if len(positions) != 2 { return 0 }
        package_name := "kvist:coll"
        if strings.has_suffix(fn.name, "__count_by_impl") {
            package_name = "kvist:arr"
        } else if !strings.has_suffix(fn.name, "__count_by") { return 0 }
        if !data_key_projection(e, form.items[positions[0]]) { return 0 }
        ensure_emitter_indexes(e)
        idx, found := e.proc_indices[fn.name]
        if !found || &e.decls[idx].proc_decl != fn { return 0 }
        library: string
        defer delete(library)
        if !installed_package_source(e.decls[idx].source_path, &library, package_name) { return 0 }
        if depth == 0 {
            ty, known := obvious_form_type(e, projected_key_root(form.items[positions[1]]))
            if !known || !projected_data_source(ty) { return 0 }
        }
        return positions[1]
    }
    slot := projected_key_slot(e, body, nil, depth+1)
    if slot == 0 { return 0 }
    for param, i in fn.params {
        if projected_data_source(param.ty) && result_symbol_maps_to_name(projected_key_root(body.items[slot]), param.name) { return positions[i] }
    }
    return 0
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
    source := projected_key_root(form.items[slot])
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
