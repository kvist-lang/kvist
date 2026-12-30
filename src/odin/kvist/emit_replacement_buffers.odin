package kvist

import "core:strings"

// A freshly allocated descriptor can move into a replacement group when
// its only preceding uses fill it through native append. Do not follow
// aliases or allow a second owner, cleanup, capture or later use.
replacement_buffer_fill :: proc(e: ^Emitter, form: CST_Form, name: string) -> bool {
    if !record_mentions(form, name) { return true }
    head := decl_head_name(form)
    if form_is_native_append(e, form) && len(form.items) >= 3 {
        target := form.items[1]
        if decl_head_name(target) != "mut" || len(target.items) != 2 ||
           !result_symbol_maps_to_name(target.items[1], name) { return false }
        for arg in form.items[2:] { if record_mentions(arg, name) { return false } }
        return true
    }
    switch head {
    case "let", "for", "if", "while":
        if len(form.items) < 3 || record_mentions(form.items[1], name) { return false }
        for item in form.items[2:] { if !replacement_buffer_fill(e, item, name) { return false } }
        return true
    case "do", "block":
        for item in form.items[1:] { if !replacement_buffer_fill(e, item, name) { return false } }
        return true
    case: return false
    }
}

// Require a direct write in the same let as the allocation. Bounds are
// evaluated before the group, so a local capacity is safe here.
replacement_moves_local :: proc(e: ^Emitter, decl: ^Proc_Decl, write: CST_Form, ty: string) -> bool {
    if !type_text_is_dynamic_array(ty) || len(write.items) != 3 || write.items[2].kind != .Symbol ||
       len(decl.body) == 0 { return false }
    scope := decl.body[len(decl.body)-1]
    if decl_head_name(scope) != "let" || len(scope.items) < 3 { return false }
    bindings, _, valid := parse_let_bindings(scope.items[1])
    defer delete(bindings)
    if !valid || len(bindings) == 0 { return false }
    binding := bindings[len(bindings)-1]
    name := binding.name
    if name == "" || !result_symbol_maps_to_name(write.items[2], name) || binding.is_destructure ||
       binding.deferred_delete || binding.err_deferred_delete || binding.defer_with_cleanup ||
       binding.or_modifier != "" || (binding.is_typed && binding.ty != ty) { return false }
    init := binding.value
    if decl_head_name(init) != "make" || init.items[0].local_call || len(init.items) < 2 ||
       len(init.items) > 4 { return false }
    made, _, ok := parse_type_text(init.items[1])
    defer delete(made)
    if !ok || made != ty { return false }
    for size in init.items[2:] {
        if size.kind != .Number && size.kind != .Symbol { return false }
    }
    moved := false
    for item in scope.items[2:] {
        if len(item.items) > 0 && &item.items[0] == &write.items[0] {
            moved = true
        } else if moved {
            if record_mentions(item, name) { return false }
        } else if !replacement_buffer_fill(e, item, name) { return false }
    }
    return moved
}

// A record passed by value still shares its buffer descriptors. Only
// permit uses that inspect a length or read an element of the field.
replacement_reads_field :: proc(form: CST_Form, name, field: string) -> bool {
    if !record_mentions(form, name) { return true }
    if form.kind == .Symbol {
        return !result_symbol_maps_to_name(form, name) &&
               !strings.has_prefix(form.text, "&") && !cleanup_arg_names_direct_field(form, name, field)
    }
    head := decl_head_name(form)
    if head == "fn" || head == "addr" || head == "mut" || head == "set!" || head == "delete" { return false }
    if len(form.items) == 3 {
        if head == "odin-call" && form.items[1].text == `"len"` &&
           cleanup_arg_names_direct_field(form.items[2], name, field) { return true }
        if head == "__kvist_index" && cleanup_arg_names_direct_field(form.items[1], name, field) &&
           !record_mentions(form.items[2], name) { return true }
    }
    for item in form.items { if !replacement_reads_field(item, name, field) { return false } }
    return true
}

replacement_reader :: proc(e: ^Emitter, form: CST_Form, index: int, field: string) -> bool {
    if form.items[0].local_call || first_keyword_arg_tail_start(form.items[1:]) >= 0 { return false }
    _, called, known := resolve_proc_call_decl(e, form.items[0].text)
    if !known || called == nil || len(called.body) == 0 || index >= len(called.params) { return false }
    param := called.params[index]
    if param.ownership == .Owned || strings.has_prefix(param.ty, "^") { return false }
    record_view_dependency(e, called.name)
    for item in called.body { if !replacement_reads_field(item, param.name, field) { return false } }
    return true
}
