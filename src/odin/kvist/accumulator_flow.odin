package kvist

// A reduction can safely borrow an owner's address when the adapter only
// passes it to the selected step and returns the same address. Check the
// step's write effect separately. A matching signature alone says nothing
// about storing an address elsewhere or returning a replacement.
Accumulator_Flow :: struct {
    step: string,
    aliases: [dynamic]string,
}

accumulator_value :: proc(flow: ^Accumulator_Flow, form: CST_Form) -> bool {
    if form.kind != .Symbol { return false }
    name := map_name(form.text)
    defer delete(name)
    return contains_text(flow.aliases[:], name)
}

// Other expressions may compute items and conditions, but cannot mention
// the callback or accumulator, or exit with an unchecked value.
accumulator_unrelated :: proc(flow: ^Accumulator_Flow, form: CST_Form) -> bool {
    if form.kind == .Symbol {
        if record_mentions(form, flow.step) { return false }
        for alias in flow.aliases { if record_mentions(form, alias) { return false } }
        return true
    }
    switch decl_head_name(form) {
    case "return", "recur", "try", "or-return": return false
    }
    for item in form.items { if !accumulator_unrelated(flow, item) { return false } }
    return true
}

accumulator_body :: proc(flow: ^Accumulator_Flow, body: []CST_Form, tail: bool) -> bool {
    for form, i in body {
        if !accumulator_form(flow, form, tail && i == len(body)-1) { return false }
    }
    return !tail || len(body) > 0
}

accumulator_form :: proc(flow: ^Accumulator_Flow, form: CST_Form, tail: bool) -> bool {
    if form.kind != .List || len(form.items) == 0 || form.items[0].local_call {
        return accumulator_value(flow, form) if tail else accumulator_unrelated(flow, form)
    }
    head := decl_head_name(form)
    args := form.items[1:]
    switch head {
    case "return":
        return len(args) == 1 && accumulator_value(flow, args[0])
    case "while":
        // loop/recur has already lowered into assignments followed by
        // continue. Every exit from a returning loop must be explicit.
        if len(args) < 2 || !accumulator_unrelated(flow, args[0]) { return false }
        if tail && (args[0].kind != .Bool || args[0].text != "true" || record_mentions(form, "break")) { return false }
        return accumulator_body(flow, args[1:], false)
    case "do":
        return accumulator_body(flow, args, tail)
    case "if":
        return len(args) == 3 && accumulator_unrelated(flow, args[0]) &&
               accumulator_form(flow, args[1], tail) && accumulator_form(flow, args[2], tail)
    case "for":
        return !tail && len(args) >= 2 && accumulator_unrelated(flow, args[0]) &&
               accumulator_body(flow, args[1:], false)
    case "set!":
        if !tail && len(args) == 2 && accumulator_value(flow, args[0]) {
            return accumulator_value(flow, args[1])
        }
    case "let":
        if len(args) < 2 { return false }
        scope := len(flow.aliases)
        defer resize(&flow.aliases, scope)
        bindings, _, parsed := parse_let_bindings(args[0])
        defer delete(bindings)
        if !parsed { return false }
        for b in bindings {
            if b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup ||
               b.is_result_binding || b.is_data_destructure || b.or_modifier != "" ||
               binding_declares_mapped_name(b, flow.step) { return false }
            for alias in flow.aliases { if binding_declares_mapped_name(b, alias) { return false } }
            v := b.value
            if !b.is_destructure && accumulator_value(flow, v) {
                append(&flow.aliases, b.name)
            } else if b.is_destructure && len(b.pattern) == 2 &&
                      v.kind == .List && len(v.items) == 3 && result_symbol_maps_to_name(v.items[0], flow.step) {
                if !accumulator_value(flow, v.items[1]) || !accumulator_unrelated(flow, v.items[2]) { return false }
                append(&flow.aliases, b.pattern[0])
            } else if !accumulator_unrelated(flow, v) { return false }
        }
        return accumulator_body(flow, args[1:], tail)
    }
    return !tail && accumulator_unrelated(flow, form)
}

storage_threads_accumulator :: proc(e: ^Emitter, adapter: ^Proc_Decl, step := 0, seed := 1, depth := 0) -> bool {
    if adapter == nil || depth > 8 || step < 0 || seed < 0 ||
       step >= len(adapter.params) || seed >= len(adapter.params) { return false }
    record_view_dependency(e, adapter.name)
    if storage_has_opaque_code(adapter.body[:]) || adapter.params[seed].ownership == .Owned ||
       adapter.params[seed].mutable || !type_text_is_proc(adapter.params[step].ty) { return false }
    flow := Accumulator_Flow{step = extension_type_name(adapter.params[step].name)}
    defer delete(flow.aliases)
    append(&flow.aliases, extension_type_name(adapter.params[seed].name))
    if accumulator_body(&flow, adapter.body[:], true) { return true }

    // A thin adapter can delegate the proof to another driver. Follow the
    // actual parameter positions and forbid any additional use of either.
    if len(adapter.body) != 1 { return false }
    call := adapter.body[0]
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = adapter}}
    target, ok := result_path_callee(frame, call)
    if !ok { return false }
    positions, fallback := direct_call_arguments(e, target, call.items[1:])
    defer delete(fallback)
    callback, initial := -1, -1
    for pos, i in positions {
        arg := call.items[pos]
        if callback < 0 && result_symbol_maps_to_name(arg, flow.step) { callback = i }
        else if initial < 0 && accumulator_value(&flow, arg) { initial = i }
        else if !accumulator_unrelated(&flow, arg) { return false }
    }
    return storage_threads_accumulator(e, target, callback, initial, depth+1)
}

// The wrapper lifts an ordinary reducer into a stopping reducer. Its only
// effect must be to return the user's step result and a boolean.
storage_forwards_fold :: proc(contract: Collection_Contract) -> bool {
    fn := contract.decl
    if contract.arity != 2 || contract.outputs != 1 || len(fn.params) != 3 || len(fn.body) != 1 ||
       fn.params[contract.seed].ownership == .Owned || fn.params[contract.seed].mutable { return false }
    call := fn.body[0]
    if call.kind != .List || len(call.items) != 4 || call.items[0].local_call ||
       !result_symbol_maps_to_name(call.items[0], contract.operation) ||
       !result_symbol_maps_to_name(call.items[2], fn.params[contract.seed].name) ||
       !result_symbol_maps_to_name(call.items[3], fn.params[contract.receiver].name) { return false }
    step := extension_type_name(fn.params[contract.callback].name)
    wrapper, _, ok := parse_proc_literal_form(call.items[1])
    if !ok || len(wrapper.params) != 2 || len(wrapper.body) != 1 ||
       wrapper.params[0].name == step || wrapper.params[1].name == step ||
       wrapper.params[0].ownership == .Owned || wrapper.params[0].mutable { return false }
    result := wrapper.body[0]
    if decl_head_name(result) != "return" || len(result.items) != 3 || result.items[2].kind != .Bool { return false }
    invoke := result.items[1]
    return invoke.kind == .List && len(invoke.items) == 3 &&
           result_symbol_maps_to_name(invoke.items[0], step) &&
           result_symbol_maps_to_name(invoke.items[1], wrapper.params[0].name) &&
           result_symbol_maps_to_name(invoke.items[2], wrapper.params[1].name)
}
