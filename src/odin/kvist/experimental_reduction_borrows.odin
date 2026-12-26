package kvist

import "core:fmt"
import "core:strings"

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
            if source.item_ty != "string" && !type_text_is_slice(source.item_ty) { continue }
            receiver, reduced := reduction_item_receiver(e, source, result)
            if !reduced || !result_symbol_maps_to_name(receiver, owner) { continue }
            field, known := iterator_borrowed_field(e, source, stmt, owner)
            if !known { continue }
            defer delete(field)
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

// Look through explicit returns and a single immutable result binding.
// More complex bodies need control-flow and mutation information.
reduction_forwarded_result :: proc(form: CST_Form) -> CST_Form {
    value := form
    for {
        if decl_head_name(value) == "return" && len(value.items) == 2 {
            value = value.items[1]
            continue
        }
        if decl_head_name(value) != "let" || len(value.items) != 3 { break }
        bindings, _, valid := parse_let_bindings(value.items[1])
        defer delete(bindings)
        if !valid || len(bindings) != 1 || bindings[0].is_destructure ||
           !result_symbol_maps_to_name(value.items[2], bindings[0].name) { break }
        value = bindings[0].value
    }
    return value
}

// Follow the returned value back to the reduction, then map the actual
// receiver through each forwarding call. An unused argument of the same
// type (or even the same value) must not obscure the selected parameter.
reduction_item_receiver :: proc(
    e: ^Emitter, source: ^Source_Decl, call: CST_Form, depth := 0,
) -> (CST_Form, bool) {
    if depth > 24 || call.kind != .List || len(call.items) < 2 { return {}, false }
    if !result_symbol_maps_to_name(call.items[0], source.protocol_operation) {
        name, decl, found := resolve_proc_call_decl(e, decl_head_name(call))
        defer delete(name)
        if !found || decl == nil || len(decl.body) != 1 || decl.owns_result ||
           len(call.items) != len(decl.params)+1 || decl.returns.kind != .Single ||
           decl.returns.single_ty != source.item_ty { return {}, false }
        inner := reduction_forwarded_result(decl.body[0])
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for p in decl.params { bind_local_type(e, p.name, p.ty) }
        receiver, reduced := reduction_item_receiver(e, source, inner, depth+1)
        if !reduced { return {}, false }
        for param, i in decl.params {
            if result_symbol_maps_to_name(receiver, param.name) {
                return call.items[i+1], true
            }
        }
        return {}, false
    }
    if len(call.items) != 4 || decl_head_name(call.items[1]) != "fn" { return {}, false }
    step, _, valid := parse_proc_literal_form(call.items[1])
    if !valid || len(step.params) != 2 || len(step.returns.named) != 2 ||
       step.returns.named[0].ty != source.item_ty || step.returns.named[1].ty != "bool" { return {}, false }

    query := Result_Dependency_Query{
        states = make(map[Result_Dependency_Key]Result_Dependency_State),
        projected = true,
    }
    defer delete(query.states)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in step.params { bind_local_type(e, p.name, p.ty) }
    dependent := result_dependency_body(e, step.body[:], []string{step.params[1].name},
                                        source.item_ty, 0, 2, &query, 0)
    return call.items[3], dependent && !query.uncertain
}

// A source can use named helpers for opening or pulling its cursor.
// Follow only calls that pass the original parameter through unchanged.
iterator_forwarded_body :: proc(e: ^Emitter, param: Param, body: []CST_Form) -> (Param, []CST_Form) {
    current, forms := param, body
    for depth := 0; depth < 24 && len(forms) == 1; depth += 1 {
        call := reduction_forwarded_result(forms[0])
        if call.kind != .List || len(call.items) != 2 ||
           !result_symbol_maps_to_name(call.items[1], current.name) { break }
        name, decl, found := resolve_proc_call_decl(e, decl_head_name(call))
        defer delete(name)
        if !found || decl == nil || len(decl.params) != 1 || decl.params[0].ty != current.ty { break }
        current, forms = decl.params[0], decl.body[:]
    }
    return current, forms
}

// Project the yielded result onto each reference field separately. Match
// that field to its constructor argument and a definite cleanup of the
// original receiver field. The done flag and slice bounds carry no storage.
iterator_borrowed_field :: proc(
    e: ^Emitter, source: ^Source_Decl, cleanup: CST_Form, owner: string,
) -> (string, bool) {
    if len(source.params) != 1 || len(source.body) != 1 { return "", false }
    receiver, opening := iterator_forwarded_body(e, source.params[0], source.body[:])
    if len(opening) != 1 { return "", false }
    init := reduction_forwarded_result(opening[0])
    if init.kind != .List || len(init.items) < 2 ||
       !result_symbol_maps_to_name(init.items[0], source.state_ty) { return "", false }
    next, known := find_proc_decl(e, source.next_name)
    if !known || len(next.params) != 1 || result_dependency_count(next) != 2 { return "", false }
    param, pull := iterator_forwarded_body(e, next.params[0], next.body[:])
    named := struct_args_use_named_fields(init.items[1:])
    for arg, i in init.items[1:] {
        if named && i%2 == 0 { continue }
        field, valid := ownership_ir_struct_field_for_call_arg(e, init, i+1)
        if !valid || type_text_is_plain_value(e, field.ty) { continue }
        value := arg
        // A native slice or a conversion from bytes to string still
        // points into the same input field, regardless of the bounds.
        for len(value.items) >= 2 {
            head := decl_head_name(value)
            if head != "string" && head != "slice" && head != "odin-slice" && head != "__kvist_slice" { break }
            value = value.items[1]
        }
        root, fields, _, projected := field_path_place_parts(value)
        defer delete_string_slice(&fields)
        if !projected || len(fields) != 1 || !result_symbol_maps_to_name(root, receiver.name) ||
           !form_definitely_cleans_parameter_field(cleanup, owner, fields[0], e) { continue }
        path := fmt.tprintf("%s.%s", param.name, field.name)
        if body_may_mutate_name(pull, path) || body_assigns_name(pull, param.name) { continue }
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        bind_local_type(e, param.name, param.ty)
        query := Result_Dependency_Query{
            states = make(map[Result_Dependency_Key]Result_Dependency_State),
            projected = true,
        }
        defer delete(query.states)
        if result_dependency_body(e, pull, []string{path}, source.item_ty, 0, 2, &query, 0) &&
           !query.uncertain { return strings.clone(fields[0]), true }
    }
    return "", false
}
