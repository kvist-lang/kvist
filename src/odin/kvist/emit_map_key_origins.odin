package kvist

// Capacity expressions run before the loop. An arbitrary call here
// could replace the request or leave the function early.
map_key_capacity :: proc(e: ^Emitter, form: CST_Form, pair := true) -> bool {
    if form.kind == .Number { return true }
    if pair && decl_head_name(form) == "min" && len(form.items) == 3 {
        return native_call_is_unshadowed(e, form.items[0]) &&
               map_key_capacity(e, form.items[1], false) && map_key_capacity(e, form.items[2], false)
    }
    return native_result_is_measurement(e, form) && form.items[len(form.items)-1].kind == .Symbol
}

// A fresh table copies key descriptors. Prove where the descriptors
// come from, without treating the allocation of its buckets as evidence
// that all inputs may be released.
map_key_loop_source :: proc(e: ^Emitter, form: CST_Form) -> (CST_Form, bool) {
    if decl_head_name(form) != "let" || len(form.items) != 4 { return {}, false }
    bindings := form.items[1]
    if bindings.kind != .Vector || len(bindings.items) != 2 { return {}, false }
    out, allocation := bindings.items[0], bindings.items[1]
    if out.kind != .Symbol || !is_symbol(form.items[3], out.text) ||
       decl_head_name(allocation) != "make" || len(allocation.items) < 2 || len(allocation.items) > 3 ||
       !native_call_is_unshadowed(e, allocation.items[0]) || !type_text_is_map(allocation.items[1].text) ||
       (len(allocation.items) == 3 && !map_key_capacity(e, allocation.items[2])) { return {}, false }
    loop := form.items[2]
    if decl_head_name(loop) != "for" || len(loop.items) != 3 { return {}, false }
    iteration, write := loop.items[1], loop.items[2]
    if iteration.kind != .Vector || (len(iteration.items) != 2 && len(iteration.items) != 3) { return {}, false }
    key := iteration.items[0]
    source := iteration.items[len(iteration.items)-1]
    if key.kind != .Symbol || source.kind != .Symbol { return {}, false }
    out_name := map_name(out.text)
    defer delete(out_name)
    key_name := map_name(key.text)
    defer delete(key_name)
    if key_name == out_name || result_symbol_maps_to_name(source, out_name) { return {}, false }
    source_name := map_name(source.text)
    defer delete(source_name)
    source_ty, known := lookup_local_type(e, source_name)
    if !known { return {}, false }
    if len(iteration.items) == 2 {
        if !type_text_is_slice(source_ty) { return {}, false }
    } else {
        if !type_text_is_map(source_ty) { return {}, false }
        item := iteration.items[1]
        if item.kind != .Symbol || result_symbol_maps_to_name(item, key_name) ||
           result_symbol_maps_to_name(item, out_name) { return {}, false }
    }
    // The only extra binding allowed is a guarded map lookup. Neither
    // destructured name may replace the loop's key or the result table.
    if decl_head_name(write) == "let" && len(write.items) == 3 {
        pair, guard := write.items[1], write.items[2]
        if pair.kind != .Vector || len(pair.items) != 2 { return {}, false }
        slots, lookup := pair.items[0], pair.items[1]
        if slots.kind != .Vector || len(slots.items) != 2 || decl_head_name(lookup) != "odin-get" ||
           len(lookup.items) != 3 || lookup.items[1].kind != .Symbol || !is_symbol(lookup.items[2], key.text) { return {}, false }
        for slot in slots.items {
            if slot.kind != .Symbol || result_symbol_maps_to_name(slot, key_name) || result_symbol_maps_to_name(slot, out_name) { return {}, false }
        }
        if decl_head_name(guard) != "if" || len(guard.items) != 4 || !is_symbol(guard.items[1], slots.items[1].text) ||
           decl_head_name(guard.items[3]) != "zero" || len(guard.items[3].items) != 1 { return {}, false }
        write = guard.items[2]
    }
    if decl_head_name(write) != "set!" || len(write.items) != 3 { return {}, false }
    target, value := write.items[1], write.items[2]
    if decl_head_name(target) != "odin-get" || len(target.items) != 3 ||
       !is_symbol(target.items[1], out.text) || !is_symbol(target.items[2], key.text) { return {}, false }
    // Only the iterated value can be passed to a callback. In
    // particular, do not let a helper mutate the output table.
    if value.kind != .Symbol {
        if len(iteration.items) != 3 || value.kind != .List || len(value.items) != 2 ||
           value.items[0].kind != .Symbol || !is_symbol(value.items[1], iteration.items[1].text) ||
           is_symbol(value.items[0], "return") { return {}, false }
    }
    return source, true
}

direct_map_return :: proc(fn: ^Proc_Decl) -> bool {
    if fn == nil || len(fn.body) != 1 || fn.returns.kind != .Single ||
       !type_text_is_map(fn.returns.single_ty) { return false }
    for param in fn.params {
        if param.ownership == .Owned || param.has_default { return false }
    }
    return true
}

// Project a single-expression forwarding body onto the caller's argument.
// Every table in the chain must have a known key source. Reject cycles,
// alternate exits, local calls and any unrecognized mutation.
// Preserve the outer argument slot for tools and the original backing
// expression for escape checks when one projection feeds another.
map_key_call_source :: proc(
    e: ^Emitter, form: CST_Form, depth := 0, selected: ^Proc_Decl = nil,
) -> (source: CST_Form, slot: int, proven: bool) {
    if depth > 16 || form.kind != .List || len(form.items) < 2 || form.items[0].kind != .Symbol ||
       form.items[0].local_call { return {}, 0, false }
    args := form.items[1:]
    fn := selected
    if fn == nil { _, fn, _ = resolve_direct_source_call(e, form.items[0].text, args) }
    if !direct_map_return(fn) { return {}, 0, false }
    positions, fallback := direct_call_arguments(e, fn, args)
    defer delete(fallback)
    if len(positions) == 0 { return {}, 0, false }
    record_view_dependency(e, fn.name)
    body := fn.body[0]
    ok: bool
    {
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for param in fn.params {
            bind_local_type(e, param.name, param.ty)
        }
        if decl_head_name(body) == "let" {
            source, ok = map_key_loop_source(e, body)
        } else {
            source, _, ok = map_key_call_source(e, body, depth+1)
        }
    }
    if !ok { return {}, 0, false }
    for param, i in fn.params {
        if !result_symbol_maps_to_name(source, param.name) { continue }
        for other, j in positions {
            if j != i && form.items[other].kind != .Symbol { return {}, 0, false }
        }
        slot = positions[i]
        arg := form.items[slot]
        if arg.kind == .List {
            source, _, proven = map_key_call_source(e, arg, depth+1)
            return
        }
        return arg, slot, arg.kind == .Symbol
    }
    return {}, 0, false
}
