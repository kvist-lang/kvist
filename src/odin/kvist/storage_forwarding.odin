package kvist

// Follow a complete call in the wrapper's lexical scope. One argument
// must be exactly the original descriptor. Restrict the other arguments
// to values that cannot exit early or change storage during evaluation.
storage_forwarding_target :: proc(e: ^Emitter, arg: Call_Argument) -> (Call_Argument, bool) {
    fn := arg.decl
    if len(fn.body) != 1 || fn.params[arg.slot].mutable { return {}, false }
    call := fn.body[0]
    if decl_head_name(call) == "return" && len(call.items) == 2 { call = call.items[1] }
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = fn}}
    callee, known := result_path_callee(frame, call)
    if !known || call.try_operand { return {}, false }
    for param in fn.params {
        if extension_type_name(param.name) == callee.name { return {}, false }
    }
    for result in fn.returns.named {
        if result.name == callee.name { return {}, false }
    }
    args := call.items[1:]
    positions, fallback := direct_call_arguments(e, callee, args)
    defer delete(fallback)
    if len(positions) == 0 { return {}, false }
    param := fn.params[arg.slot]
    target: Call_Argument
    for pos, slot in positions {
        value := args[pos-1]
        if value.try_operand || len(value.items) != 0 { return {}, false }
        if !record_mentions(value, param.name) { continue }
        if target.decl != nil || !result_symbol_maps_to_name(value, param.name) { return {}, false }
        formal := callee.params[slot]
        if formal.mutable || native_array_type(e, formal.ty) != native_array_type(e, param.ty) { return {}, false }
        target = {decl = callee, actual = pos-1, slot = slot, site = value.span}
    }
    return target, target.decl != nil
}

// A forwarded fact refers to the original caller's slot and site. Guard
// spans stay in the declaration that owns the condition. A destructor
// prefix uses its own parameter names and cannot be replayed in a wrapper.
storage_forwarded_effect :: proc(e: ^Emitter, arg: Call_Argument) -> Call_Storage {
    unknown := Call_Storage{argument = arg}
    if e == nil || arg.decl == nil { return unknown }
    ty := native_array_type(e, arg.decl.params[arg.slot].ty)
    if !type_text_is_dynamic_array(ty) && !type_text_is_slice(ty) { return unknown }
    seen: map[^Proc_Decl]bool
    defer delete(seen)
    current := arg
    owned := false
    for {
        if seen[current.decl] { return unknown }
        record_view_dependency(e, current.decl.name)
        next, forwarded := storage_forwarding_target(e, current)
        if !forwarded { break }
        seen[current.decl] = true
        owned = owned || current.decl.params[current.slot].ownership == .Owned
        current = next
    }
    if current.decl == arg.decl { return unknown }
    fact := storage_direct_effect(e, current)
    if len(fact.before_delete) != 0 || (owned && fact.kind != .Delete && fact.kind != .Conditional_Delete) {
        return {argument = arg, kind = .Consume}
    }
    fact.argument = arg
    return fact
}
