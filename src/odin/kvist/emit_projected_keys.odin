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
        if !ok || len(fn.params) != 1 || fn.params[0].ty != "Data" ||
           fn.returns.kind != .Single || fn.returns.single_ty != "string" || len(fn.body) != 1 { return false }
        record_view_dependency(e, fn.name)
        body, param = fn.body[0], fn.params[0].name
    } else if decl_head_name(callback) == "fn" {
        literal, _, ok := parse_proc_literal_form(callback)
        if !ok || len(literal.params) != 1 || literal.params[0].ty != "Data" ||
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
        if len(positions) != 2 || !strings.has_suffix(fn.name, "__count_by") ||
           !data_key_projection(e, form.items[positions[0]]) { return 0 }
        ensure_emitter_indexes(e)
        idx, found := e.proc_indices[fn.name]
        if !found || &e.decls[idx].proc_decl != fn { return 0 }
        library: string
        defer delete(library)
        if !core_protocol_source(e.decls[idx].source_path, &library) { return 0 }
        if depth == 0 {
            ty, known := obvious_form_type(e, form.items[positions[1]])
            if !known || ty != "Data" { return 0 }
        }
        return positions[1]
    }
    slot := projected_key_slot(e, body, nil, depth+1)
    if slot == 0 { return 0 }
    for param, i in fn.params {
        if param.ty == "Data" && result_symbol_maps_to_name(body.items[slot], param.name) { return positions[i] }
    }
    return 0
}
