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
    if decl, ok := find_proc_decl(e, lowering.result.name); ok && return_spec_is_non_owned_value(e, decl.returns) { return }
    for stmt in body[:len(body)-1] {
        if decl_head_name(stmt) != "defer" { continue }
        for ty, source_index in e.protocol_source_indices {
            source := &e.decls[source_index].source_decl
            if !reduction_contains_views(source.item_ty) { continue }
            receiver, reduced := reduction_item_receiver(e, source, result, bindings, body)
            if !reduced || receiver.kind != .Symbol { continue }
            owner := map_name(receiver.text)
            defer delete(owner)
            if actual, typed := lookup_local_type(e, owner); !typed || actual != ty { continue }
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

// Ask which collection supplied the returned storage. A buffer of views
// owns its slots, while each element can still point into the iterator.
Reduction_Projection :: enum { Result, Elements, First_Result }

reduction_item_receiver :: proc(
    e: ^Emitter, source: ^Source_Decl, call: CST_Form, bindings: []Binding, body: []CST_Form,
    projection := Reduction_Projection.Result, depth := 0,
) -> (CST_Form, bool) {
    if depth > 24 { return {}, false }
    if call.kind == .Symbol {
        name := map_name(call.text)
        defer delete(name)
        if body_may_mutate_name(body, name) { return {}, false }
        for i := len(bindings)-1; i >= 0; i -= 1 {
            binding := bindings[i]
            if !binding_declares_mapped_name(binding, name) { continue }
            for later in bindings[i+1:] {
                if form_may_mutate_name(later.value, name) { return {}, false }
            }
            if binding.is_destructure {
                if len(binding.pattern) != 2 || binding.pattern[0] != name { return {}, false }
                return reduction_item_receiver(e, source, binding.value, bindings[:i], body, .First_Result, depth+1)
            }
            if projection == .Elements {
                if ty, known := lookup_local_type(e, name); known && ty == source.params[0].ty {
                    return call, true
                }
            }
            return reduction_item_receiver(e, source, binding.value, bindings[:i], body, projection, depth+1)
        }
        // A forwarding procedure can have a polymorphic parameter. Its
        // actual argument is resolved in the caller's scope below.
        return call, projection == .Elements
    }
    if call.kind != .List || len(call.items) < 2 { return {}, false }
    head := decl_head_name(call)
    args := call.items[1:]
    if head == "let" && len(args) == 2 {
        local, _, ok := parse_let_bindings(args[0])
        defer delete(local)
        if !ok { return {}, false }
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for b in local { bind_obvious_binding_types(e, b) }
        receiver, known := reduction_item_receiver(e, source, args[1], local[:], args[1:], projection, depth+1)
        if !known { return {}, false }
        name := map_name(receiver.text)
        defer delete(name)
        for b in local { if binding_declares_mapped_name(b, name) { return {}, false } }
        return reduction_item_receiver(e, source, receiver, bindings, body, .Elements, depth+1)
    }
    if head == "return" && len(args) == 1 {
        return reduction_item_receiver(e, source, args[0], bindings, body, projection, depth+1)
    }
    if projection != .First_Result {
        switch head {
        case "slice", "odin-slice", "__kvist_slice", "string":
            return reduction_item_receiver(e, source, args[0], bindings, body, projection, depth+1)
        case "__kvist_index", "odin-get":
            if len(args) != 2 { return {}, false }
            return reduction_item_receiver(e, source, args[0], bindings, body, .Elements, depth+1)
        case "transduce":
            if len(args) != 4 || !reduction_callback_borrows(e, args[1], 2, 1, true) ||
               !transform_passes_borrow(e, args[0]) { return {}, false }
            return reduction_item_receiver(e, source, args[3], bindings, body, .Elements, depth+1)
        case "into":
            if len(args) != 3 || !transform_passes_borrow(e, args[1]) { return {}, false }
            return reduction_item_receiver(e, source, args[2], bindings, body, .Elements, depth+1)
        }
    }
    if projection == .Elements && len(args) == 1 && result_symbol_maps_to_name(call.items[0], source.name) {
        return reduction_item_receiver(e, source, args[0], bindings, body, .Elements, depth+1)
    }
    if result_symbol_maps_to_name(call.items[0], source.protocol_operation) {
        if projection != .Result || len(args) != 3 || !reduction_callback_borrows(e, args[0], 2, 2) { return {}, false }
        return reduction_item_receiver(e, source, args[2], bindings, body, .Elements, depth+1)
    }
    if index := collection_borrow_input(e, source, call, projection); index > 0 {
        return reduction_item_receiver(e, source, call.items[index], bindings, body, .Elements, depth+1)
    }
    if projection == .First_Result { return {}, false }

    // Map the actual receiver through positional forwarding calls. An
    // unused argument of the same type must not obscure the chosen input.
    name, decl, found := resolve_proc_call_decl(e, head)
    defer delete(name)
    if !found || decl == nil || len(decl.body) != 1 || decl.owns_result ||
       len(args) != len(decl.params) || decl.returns.kind != .Single ||
       !reduction_view_type(decl.returns.single_ty) { return {}, false }
    receiver: CST_Form
    {
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for p in decl.params { bind_local_type(e, p.name, p.ty) }
        known: bool
        receiver, known = reduction_item_receiver(e, source, decl.body[0], nil, nil, projection, depth+1)
        if !known { return {}, false }
    }
    for param, i in decl.params {
        if result_symbol_maps_to_name(receiver, param.name) {
            return reduction_item_receiver(e, source, args[i], bindings, body, .Elements, depth+1)
        }
    }
    return {}, false
}

reduction_view_type :: proc(ty: string) -> bool {
    return ty == "string" || type_text_is_slice(ty)
}

// Fixed arrays are copied by value. Only their descriptors can borrow.
reduction_contains_views :: proc(ty: string) -> bool {
    item := ty
    for type_text_is_fixed_array(item) {
        inner, valid := collection_element_type(item)
        if !valid { return false }
        item = inner
    }
    return reduction_view_type(item)
}

// The item is last for reducers as well as indexed callbacks. Only the
// first result of a keep callback carries storage. Its flag can freely
// inspect the input, as can a reducer's early-termination condition.
reduction_callback_borrows :: proc(
    e: ^Emitter, callback: CST_Form, arity, outputs: int, reduced := false, flatten := false,
) -> bool {
    fn: Proc_Literal
    if callback.kind == .Symbol {
        name, decl, ok := resolve_proc_call_decl(e, callback.text)
        defer delete(name)
        if !ok || decl == nil { return false }
        fn = {params = decl.params, returns = decl.returns, body = decl.body}
    } else {
        ok: bool
        fn, _, ok = parse_proc_literal_form(callback)
        if !ok { return false }
    }
    if len(fn.params) != arity { return false }
    ty := fn.returns.single_ty
    if outputs == 2 {
        if len(fn.returns.named) != 2 || fn.returns.named[1].ty != "bool" { return false }
        ty = fn.returns.named[0].ty
    }
    if flatten {
        // A slice of descriptors owns only its slots. Flattening it
        // copies the descriptors, so their backing is not proven to
        // depend on the slot allocation. Fixed arrays are values.
        input := fn.params[0].ty
        if inner, array := collection_element_type(input); type_text_is_slice(input) &&
           array && !type_text_is_plain_value(e, inner) && ty == input { return false }
        item, array := collection_element_type(ty)
        if !array || type_text_is_dynamic_array(ty) || !reduction_contains_views(item) { return false }
    } else if !reduction_contains_views(ty) { return false }
    query := Result_Dependency_Query{
        states = make(map[Result_Dependency_Key]Result_Dependency_State),
        projected = true,
        reduced = reduced && callback.kind == .List,
    }
    defer delete(query.states)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in fn.params { bind_local_type(e, p.name, p.ty) }
    dependent := result_dependency_body(e, fn.body[:], []string{fn.params[arity-1].name},
                                        ty, 0, outputs, &query, 0)
    return dependent && !query.uncertain
}

transform_passes_borrow :: proc(e: ^Emitter, form: CST_Form) -> bool {
    // Reuse the transform parser without consuming code generation names.
    counter := e.temp_counter
    defer e.temp_counter = counter
    steps, _, valid := parse_transform_steps(e, form)
    defer delete(steps)
    if !valid { return false }
    for step in steps {
        switch step.kind {
        case .Map, .Keep, .Map_Indexed, .Keep_Indexed:
            indexed := step.kind == .Map_Indexed || step.kind == .Keep_Indexed
            keep := step.kind == .Keep || step.kind == .Keep_Indexed
            if !reduction_callback_borrows(e, step.callback, 2 if indexed else 1, 2 if keep else 1) { return false }
        case .Filter, .Remove, .Take, .Take_While, .Drop, .Drop_While, .Distinct, .Distinct_By:
            // Selecting or skipping items preserves their backing storage.
        case .Mapcat:
            if !reduction_callback_borrows(e, step.callback, 1, 1, flatten = true) { return false }
        }
    }
    return true
}

// A protocol may use the same names as the installed library. Only
// operations resolved inside that library have the shallow item contract.
reduction_collection_operation :: proc(e: ^Emitter, name: string) -> string {
    if !strings.contains(name, "__") { return "" }
    if _, shadowed := lookup_local_type(e, name); shadowed { return "" }
    idx, ok := e.decl_indices[name]
    if !ok { return "" }
    path := e.decls[idx].source_path
    shipped, installed := resolve_kvist_source_package_from_installed(path, "coll")
    defer delete(shipped)
    dir, _, known := source_package_dir(path)
    defer delete(dir)
    if !installed || !known || !paths_refer_to_same_file(dir, shipped) { return "" }
    return extension_display_name(name)
}

// Compare the resolved package of the adapter operation. A user function
// named map or filter must never acquire collection semantics by spelling.
collection_borrow_input :: proc(
    e: ^Emitter, source: ^Source_Decl, call: CST_Form, projection: Reduction_Projection,
) -> int {
    name := map_name(decl_head_name(call))
    defer delete(name)
    prefix := strings.trim_suffix(source.protocol_operation, "reduce_step")
    if !strings.has_suffix(prefix, "__") || !strings.has_prefix(name, prefix) { return 0 }
    short := reduction_collection_operation(e, name)
    if short == "" { return 0 }
    n := len(call.items)-1
    if projection == .First_Result { return 2 if short == "find" && n == 2 else 0 }
    switch short {
    case "reduce_full":
        if projection == .Result && n == 3 && reduction_callback_borrows(e, call.items[1], 2, 1) { return 3 }
    case "nth": return 1 if n == 2 && projection == .Result else 0
    case "filter", "remove", "into_impl": return 2 if n == 2 else 0
    case "distinct_impl", "first_item": return 1 if n == 1 else 0
    case "map", "collect", "keep", "map_indexed", "keep_indexed":
        indexed := short == "map_indexed" || short == "keep_indexed"
        keep := short == "keep" || short == "keep_indexed"
        if n == 2 && reduction_callback_borrows(e, call.items[1], 2 if indexed else 1, 2 if keep else 1) { return 2 }
    }
    return 0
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

// A fresh dynamic array of string or slice descriptors owns its slots.
// Shallow delete leaves the referenced bytes alone. Require every use
// to pass only the item onward. Custom cleanup, aliasing, mutation, capture
// and taking a slot address still need the ordinary escape check.
deferred_buffer_only_yields_items :: proc(
    e: ^Emitter, bindings: []Binding, index: int, body: []CST_Form,
) -> bool {
    binding := bindings[index]
    if !binding.deferred_delete || binding.defer_with_cleanup || binding.is_destructure ||
       binding.name == "" || binding.value.kind != .List { return false }
    head := map_name(decl_head_name(binding.value))
    defer delete(head)
    if head != "into" || len(binding.value.items) != 4 {
        switch reduction_collection_operation(e, head) {
        case "map", "collect", "filter", "keep", "keep_indexed", "map_indexed", "remove", "distinct_impl", "into_impl":
        case: return false
        }
    }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for b in bindings[:index+1] { bind_obvious_binding_types(e, b) }
    ty, known := lookup_local_type(e, binding.name)
    item, array := dynamic_array_element_type(ty)
    if !known || !array || !reduction_view_type(item) { return false }
    for b in bindings[index+1:] {
        if !buffer_only_yields_items(e, b.value, binding.name) { return false }
        bind_obvious_binding_types(e, b)
    }
    for form in body {
        if !buffer_only_yields_items(e, form, binding.name) { return false }
    }
    return true
}

buffer_only_yields_items :: proc(e: ^Emitter, form: CST_Form, name: string, depth := 0) -> bool {
    if depth > 12 { return false }
    if !result_dependency_name(form, []string{name}) { return true }
    if form.kind != .List || len(form.items) < 2 { return false }
    head := decl_head_name(form)
    if head == "return" && len(form.items) == 2 {
        return buffer_only_yields_items(e, form.items[1], name, depth+1)
    }
    selected := 0
    for arg, i in form.items[1:] {
        if !result_dependency_name(arg, []string{name}) { continue }
        if selected != 0 || !result_symbol_maps_to_name(arg, name) { return false }
        selected = i+1
    }
    if selected == 0 { return false }
    if (head == "__kvist_index" || head == "odin-get") && len(form.items) == 3 { return selected == 1 }
    mapped := map_name(head)
    defer delete(mapped)
    switch reduction_collection_operation(e, mapped) {
    case "nth", "first_item": return selected == 1
    case "map", "collect", "filter", "keep", "keep_indexed", "map_indexed", "remove", "find":
        return selected == 2
    case "reduce_step", "reduce_full": return selected == 3
    }
    // A unary helper may be a generic reduction over the input. Recheck
    // its entire body so a capture of the array cannot hide in the step.
    if len(form.items) != 2 { return false }
    proc_name, decl, found := resolve_proc_call_decl(e, head)
    defer delete(proc_name)
    if !found || decl == nil || len(decl.params) != 1 || len(decl.body) != 1 ||
       decl.returns.kind != .Single || !reduction_view_type(decl.returns.single_ty) { return false }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    bind_local_type(e, decl.params[0].name, decl.params[0].ty)
    return buffer_only_yields_items(e, decl.body[0], decl.params[0].name, depth+1)
}
