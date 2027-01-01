package kvist

import "core:fmt"

// A Reducible adapter can lend a slice of its own fixed array or a
// dynamic buffer it deletes on exit. Prove that origin at the adapter.
// A slice obtained from a receiver can legitimately outlive a call.
scratch_view :: proc(e: ^Emitter, form: CST_Form, storage: []string) -> bool {
    value := form
    if value.kind == .List {
        for owner in form_borrow_owner_args(value, e) {
            if scratch_view(e, owner, storage) { return true }
        }
        return false
    }
    if value.kind != .Symbol { return false }
    name := map_name(value.text)
    defer delete(name)
    return contains_text(storage, name)
}

scratch_offer :: proc(e: ^Emitter, form: CST_Form, step: string, storage: []string) -> bool {
    head := decl_head_name(form)
    if head == "fn" || head == "quote" || head == "quasiquote" { return false }
    if head == "let" && len(form.items) >= 3 {
        bindings, _, parsed := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if !parsed { return false }
        locals: [dynamic]string
        defer delete(locals)
        append(&locals, ..storage)
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for b in bindings {
            if scratch_offer(e, b.value, step, locals[:]) { return true }
            if binding_declares_mapped_name(b, step) { return false }
            ty, _ := obvious_binding_type(e, b)
            backed := type_text_is_fixed_array(ty) ||
                      (b.deferred_delete && type_text_is_dynamic_array(ty)) ||
                      scratch_view(e, b.value, locals[:])
            binding_names_remove(&locals, b.name)
            if backed && b.name != "" { append(&locals, b.name) }
            bind_obvious_binding_types(e, b)
        }
        for child in form.items[2:] {
            if scratch_offer(e, child, step, locals[:]) { return true }
        }
        return false
    }
    if len(form.items) == 3 && head != "" && result_symbol_maps_to_name(form.items[0], step) &&
       scratch_view(e, form.items[2], storage) { return true }
    for item in form.items {
        if scratch_offer(e, item, step, storage) { return true }
    }
    return false
}

scratch_reduction :: proc(e: ^Emitter, member: ^Operation_Member) -> bool {
    if member == nil || !type_text_is_slice(member.item) { return false }
    impl, found := find_proc_decl(e, member.name)
    if !found || len(impl.params) != 3 { return false }
    record_view_dependency(e, impl.name)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in impl.params { bind_local_type(e, extension_type_name(p.name), p.ty) }
    for form in impl.body {
        if scratch_offer(e, form, extension_type_name(impl.params[0].name), nil) { return true }
    }
    return false
}

// A forwarding helper can take a typed continuation, e.g. (take n emit s x).
// Keep its bindings separate from the receiving callback's lexical scope.
Scratch_Frame :: struct {
    params: []Param,
    args: []CST_Form,
    parent: ^Scratch_Frame,
}

scratch_actual :: proc(frame: ^Scratch_Frame, arg: CST_Form) -> CST_Form {
    if frame == nil || arg.kind != .Symbol { return arg }
    for p, i in frame.params {
        if i < len(frame.args) && type_text_is_proc(p.ty) && result_symbol_maps_to_name(arg, extension_type_name(p.name)) {
            return scratch_actual(frame.parent, frame.args[i])
        }
    }
    return arg
}

scratch_escape :: proc(place: CST_Form) -> Compile_Error {
    target := place.text if place.kind == .Symbol else "the result"
    return {message = fmt.tprintf("cannot save a borrowed reduction item in %s beyond the callback. Copy its elements with slice.clone or build an owned value", target), span = place.span}
}

scratch_diagnostic :: proc(e: ^Emitter, name: string, issue: Compile_Error) -> Compile_Error {
    err := issue
    if idx, found := e.proc_indices[name]; found && err.source_path == "" {
        err.source_path = e.decls[idx].source_path
        err.source_file = e.decls[idx].source_file
    }
    return err
}

scratch_depends :: proc(e: ^Emitter, form: CST_Form, names: []string, ty := "") -> bool {
    if !result_dependency_name(form, names) { return false }
    query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State), projected = true, reduced = true}
    defer delete(query.states)
    depends := result_dependency_expr(e, form, names, ty, 0, 1, &query, 0)
    return depends && !query.uncertain
}

scratch_stores :: proc(
    e: ^Emitter, frame: ^Scratch_Frame, form: CST_Form, names: []string, locals: []string,
    budget: ^int, depth: int,
) -> Compile_Error {
    if len(form.items) == 0 || depth > 40 || budget^ <= 0 { return {} }
    budget^ -= 1
    head := decl_head_name(form)
    if head == "quote" || head == "quasiquote" || head == "fn" { return {} }
    if head == "let" && len(form.items) >= 3 {
        bindings, _, parsed := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if !parsed { return {} }
        aliases, inner: [dynamic]string
        defer delete(aliases)
        defer delete(inner)
        append(&aliases, ..names)
        append(&inner, ..locals)
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for b in bindings {
            if err := scratch_stores(e, frame, b.value, aliases[:], inner[:], budget, depth+1); err.message != "" { return err }
            ty, _ := obvious_binding_type(e, b)
            aliases_item := scratch_depends(e, b.value, aliases[:], ty)
            binding_names_remove(&aliases, b.name)
            if aliases_item { append(&aliases, b.name) }
            if b.name != "" { append(&inner, b.name) }
            bind_obvious_binding_types(e, b)
        }
        for item in form.items[2:] {
            if err := scratch_stores(e, frame, item, aliases[:], inner[:], budget, depth+1); err.message != "" { return err }
            if assigned, ok := set_bang_assigned_name(item); ok && contains_text(inner[:], assigned) {
                borrowed := scratch_depends(e, item.items[2], aliases[:])
                binding_names_remove(&aliases, assigned)
                if borrowed { append(&aliases, assigned) }
            }
        }
        return {}
    }
    // In a transformed for body, a return exits the enclosing function.
    // Called helpers have their own frame and may return a view locally.
    if frame == nil && head == "return" {
        for value in form.items[1:] {
            if scratch_depends(e, value, names) { return scratch_escape(value) }
        }
    }
    if len(form.items) >= 3 && (head == "set!" || form_is_native_append(e, form)) {
        place := form.items[1]
        if decl_head_name(place) == "addr" && len(place.items) == 2 { place = place.items[1] }
        ty := ""
        if head == "set!" { ty, _ = obvious_form_type(e, place) }
        for value in form.items[2:] {
            if !scratch_depends(e, value, names, ty) { continue }
            if place.kind == .Symbol {
                name := map_name(place.text)
                defer delete(name)
                if contains_text(locals, name) { continue }
            }
            return scratch_escape(place)
        }
    }
    if head != "" && len(form.items) > 1 {
        call := scratch_actual(frame, form.items[0])
        args := form.items[1:]
        if call.kind == .Symbol {
            name := map_name(call.text)
            defer delete(name)
            if decl, found := find_proc_decl(e, name); found && len(decl.params) == len(args) {
                for arg, i in args {
                    if !scratch_depends(e, arg, names, decl.params[i].ty) { continue }
                    record_view_dependency(e, decl.name)
                    scope := Scratch_Frame{decl.params[:], args, frame}
                    err := scratch_check_proc(e, &scope, decl.body[:], i, budget, depth+1)
                    if err.message != "" { return scratch_diagnostic(e, name, err) }
                }
            }
        }
    }
    for item in form.items {
        if err := scratch_stores(e, frame, item, names, locals, budget, depth+1); err.message != "" { return err }
    }
    return {}
}

scratch_check_proc :: proc(
    e: ^Emitter, scope: ^Scratch_Frame, body: []CST_Form, index: int, budget: ^int, depth: int,
) -> Compile_Error {
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for param in scope.params { bind_local_type(e, extension_type_name(param.name), param.ty) }
    item := extension_type_name(scope.params[index].name)
    for stmt in body {
        if err := scratch_stores(e, scope, stmt, {item}, nil, budget, depth); err.message != "" { return err }
    }
    return {}
}

scratch_callback :: proc(
    e: ^Emitter, arg: CST_Form, check_result := false, reduced := false, selected: ^Proc_Decl = nil,
    input_index := -1,
) -> Compile_Error {
    fn: Proc_Literal
    if selected != nil {
        if selected.name != "" { record_view_dependency(e, selected.name) }
        fn = {params = selected.params, body = selected.body, returns = selected.returns}
    } else if arg.kind == .Symbol {
        name := map_name(arg.text)
        defer delete(name)
        decl, ok := find_proc_decl(e, name)
        if !ok { return {} }
        record_view_dependency(e, decl.name)
        fn = {params = decl.params, body = decl.body, returns = decl.returns}
    } else {
        valid: bool
        fn, _, valid = parse_proc_literal_form(arg)
        if !valid { return {} }
    }
    index := input_index if input_index >= 0 else len(fn.params)-1
    if index < 0 || index >= len(fn.params) { return {} }
    frame := Scratch_Frame{params = fn.params[:]}
    budget := 1024
    if issue := scratch_check_proc(e, &frame, fn.body[:], index, &budget, 0); issue.message != "" {
        if arg.kind != .Symbol { return issue }
        if selected != nil { return scratch_diagnostic(e, selected.name, issue) }
        name := map_name(arg.text)
        defer delete(name)
        return scratch_diagnostic(e, name, issue)
    }
    if check_result && reduction_callback_borrows(e, arg, len(fn.params), 2 if fn.returns.kind == .Named else 1,
                                                  reduced, selected = selected, input_index = index) {
        return scratch_escape(arg)
    }
    return {}
}

// A group can retain a view even though it owns both containers. A
// concrete leaf or a declaration with multiple receivers needs the item
// bound by this particular requirement before specialization erases it.
scratch_group_receiver :: proc(callee: ^Proc_Decl, req: Mapping_Requirement, item_ty: string) -> int {
    if callee.returns.kind != .Single { return -1 }
    element, grouped := collection_group_item(callee.returns.single_ty)
    if !grouped { return -1 }
    for item in callee.protocol_items {
        if item.operation == req.operation && extension_type_name(callee.params[item.index].ty) == req.receiver &&
           (element == item_ty || (item.name != "" && element == item.name)) { return item.index }
    }
    return -1
}

// Each prefix is also a contract. Check the last callback for stores
// even when its result is discarded. Its input still borrows the item
// only if every preceding callback passed that particular input on.
scratch_callback_path :: proc(e: ^Emitter, fact: Collection_Contract, args: []CST_Form) -> Compile_Error {
    for step, i in fact.path {
        arg := args[step.callback]
        selected := collection_callback_member(e, fact, args, step)
        if i == len(fact.path)-1 {
            return scratch_callback(e, arg, fact.result != .None, selected = selected, input_index = step.input)
        }
        if !reduction_callback_borrows(e, arg, step.arity, step.outputs, selected = selected, input_index = step.input) { break }
    }
    return {}
}

scratch_mapping :: proc(e: ^Emitter, callee: ^Proc_Decl, form: CST_Form) -> Compile_Error {
    if e.core_reducible == nil { return {} }
    args := form.items[1:]
    contracts: []Collection_Contract
    for req in callee.mapping_requirements {
        if req.operation != e.core_reducible.name { continue }
        ty, known := extension_actual_type(e, callee, args, req.receiver)
        if !known { continue }
        member := transform_reduction_member(e, ty)
        if member == nil || !type_text_is_slice(member.item) { continue }
        scratch := scratch_reduction(e, member)
        _, cursor := e.protocol_source_indices[ty]
        if !scratch && !cursor { continue }
        if contracts == nil { contracts = collection_contracts(e, callee, include_intermediate = true) }
        for fact in contracts {
            if fact.operation != req.operation || fact.receiver < 0 ||
               extension_type_name(callee.params[fact.receiver].ty) != req.receiver { continue }
            // Cursors can also overwrite the view on the next pull.
            if fact.result == .Grouped { return scratch_escape(args[fact.receiver]) }
            if !scratch { continue }
            if len(fact.path) > 0 {
                if err := scratch_callback_path(e, fact, args); err.message != "" { return err }
            } else if fact.result == .Item || fact.result == .Optional_Item || fact.result == .Buffer {
                return scratch_escape(form)
            }
        }
        if slot := scratch_group_receiver(callee, req, member.item); slot >= 0 { return scratch_escape(args[slot]) }
        if !scratch { continue }
        // Forwarded operations and generated pipeline feeds can use a
        // concrete item type instead of a protocol item variable.
        for p, i in callee.params {
            if !type_text_is_proc(p.ty) { continue }
            if req.callback_index != i {
                inputs, ok := proc_type_param_types(p.ty)
                defer delete_string_slice(&inputs)
                if !ok || len(inputs) == 0 || extension_type_name(inputs[len(inputs)-1]) != member.item { continue }
            }
            if err := scratch_callback(e, args[i]); err.message != "" { return err }
        }
    }
    return {}
}

// A selector preserves the original view. Once a mapping copies its
// elements into an independent value the rest of the pipeline is free
// to keep that value. Inspect callback side effects before that boundary.
scratch_transform_error :: proc(
    e: ^Emitter, member: ^Operation_Member, steps: []Transform_Step, sink: Reduction_Consumer, transform: CST_Form,
) -> Compile_Error {
    if !scratch_reduction(e, member) { return {} }
    return borrowed_transform_error(e, steps, sink, transform, member.item)
}

borrowed_transform_error :: proc(
    e: ^Emitter, steps: []Transform_Step, sink: Reduction_Consumer, transform: CST_Form, item: string,
) -> Compile_Error {
    passes, issue := transform_borrow_chain(e, steps, item, check_stores = true)
    if !passes { return issue }
    if sink.kind != .Fold { return scratch_escape(transform) }
    return scratch_callback(e, sink.reducer, true, true)
}
