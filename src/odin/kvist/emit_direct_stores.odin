package kvist

import "core:strings"

// Track formal slots until the caller's scope is restored. A callback
// can return either of two arguments and only one of them may expire.
Direct_Store_Name :: struct {
    name: string,
    inputs: u64,
}

Direct_Store :: struct {
    call: CST_Form,
    fn: ^Proc_Decl,
    dst: u64,
    part: Map_Part,
    names: []Direct_Store_Name,
    parent: ^Direct_Store,
}

direct_map_source :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, dst: int, part: Map_Part) -> int {
    inputs := direct_map_inputs(e, form, fn, dst, part, nil)
    if inputs == 0 { return 0 }
    args := selected_arguments(fn, form.items[1:])
    first := 0
    for arg, i in args.actuals {
        slot, found := call_parameter_index(args, i)
        if !found || inputs & (u64(1) << uint(slot)) == 0 { continue }
        if projected_source_origin(e, arg) != .None { return i+1 }
        if first == 0 { first = i+1 }
    }
    return first
}

direct_map_inputs :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, dst: int, part: Map_Part, parent: ^Direct_Store) -> u64 {
    if fn == nil || len(fn.mapping_requirements) != 0 || dst < 0 || dst >= len(fn.params) || len(fn.params) > 64 ||
       !type_text_is_pointer_to_map(fn.params[dst].ty) || len(form.items) == 0 || form.items[0].local_call { return 0 }
    dest := u64(1) << uint(dst)
    for prior := parent; prior != nil; prior = prior.parent {
        if prior.fn == fn && prior.dst == dest { return 0 }
    }
    record_view_dependency(e, fn.name)
    names := make([]Direct_Store_Name, len(fn.params))
    defer delete(names)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p, i in fn.params {
        names[i] = {strings.trim_prefix(p.name, "$"), u64(1) << uint(i)}
        bind_local_type(e, names[i].name, p.ty)
    }
    frame := Direct_Store{form, fn, dest, part, names, parent}
    return direct_store_body(e, frame, fn.body[:]) &~ dest
}

direct_store_name :: proc(frame: Direct_Store, name: string) -> u64 {
    for i := len(frame.names)-1; i >= 0; i -= 1 {
        if frame.names[i].name == name { return frame.names[i].inputs }
    }
    return 0
}

direct_store_symbol :: proc(frame: Direct_Store, form: CST_Form) -> u64 {
    if form.kind != .Symbol { return 0 }
    name := map_name(form.text)
    defer delete(name)
    return direct_store_name(frame, name)
}

// Query the particular result consumed by the write. A predicate or
// stop flag may inspect an input the stored result ignores.
direct_store_origin :: proc(e: ^Emitter, frame: Direct_Store, value: CST_Form, index, count: int) -> u64 {
    if value.kind == .Symbol { return direct_store_symbol(frame, value) }
    if value.kind != .List || len(value.items) < 2 { return 0 }
    inputs: u64
    if callback := direct_store_symbol(frame, value.items[0]); callback != 0 {
        positions, scratch := direct_call_arguments(e, frame.fn, frame.call.items[1:])
        defer delete(scratch)
        for position, slot in positions {
            if position == 0 || callback != u64(1) << uint(slot) || !type_text_is_proc(frame.fn.params[slot].ty) { continue }
            cb := frame.call.items[position]
            if cb.local_call { return 0 }
            args := value.items[1:]
            for arg, i in args {
                source := direct_store_origin(e, frame, arg, 0, 1)
                if source == 0 || source == frame.dst { continue }
                if reduction_callback_borrows(e, cb, len(args), count, input_index = i, output_index = index) ||
                   reduction_callback_borrows(e, cb, len(args), count, input_index = i, output_index = index, data_views = true) {
                    inputs |= source
                }
            }
        }
        return inputs
    }
    // Reading an existing destination entry does not retain the lookup key.
    table := value.items[1]
    if (decl_head_name(value) == "__kvist_index" || decl_head_name(value) == "odin-get") &&
       decl_head_name(table) == "deref" && len(table.items) == 2 && direct_store_symbol(frame, table.items[1]) == frame.dst { return 0 }
    for name in frame.names {
        if name.inputs == 0 || name.inputs == frame.dst || direct_store_name(frame, name.name) != name.inputs ||
           !result_dependency_name(value, []string{name.name}) { continue }
        query := Result_Dependency_Query{projected = true, data_views = true}
        defer delete(query.states)
        if result_dependency_expr(e, value, []string{name.name}, "", index, count, &query, 0) &&
           !query.uncertain { inputs |= name.inputs }
    }
    return inputs
}

direct_store_body :: proc(e: ^Emitter, frame: Direct_Store, body: []CST_Form) -> u64 {
    inputs: u64
    for form in body {
        if form.kind != .List || len(form.items) < 2 { continue }
        head := decl_head_name(form)
        switch head {
        case "quote", "quasiquote", "fn", "for", "type-case", "match": continue
        case "let":
            bindings, _, ok := parse_let_bindings(form.items[1])
            if !ok { continue }
            defer delete(bindings)
            inner := frame
            names: [dynamic]Direct_Store_Name
            defer delete(names)
            append(&names, ..frame.names)
            for b in bindings {
                inputs |= direct_store_body(e, inner, []CST_Form{b.value})
                locals := []string{b.name}
                if b.is_destructure || b.is_result_binding { locals = b.pattern[:] }
                reserve(&names, len(names)+len(locals))
                inner.names = names[:]
                for name, i in locals {
                    source := direct_store_origin(e, inner, b.value, i, len(locals))
                    append(&names, Direct_Store_Name{name, source})
                }
                inner.names = names[:]
            }
            inputs |= direct_store_body(e, inner, form.items[2:])
            continue
        case "set!", "mut!":
            place := form.items[1]
            indexed := decl_head_name(place) == "__kvist_index" || decl_head_name(place) == "odin-get"
            if indexed && len(place.items) == 3 && len(form.items) == 3 {
                table := place.items[1]
                if decl_head_name(table) == "deref" && len(table.items) == 2 &&
                   direct_store_symbol(frame, table.items[1]) == frame.dst {
                    stored := place.items[2] if frame.part == .Key else form.items[2]
                    inputs |= direct_store_origin(e, frame, stored, 0, 1)
                }
            }
            continue
        }
        for arg, i in form.items[1:] {
            if direct_store_symbol(frame, arg) != frame.dst { continue }
            target := call_argument(direct_arguments(e, form), i)
            if target.decl == nil { continue }
            call := forwarded_callbacks(e, frame.call, frame.fn, form)
            parent := frame
            nested := direct_map_inputs(e, call, target.decl, target.slot, frame.part, &parent)
            if nested == 0 { continue }
            args := selected_arguments(target.decl, form.items[1:])
            for actual, j in args.actuals {
                slot, found := call_parameter_index(args, j)
                if found && nested & (u64(1) << uint(slot)) != 0 {
                    inputs |= direct_store_origin(e, frame, actual, 0, 1)
                }
            }
        }
        inputs |= direct_store_body(e, frame, form.items[1:])
    }
    return inputs
}
