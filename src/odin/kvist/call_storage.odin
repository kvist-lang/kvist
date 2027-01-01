package kvist

import "core:fmt"
import "core:strings"

// Facts about a selected parameter, not instructions to emit a delete.
// In particular, consuming an argument need not destroy it. Unknown is
// never evidence that the caller can discard storage or keep a view.
Storage_Effect :: enum {Unknown, Read, Write_Elements, Consume, Delete, Conditional_Delete}

Call_Storage :: struct {
    argument: Call_Argument,
    field: string,
    kind: Storage_Effect,
    returns_argument: bool, // The result is the very same pointer. Its use matters too.
    guard: Parameter_Cleanup_Guard,
    before_delete: []CST_Form, // Borrowed prefix for a direct array destructor.
}

argument_storage :: proc(e: ^Emitter, arg: Call_Argument, field := "") -> (fact: Call_Storage) {
    fact = storage_direct_effect(e, arg, field)
    if field == "" && (fact.kind == .Unknown || fact.kind == .Consume || fact.kind == .Conditional_Delete) {
        forwarded := storage_forwarded_effect(e, arg)
        if forwarded.kind == .Delete || (fact.kind == .Unknown && forwarded.kind != .Unknown) {
            return forwarded
        }
    }
    return
}

storage_direct_effect :: proc(e: ^Emitter, arg: Call_Argument, field := "") -> (fact: Call_Storage) {
    fact.argument, fact.field = arg, field
    decl := arg.decl
    if decl == nil { return }
    param := decl.params[arg.slot]
    if field != "" {
        if param.ownership == .Owned {
            fact.kind = .Consume
        } else if procedure_may_clean_parameter_field(decl, arg.slot, field, e, witness = &fact.guard) {
            if procedure_definitely_cleans_parameter_field(decl, arg.slot, field, e) {
                fact.kind = .Delete
                fact.guard = {}
            } else {
                fact.kind = .Conditional_Delete
            }
        }
        return
    }
    if len(decl.body) == 0 || e == nil { return }
    ty := native_array_type(e, param.ty)
    if type_text_is_dynamic_array(ty) {
        if prefix, destroyed := array_cleanup_prefix(e, arg); destroyed {
            fact.kind = .Delete
            fact.before_delete = prefix
            return
        }
    }
    if param.ownership == .Owned {
        fact.kind = .Consume
    } else if strings.has_prefix(ty, "^") && type_text_is_plain_value_scalar(ty[1:]) {
        record_view_dependency(e, decl.name)
        proof := Result_Path_Proof{e = e}
        frame := Result_Path_Frame{proof = &proof, key = {decl = decl}}
        fact.kind = storage_body_effect(frame, decl.body[:], param.name, ty)
    } else if record, known := find_struct_decl(e, param.ty); known || type_text_is_map(ty) {
        if observes_parameter_buffers(e, decl, arg.slot, record) { fact.kind = .Read }
    } else if (type_text_is_dynamic_array(ty) || type_text_is_slice(ty)) && observes_parameter_buffers(e, decl, arg.slot, nil) {
        fact.kind = .Read
    } else if writes, returns_argument := parameter_element_effect(e, decl, param); writes {
        fact.kind = .Write_Elements
        fact.returns_argument = returns_argument
    }
    if (fact.kind == .Unknown || fact.kind == .Consume) &&
       (type_text_is_dynamic_array(ty) || type_text_is_slice(ty)) {
        visited: map[Buffer_Parameter]bool
        defer delete(visited)
        if storage_release_reachable(e, {decl, arg.slot}, &visited, &fact.guard) {
            fact.kind = .Conditional_Delete
        }
    }
    return
}

// A visible release anywhere in the call graph defeats a second cleanup.
// Only a definite delete can discharge the caller's obligation. Reuse the
// field cleanup index and keep the original guard in the callee's scope.
storage_release_reachable :: proc(
    e: ^Emitter, key: Buffer_Parameter, visited: ^map[Buffer_Parameter]bool, guard: ^Parameter_Cleanup_Guard,
) -> bool {
    if visited^[key] { return false }
    visited^[key] = true
    decl := key.decl
    record_view_dependency(e, decl.name)
    param := decl.params[key.slot]
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = decl}}
    for site in parameter_cleanup_sites(e, decl, key.slot) {
        form := site.form
        if form.items[0].local_call { continue }
        released := false
        if decl_head_name(form) == "delete" && len(form.items) == 2 &&
           result_symbol_maps_to_name(form.items[1], param.name) && procedure_uses_builtin_delete(e, decl) {
            released = true
        } else if fn, found := result_path_callee(frame, form); found {
            call := selected_arguments(fn, form.items[1:], e)
            for value, i in call.actuals {
                if !result_symbol_maps_to_name(value, param.name) { continue }
                slot, valid := call_parameter_index(call, i)
                if !valid || native_array_type(e, fn.params[slot].ty) != native_array_type(e, param.ty) { continue }
                if storage_release_reachable(e, {fn, slot}, visited, guard) { released = true; break }
            }
        }
        if released {
            query := Parameter_Field_Cleanup_Query{witness = guard}
            parameter_cleanup_witness(e, decl, site, &query)
            return true
        }
    }
    return false
}

// Raw Odin can name a descriptor inside the literal, bypassing every
// symbol-based use check. Include nested expressions and binding vectors.
storage_has_opaque_code :: proc(forms: []CST_Form) -> bool {
    for form in forms {
        if len(form.items) == 0 { continue }
        switch decl_head_name(form) {
        case "odin", "raw-odin": return true
        }
        if storage_has_opaque_code(form.items[:]) { return true }
    }
    return false
}

// Only plain elements need no private destructor. A write through a
// descriptor pointer must reach an entry, never the descriptor itself.
plain_storage_elements :: proc(ty: string) -> bool {
    if k, v, ok := map_type_parts(ty); ok {
        return type_text_is_plain_value_scalar(k) && type_text_is_plain_value_scalar(v)
    }
    if !type_text_is_slice(ty) && !type_text_is_dynamic_array(ty) { return false }
    elem, ok := collection_element_type(ty)
    return ok && type_text_is_plain_value_scalar(elem)
}

storage_descriptor :: proc(form: CST_Form, name: string, indirect: bool) -> bool {
    if !indirect { return result_symbol_maps_to_name(form, name) }
    if decl_head_name(form) == "deref" && len(form.items) == 2 {
        return result_symbol_maps_to_name(form.items[1], name)
    }
    if form.kind != .Symbol || !symbol_is_simple_deref_suffix(form.text) { return false }
    base := form
    base.text = strings.trim_suffix(base.text, "^")
    return result_symbol_maps_to_name(base, name)
}

storage_element_store :: proc(stmt: CST_Form, name: string, indirect: bool, record: ^Struct_Decl = nil) -> bool {
    if decl_head_name(stmt) != "set!" || len(stmt.items) != 3 || record_mentions(stmt.items[2], name) { return false }
    target := stmt.items[1]
    indexed := decl_head_name(target) == "__kvist_index"
    if indexed {
        if len(target.items) != 3 || record_mentions(target.items[2], name) { return false }
        target = target.items[1]
    }
    if record == nil { return indexed && storage_descriptor(target, name, indirect) }
    // A record may also update scalar metadata, but not replace a field
    // that owns storage. Follow a single direct projection only.
    for field in record.fields {
        if !cleanup_arg_names_direct_field(target, name, field.name) { continue }
        if !indexed { return type_text_is_plain_value_scalar(field.ty) }
        return plain_storage_elements(field.ty)
    }
    return false
}

// The caller may use the predicate's boolean, but it never receives the
// underlying storage. Inspect the selected parameter in the predicate.
storage_predicate :: proc(frame: Result_Path_Frame, test: CST_Form, name: string, indirect: bool) -> bool {
    if !record_mentions(test, name) { return true }
    pred := test
    if decl_head_name(pred) == "not" && len(pred.items) == 2 { pred = pred.items[1] }
    fn, ok := result_path_call(frame, pred)
    if !ok || fn.returns.single_ty != "bool" { return false }
    for arg, i in pred.items[1:] {
        if !record_mentions(arg, name) { continue }
        if !storage_descriptor(arg, name, indirect) || !type_text_is_map(fn.params[i].ty) ||
           !observes_parameter_buffers(frame.proof.e, fn, i, nil) { return false }
    }
    return true
}

parameter_element_effect :: proc(e: ^Emitter, decl: ^Proc_Decl, param: Param) -> (writes, returns_argument: bool) {
    indirect := strings.has_prefix(param.ty, "^")
    ty := native_array_type(e, param.ty)
    if indirect {
        base := strings.trim_prefix(ty, "^")
        if _, found := find_struct_decl(e, base); !found && !plain_storage_elements(base) { return }
    } else if !type_text_is_dynamic_array(ty) && !plain_storage_elements(ty) { return }
    record_view_dependency(e, decl.name)
    body := decl.body[:]
    if indirect && decl.returns.single_ty == param.ty {
        last := body[len(body)-1]
        if decl_head_name(last) == "return" && len(last.items) == 2 { last = last.items[1] }
        if !result_symbol_maps_to_name(last, param.name) { return false, false }
        returns_argument = true
        body = body[:len(body)-1]
    }
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = decl}}
    if returns_argument {
        for stmt in body { if result_form_contains_return(stmt) { return false, false } }
    }
    return storage_body_effect(frame, body, param.name, ty) == .Write_Elements, returns_argument
}

// Resolve names in the producer's lexical scope, not in the scope of
// the caller asking about its result. Do not speculate about overloads.
storage_reduction_step :: proc(
    frame: Result_Path_Frame, fn: ^Proc_Decl, call: CST_Form, positions: []int, seed: int,
) -> ^Proc_Decl {
    e := frame.proof.e
    contract := collection_contract(e, fn)
    if contract.result != .Fold || contract.seed != seed ||
       !collection_reduction_operation(operation_contract(e, contract.operation)) { return nil }
    record_view_dependency(e, fn.name)
    if !storage_forwards_fold(contract) { return nil }
    cb, xs := call.items[positions[contract.callback]], call.items[positions[contract.receiver]]
    if cb.kind != .Symbol || xs.kind != .Symbol { return nil }
    callback := map_name(cb.text)
    defer delete(callback)
    source := map_name(xs.text)
    defer delete(source)
    if _, local := result_path_lookup(frame, callback); local { return nil }
    if _, local := result_path_lookup(frame, source); local { return nil }
    ty := ""
    for p in frame.key.decl.params {
        if extension_type_name(p.name) == callback { return nil }
        if p.name == source { ty = p.ty }
    }
    if ty == "" { return nil }
    step, found := find_proc_decl(e, callback)
    if !found || len(step.params) != 2 { return nil }
    adapter, _ := mapping_implementation(e, contract.operation, ty, xs.span)
    if !storage_threads_accumulator(e, adapter) { return nil }
    return step
}

// A discarded alias is not an escape. If the result is used, callers must
// first account for the alias, even when the procedure only wrote entries.
storage_call_effect :: proc(frame: Result_Path_Frame, call: CST_Form, name, ty: string) -> Call_Storage {
    helper, found := result_path_callee(frame, call)
    if !found { return {} }
    args := call.items[1:]
    positions, fallback := direct_call_arguments(frame.proof.e, helper, args)
    defer delete(fallback)
    if len(positions) != len(helper.params) { return {} }
    selected := selected_arguments(helper, args, frame.proof.e)
    actual := -1
    for arg, i in args {
        if !record_mentions(arg, name) { continue }
        address, ok := native_cleanup_address(arg)
        if actual != -1 || !ok || !result_symbol_maps_to_name(make_symbol_form(address, arg.span), name) { return {} }
        actual = i
    }
    if actual < 0 { return {} }
    arg := call_argument(selected, actual)
    if arg.decl == nil { return {} }
    e := frame.proof.e
    if !strings.has_prefix(helper.params[arg.slot].ty, "^") {
        step := storage_reduction_step(frame, helper, call, positions, arg.slot)
        if step == nil || step.params[0].ty != fmt.tprintf("^%s", ty) { return {} }
        effect := argument_storage(e, {decl = step, slot = 0})
        if !effect.returns_argument { return {} }
        effect.argument = arg
        return effect
    }
    if helper.params[arg.slot].ty != fmt.tprintf("^%s", ty) { return {} }
    return argument_storage(e, arg)
}
