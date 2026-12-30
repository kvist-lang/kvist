package kvist

// Only direct parameter and literal values prove a borrowed constructor.
// An empty set of inferred fields alone can also mean an unresolved call.
borrowed_result_constructor :: proc(form: CST_Form, record: ^Struct_Decl, fn: ^Proc_Decl) -> bool {
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].local_call || !result_symbol_maps_to_name(form.items[0], record.name) { return false }
    for field in record.fields {
        if field.has_default { return false }
    }
    for arg in form.items[1:] {
        if arg.kind == .Keyword || arg.kind == .String { continue }
        borrowed := false
        for param in fn.params {
            if param.ownership != .Owned && result_symbol_maps_to_name(arg, param.name) {
                borrowed = true
                break
            }
        }
        if !borrowed { return false }
    }
    return true
}

// Work on the expanded if/do forms so a group of independent attempts
// has the same exit checks as a sequence of top-level attempts.
result_exits_match :: proc(
    e: ^Emitter,
    form: CST_Form,
    fn: ^Proc_Decl,
    record: ^Struct_Decl,
    expected: []int,
    depth := 0,
) -> bool {
    if depth > 32 { return false }
    switch decl_head_name(form) {
    case "if":
        if len(form.items) != 4 || form_contains_explicit_return(form.items[1]) { return false }
        for branch in form.items[2:] {
            if !result_exits_match(e, branch, fn, record, expected, depth+1) { return false }
        }
        return true
    case "zero":
        return len(form.items) == 1
    case "do", "block":
        for item in form.items[1:] {
            if !result_exits_match(e, item, fn, record, expected, depth+1) { return false }
        }
        return true
    case "return":
        return len(expected) == 0 && len(form.items) == 2 &&
               borrowed_result_constructor(form.items[1], record, fn)
    case "let":
        return len(expected) > 0 && guarded_result_fields_match(e, form, record, expected)
    }
    return false
}

// A guarded return transfers one intact result of a named call. Its local
// scope ends before the fallback. Cleanup after the guard runs only on the
// miss, so folding those uses into the hit would lose the transfer.
guarded_result_fields_match :: proc(
    e: ^Emitter,
    form: CST_Form,
    record: ^Struct_Decl,
    expected: []int,
) -> bool {
    if len(form.items) < 3 { return false }
    bindings, _, parsed := parse_let_bindings(form.items[1])
    defer delete(bindings)
    if !parsed || len(bindings) != 1 { return false }
    binding := bindings[0]
    call := binding.value
    count := len(binding.pattern)
    if count < 2 || (!binding.is_destructure && !binding.is_result_binding) ||
       binding.deferred_delete || binding.err_deferred_delete || binding.defer_with_cleanup ||
       call.kind != .List || len(call.items) == 0 || call.items[0].kind != .Symbol ||
       form_contains_explicit_return(call) { return false }
    producer, found := named_result_call_decl(e, call)
    if !found || len(producer.returns.named) != count { return false }

    // Keep the proof local. Before the return no alias, overwrite, defer,
    // projection or call may have observed the selected binding.
    guard := form.items[2]
    if decl_head_name(guard) != "if" || len(guard.items) != 4 ||
       decl_head_name(guard.items[3]) != "zero" || len(guard.items[3].items) != 1 { return false }
    // A computed condition can consume or mutate the row through an
    // address or alias. A sibling boolean needs no further evaluation.
    sibling := false
    for name, i in binding.pattern {
        if name != "" && name != "_" && producer.returns.named[i].ty == "bool" &&
           result_symbol_maps_to_name(guard.items[1], name) {
            sibling = true
            break
        }
    }
    if !sibling { return false }
    exit := guard.items[2]
    if decl_head_name(exit) != "return" || len(exit.items) != 2 { return false }
    for miss in form.items[3:] {
        if form_contains_explicit_return(miss) { return false }
    }
    for name, index in binding.pattern {
        if name == "" || name == "_" || !result_symbol_maps_to_name(exit.items[1], name) { continue }
        result, ok := proc_struct_return_at(e, producer, index, count)
        if !ok || result != record { return false }
        record_view_dependency(e, producer.name)
        leaves := infer_proc_native_result_leaves(e, producer, index, count)
        defer delete_struct_field_slice(&leaves)
        return result_fields_match_leaves(record, expected, leaves[:])
    }
    return false
}

result_fields_match_leaves :: proc(record: ^Struct_Decl, expected: []int, leaves: []Struct_Field) -> bool {
    if len(leaves) != len(expected) { return false }
    for i in expected {
        field := record.fields[i]
        matched := false
        for leaf in leaves {
            if field.name == leaf.name && field.ty == leaf.ty { matched = true; break }
        }
        if !matched { return false }
    }
    return true
}
