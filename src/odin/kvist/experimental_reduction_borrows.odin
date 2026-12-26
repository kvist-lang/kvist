package kvist

import "core:fmt"

// A foreign call can populate a struct whose fields have no inferred
// allocation places. A definite deferred field cleanup still bounds the
// lifetime of values a reduction may return from that field.
ownership_ir_check_reduction_escape :: proc(
    lowering: ^Ownership_IR_Lowering, bindings: []Binding, body: []CST_Form, tail: bool,
) {
    e := lowering.emitter
    if len(body) < 2 || len(e.protocol_source_indices) == 0 { return }
    result := body[len(body)-1]
    if decl_head_name(result) == "return" && len(result.items) == 2 {
        result = result.items[1]
    } else if !tail { return }
    if result.kind == .Symbol {
        name := map_name(result.text)
        defer delete(name)
        if body_assigns_name(body, name) { return }
        for binding in bindings {
            if binding.name == name { result = binding.value }
        }
    }
    if result.kind != .List || len(result.items) < 2 { return }

    for stmt in body[:len(body)-1] {
        if decl_head_name(stmt) != "defer" { continue }
        for arg in result.items[1:] {
            if arg.kind != .Symbol { continue }
            owner := map_name(arg.text)
            defer delete(owner)
            ty, typed := lookup_local_type(e, owner)
            if !typed { continue }
            source_index, registered := e.protocol_source_indices[ty]
            if !registered || body_assigns_name(body, owner) { continue }
            source := &e.decls[source_index].source_decl
            if !reduction_can_return_item(e, source, result, owner) { continue }

            field, known := iterator_borrowed_field(e, source)
            if !known { continue }
            defer delete(field)
            if !form_definitely_cleans_parameter_field(stmt, owner, field, e) { continue }
            subject := fmt.aprintf("%s.%s", owner, field)
            if body_assigns_name(body, subject) { delete(subject); continue }
            append(&lowering.result.diagnostic_candidates, Ownership_IR_Diagnostic_Fact{
                kind = .Borrowed_Escape,
                certainty = .Conservative,
                subject = subject,
                span = result.span,
            })
            return
        }
    }
}

// Follow a direct operation or a generic consumer forwarding a parameter
// into it. Only the callback's first result can become the accumulator.
// An item used solely for a predicate or copied by an allocator is safe.
reduction_can_return_item :: proc(e: ^Emitter, source: ^Source_Decl, form: CST_Form, owner: string) -> bool {
    if source.item_ty != "string" && !type_text_is_slice(source.item_ty) { return false }
    call := form
    receiver := owner
    if _, decl, found := resolve_proc_call_decl(e, decl_head_name(form)); found && decl != nil {
        if len(decl.mapping_requirements) == 0 || len(decl.body) != 1 || decl.owns_result ||
           len(form.items) != len(decl.params)+1 || decl.returns.kind != .Single ||
           decl.returns.single_ty != source.item_ty { return false }
        call = decl.body[0]
        if decl_head_name(call) == "return" && len(call.items) == 2 { call = call.items[1] }
        receiver = ""
        for arg, i in form.items[1:] {
            if result_symbol_maps_to_name(arg, owner) { receiver = decl.params[i].name }
        }
        if receiver == "" { return false }
    }
    if len(call.items) != 4 || !result_symbol_maps_to_name(call.items[0], source.protocol_operation) ||
       !result_symbol_maps_to_name(call.items[3], receiver) ||
       decl_head_name(call.items[1]) != "fn" { return false }
    step, _, valid := parse_proc_literal_form(call.items[1])
    if !valid || len(step.params) != 2 || len(step.returns.named) != 2 ||
       step.returns.named[0].ty != source.item_ty || step.returns.named[1].ty != "bool" { return false }

    query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State)}
    defer delete(query.states)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in step.params { bind_local_type(e, p.name, p.ty) }
    return result_dependency_body(e, step.body[:], []string{step.params[1].name},
                                  source.item_ty, 0, 2, &query, 0) && !query.uncertain
}

// Relate a cursor's only non-scalar field to the borrowed receiver field.
// Without that uniqueness, dependence on the cursor would be insufficient
// to distinguish two independently cleaned buffers.
iterator_borrowed_field :: proc(e: ^Emitter, source: ^Source_Decl) -> (string, bool) {
    if len(source.params) != 1 || len(source.body) != 1 { return "", false }
    cursor, found := find_struct_decl(e, source.state_ty)
    init := source.body[0]
    if !found || init.kind != .List || len(init.items) != len(cursor.fields)+1 ||
       !result_symbol_maps_to_name(init.items[0], source.state_ty) { return "", false }
    index := -1
    for field, i in cursor.fields {
        if type_text_is_plain_value(e, field.ty) { continue }
        if index >= 0 { return "", false }
        index = i
    }
    if index < 0 { return "", false }
    arg := init.items[index+1]
    if decl_head_name(arg) == "string" && len(arg.items) == 2 { arg = arg.items[1] }
    root, fields, _, projected := field_path_place_parts(arg)
    defer delete(fields)
    if !projected || len(fields) != 1 || !result_symbol_maps_to_name(root, source.params[0].name) {
        return "", false
    }
    next, known := find_proc_decl(e, source.next_name)
    if !known { return "", false }
    query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State)}
    defer delete(query.states)
    if !result_dependency_proc(e, next, 0, 1, &query, 0) || query.uncertain { return "", false }
    return field_path_text(fields[:]), true
}
