package kvist

// Prove a path through a named return, independently of the producer's
// inferred consumption contract. Only a direct copy in the same result
// slot on every exit qualifies. A release before returning the descriptor
// would invalidate the proof, as would a second result carrying it.
record_copy_exit :: proc(form: CST_Form, param: string, slot, count: int) -> bool {
    if decl_head_name(form) == "if" && len(form.items) == 4 {
        return record_copy_condition(form.items[1], param) &&
               record_copy_exit(form.items[2], param, slot, count) &&
               record_copy_exit(form.items[3], param, slot, count)
    }
    if decl_head_name(form) != "return" || len(form.items) != count+1 { return false }
    for result, i in form.items[1:] {
        if i == slot {
            if !result_symbol_maps_to_name(result, param) { return false }
        } else if len(result.items) > 0 || result.try_operand || record_mentions(result, param) { return false }
    }
    return true
}

record_copy_condition :: proc(form: CST_Form, param: string) -> bool {
    if record_mentions(form, param) || form.try_operand { return false }
    if form.kind == .Symbol { return true }
    switch decl_head_name(form) {
    case "=", "!=", "not", "<", ">", "<=", ">=":
        for arg in form.items[1:] { if len(arg.items) != 0 { return false } }
        return true
    }
    return false
}

record_copy_returns :: proc(decl: ^Proc_Decl, param: string, slot: int) -> bool {
    count := len(decl.returns.named)
    for stmt, i in decl.body {
        if i == len(decl.body)-1 { return record_copy_exit(stmt, param, slot, count) }
        // when expands to an if with a zero-valued fallthrough.
        if decl_head_name(stmt) != "if" || len(stmt.items) != 4 ||
           decl_head_name(stmt.items[3]) != "zero" || len(stmt.items[3].items) != 1 ||
           !record_copy_condition(stmt.items[1], param) ||
           !record_copy_exit(stmt.items[2], param, slot, count) { return false }
    }
    return false
}

// Even if a call never mentions the owner by name, another local may
// already point to the same allocation. Between lookup and last read
// admit only operations known not to invalidate any such descriptor.
record_read_interval :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if form.try_operand { return false }
    if form.kind != .List { return len(form.items) == 0 }
    if len(form.items) == 0 || form.items[0].local_call { return false }
    head := decl_head_name(form)
    switch head {
    case "if", "return", "do", "zero", "__kvist_index", "not", "and", "or",
         "+", "-", "*", "/", "%", "=", "!=", "<", ">", "<=", ">=":
    case:
        if !native_result_is_measurement(e, form) {
            name := map_name(head)
            defer delete(name)
            if _, known := find_struct_decl(e, name); !known { return false }
        }
    }
    for item in form.items[1:] {
        if !record_read_interval(e, item) { return false }
    }
    return true
}

returned_record_use :: proc(reader: ^Parameter_Buffer_Reader, form: CST_Form, source: string) -> bool {
    if !parameter_buffer_reads(reader, form) { return false }
    return !reader.observed || (!record_mentions(form, source) && record_read_interval(reader.e, form))
}

// Return the actual index, excluding the head but including keyword labels.
// The proof belongs to this particular let, never to every use of lookup.
// A second owner use before the last read could invalidate the alias.
returned_record_read :: proc(
    e: ^Emitter, bindings: []Binding, index: int, body: []CST_Form, owner := "",
) -> int {
    b := bindings[index]
    if e == nil || !b.is_destructure || b.is_data_destructure || len(b.pattern) < 2 ||
       b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup ||
       b.value.try_operand { return -1 }
    call := direct_arguments(e, b.value)
    decl := call.decl
    if decl == nil || decl.returns.kind != .Named || len(decl.returns.named) != len(b.pattern) { return -1 }
    slot := -1
    for result, i in decl.returns.named {
        if type_text_is_plain_value_scalar(result.ty) { continue }
        if slot >= 0 || result.ownership == .Owned { return -1 }
        slot = i
    }
    if slot < 0 || b.pattern[slot] == "" || b.pattern[slot] == "_" { return -1 }
    ty := decl.returns.named[slot].ty
    record, known := find_struct_decl(e, ty)
    if !known || type_text_has_managed_lifecycle(e, ty) { return -1 }
    record_view_dependency(e, decl.name)
    actual := -1
    for arg, i in call.actuals {
        p, mapped := call_parameter_index(call, i)
        if !mapped || decl.params[p].ty != ty || arg.kind != .Symbol { continue }
        if owner != "" && !result_symbol_maps_to_name(arg, owner) { continue }
        if !record_copy_returns(decl, decl.params[p].name, slot) { continue }
        if actual >= 0 { return -1 }
        actual = i
    }
    if actual < 0 { return -1 }
    source := map_name(call.actuals[actual].text)
    defer delete(source)
    alias := b.pattern[slot]
    if source == alias || binding_declares_mapped_name(b, source) { return -1 }
    // Another argument can release the same storage through a different
    // handle while this call is being evaluated. Require every argument
    // to be present so the check also covers calls with default parameters.
    supplied := 0
    for arg, i in call.actuals {
        if _, mapped := call_parameter_index(call, i); !mapped { continue }
        supplied += 1
        if i != actual && (record_mentions(arg, source) || !record_read_interval(e, arg)) { return -1 }
    }
    if supplied != len(decl.params) { return -1 }
    reader := Parameter_Buffer_Reader{
        e = e, record = record, param = Param{name = alias, ty = ty}, scalar_reads = true,
    }
    defer delete(reader.locals)
    for binding in bindings { binding_declared_names_append(binding, &reader.locals) }
    // Work backwards so explicit cleanup following the last read is fine.
    for i := len(body)-1; i >= 0; i -= 1 {
        if !returned_record_use(&reader, body[i], source) { return -1 }
    }
    for i := len(bindings)-1; i > index; i -= 1 {
        later := bindings[i]
        if binding_declares_mapped_name(later, alias) || later.defer_with_cleanup ||
           !returned_record_use(&reader, later.value, source) { return -1 }
    }
    return actual if reader.observed else -1
}
