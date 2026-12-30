package kvist

import "core:fmt"
import "core:strings"

// A named status result does not determine whether the record owns its
// fields. Even a failed attempt can return a newly allocated empty record.
// Use the shared return visitor to require the same contract on every exit.
Record_Result_Paths :: struct {
    record: ^Struct_Decl,
    fields: []int,
    exits: int,
    local_span: Span,
    local_name: string,
}

named_record_result_fields :: proc(
    e: ^Emitter, fn: ^Proc_Decl, record: ^Struct_Decl, slot: int,
    shadow: ^Ownership_IR_Shadow_Proc = nil,
) -> (fields: [dynamic]int, known, uncertain: bool) {
    if fn.returns.kind != .Named || len(fn.returns.named) != 2 ||
       fn.returns.named[1-slot].ty != "bool" { return fields, false, true }
    for field, i in record.fields {
        if type_text_is_plain_value_scalar(field.ty) { continue }
        // Nested resources may need a user destructor. A shallow delete
        // is sufficient only for buffers of plain elements.
        item, ok := collection_element_type(field.ty)
        if !ok || !type_text_is_plain_value_scalar(item) ||
           !(type_text_is_dynamic_array(field.ty) || type_text_is_slice(field.ty)) {
            delete(fields)
            return nil, false, true
        }
        append(&fields, i)
    }
    paths := Record_Result_Paths{record = record, fields = fields[:]}
    proof := Result_Path_Proof{e = e, record_paths = &paths}
    frame := Result_Path_Frame{proof = &proof, key = {decl = fn, result_index = slot}}
    if len(fields) == 0 || !result_path_body(frame, fn.body[:], true) || paths.exits == 0 {
        delete(fields)
        return nil, false, true
    }
    // Lowering already knows which exits transfer the local and which
    // still require cleanup. Only adopt that plan for the exact binding
    // whose uses were checked above, never for a same-named sibling.
    if shadow != nil && paths.local_name != "" {
        for &place in shadow.places {
            if place.span != paths.local_span { continue }
            for i in fields {
                if place.name == fmt.tprintf("%s.%s", paths.local_name, record.fields[i].name) {
                    place.aggregate_cleanup_unsupported = false
                }
            }
        }
    }
    return fields, true, false
}

// Accept only explicit tuple returns. Inspect the sibling too, since an
// expression there could invalidate the first result during evaluation.
record_result_exit :: proc(frame: Result_Path_Frame, form: CST_Form) -> bool {
    if decl_head_name(form) != "return" || len(form.items) != 3 { return false }
    paths := frame.proof.record_paths
    status := form.items[2-frame.key.result_index]
    if status.kind != .Bool && status.kind != .Symbol { return false }
    value := form.items[1+frame.key.result_index]
    if value.kind == .Symbol {
        name := map_name(value.text)
        defer delete(name)
        local, found := result_path_lookup(frame, name)
        if !found || local.cleanup || local.count != 1 || !record_local_intact(frame, form, local) { return false }
        value = local.value
    }
    if result_form_contains_return(value) { return false }
    factory, known := result_path_call(frame, value)
    if !known || factory.owned_result_fields_uncertain { return false }
    record, valid := proc_single_struct_return(frame.proof.e, factory)
    if !valid || record != paths.record { return false }
    record_view_dependency(frame.proof.e, factory.name)
    if !result_fields_match_leaves(record, paths.fields, factory.owned_result_leaf_fields[:]) { return false }
    paths.exits += 1
    return true
}

// A successful local must be the directly returned binding of the final
// let. An earlier branch can release it only when that branch terminates
// with a different result. The shared visitor checks that result separately.
record_local_intact :: proc(frame: Result_Path_Frame, exit: CST_Form, local: Result_Path_Local) -> bool {
    fn := frame.key.decl
    scope := fn.body[len(fn.body)-1]
    if decl_head_name(scope) != "let" || len(scope.items) < 3 { return false }
    body := scope.items[2:]
    last := body[len(body)-1]
    if decl_head_name(last) != "return" || &last.items[0] != &exit.items[0] { return false }
    bindings, _, parsed := parse_let_bindings(scope.items[1])
    defer delete(bindings)
    if !parsed { return false }
    seen := false
    for binding in bindings {
        if binding_declares_mapped_name(binding, local.name) {
            if seen || binding.name != local.name { return false }
            frame.proof.record_paths.local_span = binding.target_span
            frame.proof.record_paths.local_name = local.name
            seen = true
        } else if seen && (record_mentions(binding.value, local.name) || record_mentions(binding.cleanup, local.name)) {
            return false
        }
    }
    if !seen { return false }
    for item in body[:len(body)-1] {
        if !record_mentions(item, local.name) { continue }
        if decl_head_name(item) != "if" || len(item.items) != 4 ||
           decl_head_name(item.items[3]) != "zero" { return false }
        condition := item.items[1]
        if decl_head_name(condition) == "not" && len(condition.items) == 2 { condition = condition.items[1] }
        if record_mentions(condition, local.name) && !record_fill_preserves_fields(frame, condition, local.name) { return false }
        failure := item.items[2]
        if decl_head_name(failure) == "do" && len(failure.items) == 3 {
            release := failure.items[1]
            helper, found := result_path_call(frame, release)
            if !found || len(helper.params) != 1 || !result_symbol_maps_to_name(release.items[1], local.name) { return false }
            record_view_dependency(frame.proof.e, helper.name)
            paths := frame.proof.record_paths
            for i in paths.fields {
                if !procedure_definitely_cleans_parameter_field(helper, 0, paths.record.fields[i].name, frame.proof.e) { return false }
            }
            failure = failure.items[2]
        }
        if decl_head_name(failure) != "return" || record_mentions(failure, local.name) { return false }
    }
    return true
}

record_mentions :: proc(form: CST_Form, name: string) -> bool {
    if form.kind == .Symbol {
        root := proc_literal_capture_root(strings.trim_prefix(form.text, "&"))
        mapped := map_name(root)
        defer delete(mapped)
        return mapped == name
    }
    for item in form.items { if record_mentions(item, name) { return true } }
    return false
}

// Only stores of plain values to scalar metadata or indexed elements
// preserve the owning descriptors. Reject pointer forwarding, replacement,
// hidden aliases and opaque calls rather than treating them as writes.
record_fill_preserves_fields :: proc(frame: Result_Path_Frame, call: CST_Form, name: string) -> bool {
    helper, found := result_path_call(frame, call)
    if !found || len(helper.body) == 0 || helper.returns.single_ty != "bool" { return false }
    record := frame.proof.record_paths.record
    root := ""
    for arg, i in call.items[1:] {
        if !record_mentions(arg, name) { continue }
        if root != "" || decl_head_name(arg) != "addr" || len(arg.items) != 2 ||
           !result_symbol_maps_to_name(arg.items[1], name) ||
           helper.params[i].ty != fmt.tprintf("^%s", record.name) { return false }
        root = helper.params[i].name
    }
    if root == "" { return false }
    record_view_dependency(frame.proof.e, helper.name)
    for item in helper.body {
        if !record_mentions(item, root) { continue }
        if decl_head_name(item) != "set!" || len(item.items) != 3 || record_mentions(item.items[2], root) { return false }
        target := item.items[1]
        indexed := decl_head_name(target) == "__kvist_index"
        if indexed {
            if len(target.items) != 3 || record_mentions(target.items[2], root) { return false }
            target = target.items[1]
        }
        matched := false
        for field in record.fields {
            if !cleanup_arg_names_direct_field(target, root, field.name) { continue }
            matched = indexed == (type_text_is_dynamic_array(field.ty) || type_text_is_slice(field.ty))
            break
        }
        if !matched { return false }
    }
    return true
}

// A partial owner that is returned only on success needs edge cleanup,
// even when the producer has no callers in the current package.
enable_record_exit_cleanup :: proc(e: ^Emitter, fn: ^Proc_Decl, shadow: ^Ownership_IR_Shadow_Proc) {
    if e == nil || fn.returns.kind != .Named || len(fn.returns.named) != 2 || len(fn.body) == 0 ||
       decl_head_name(fn.body[len(fn.body)-1]) != "let" { return }
    for result, i in fn.returns.named {
        if result.ty != "bool" { continue }
        record, found := proc_struct_return_at(e, fn, 1-i, 2)
        if !found { continue }
        fields, _, _ := named_record_result_fields(e, fn, record, 1-i, shadow)
        delete(fields)
    }
}
