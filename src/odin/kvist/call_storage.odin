package kvist

import "core:fmt"
import "core:strings"

// Facts about a selected parameter, not instructions to emit a delete.
// In particular, consuming an argument need not destroy it. Unknown is
// never evidence that the caller can discard storage or keep a view.
Call_Storage :: struct {
    argument: Call_Argument,
    field: string,
    kind: enum {Unknown, Read, Write_Elements, Consume, Delete, Conditional_Delete},
    returns_argument: bool, // The result is the very same pointer. Its use matters too.
    guard: Parameter_Cleanup_Guard,
    before_delete: []CST_Form, // Borrowed prefix for a direct array destructor.
}

argument_storage :: proc(e: ^Emitter, arg: Call_Argument, field := "") -> (fact: Call_Storage) {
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
    if type_text_is_dynamic_array(param.ty) {
        if prefix, destroyed := array_cleanup_prefix(e, arg); destroyed {
            fact.kind = .Delete
            fact.before_delete = prefix
            return
        }
    }
    if param.ownership == .Owned {
        fact.kind = .Consume
    } else if record, known := find_struct_decl(e, param.ty); known || type_text_is_map(param.ty) {
        if observes_parameter_buffers(e, decl, arg.slot, record) { fact.kind = .Read }
    } else if parameter_only_seeds_transform(e, decl, param) {
        fact.kind = .Read
    } else if writes, returns_argument := parameter_element_effect(e, decl, param); writes {
        fact.kind = .Write_Elements
        fact.returns_argument = returns_argument
    }
    return
}

// A name such as close-selection need not consume its array. Only the
// destination operand has copy semantics. A callback or a second use of
// the parameter could still release it, so require a direct wrapper.
parameter_only_seeds_transform :: proc(e: ^Emitter, decl: ^Proc_Decl, param: Param) -> bool {
    if len(decl.body) != 1 || !type_text_is_dynamic_array(native_array_type(e, param.ty)) { return false }
    record_view_dependency(e, decl.name)
    call := decl.body[0]
    if decl_head_name(call) == "return" && len(call.items) == 2 { call = call.items[1] }
    return len(call.items) == 4 && decl_head_name(call) == "into" && !call.items[0].local_call &&
           result_symbol_maps_to_name(call.items[1], param.name) &&
           !record_mentions(call.items[2], param.name) && !record_mentions(call.items[3], param.name) &&
           !storage_has_opaque_code(call.items[2:])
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
           argument_storage(frame.proof.e, {decl = fn, slot = i}).kind != .Read { return false }
    }
    return true
}

parameter_element_effect :: proc(e: ^Emitter, decl: ^Proc_Decl, param: Param) -> (writes, returns_argument: bool) {
    indirect := strings.has_prefix(param.ty, "^")
    ty := strings.trim_prefix(param.ty, "^")
    record: ^Struct_Decl
    if !plain_storage_elements(ty) {
        if !indirect { return }
        record, _ = find_struct_decl(e, ty)
        if record == nil { return }
    }
    record_view_dependency(e, decl.name)
    body := decl.body[:]
    if storage_has_opaque_code(body) { return false, false }
    if indirect && decl.returns.single_ty == param.ty {
        last := body[len(body)-1]
        if decl_head_name(last) == "return" && len(last.items) == 2 { last = last.items[1] }
        if !result_symbol_maps_to_name(last, param.name) { return false, false }
        returns_argument = true
        body = body[:len(body)-1]
    }
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = decl}}
    for stmt in body {
        if returns_argument && result_form_contains_return(stmt) { return false, false }
        if !record_mentions(stmt, param.name) { continue }
        if decl_head_name(stmt) == "if" && len(stmt.items) == 4 {
            if !storage_predicate(frame, stmt.items[1], param.name, indirect) { return false, false }
            for branch in stmt.items[2:] {
                if !record_mentions(branch, param.name) { continue }
                if !storage_element_store(branch, param.name, indirect, record) { return false, false }
                writes = true
            }
        } else {
            if !storage_element_store(stmt, param.name, indirect, record) { return false, false }
            writes = true
        }
    }
    return
}

// Traversal and callback are separate obligations. The installed slice
// and cursor drivers only thread the accumulator through the supplied
// step. A user adapter may forward both parameters to a driver, but an
// arbitrary Reducible implementation can retain or replace its seed.
storage_threads_accumulator :: proc(e: ^Emitter, adapter: ^Proc_Decl, depth := 0) -> bool {
    if adapter == nil || len(adapter.params) < 3 || depth > 8 { return false }
    record_view_dependency(e, adapter.name)
    switch reduction_collection_operation(e, adapter.name) {
    case "reduce_slice", "reduce_cursor": return true
    }
    if len(adapter.body) != 1 || storage_has_opaque_code(adapter.body[:]) { return false }
    call := adapter.body[0]
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = adapter}}
    target, ok := result_path_call(frame, call)
    if !ok || len(target.params) < 3 { return false }
    step, seed := adapter.params[0].name, adapter.params[1].name
    if !result_symbol_maps_to_name(call.items[1], step) || !result_symbol_maps_to_name(call.items[2], seed) { return false }
    for arg in call.items[3:] {
        if record_mentions(arg, step) || record_mentions(arg, seed) { return false }
    }
    return storage_threads_accumulator(e, target, depth+1)
}

// Resolve names in the producer's lexical scope, not in the scope of
// the caller asking about its result. Do not speculate about overloads.
storage_reduction_step :: proc(frame: Result_Path_Frame, fn: ^Proc_Decl, args: []CST_Form) -> ^Proc_Decl {
    e := frame.proof.e
    if len(args) != 3 || len(fn.mapping_requirements) != 1 || args[0].kind != .Symbol || args[2].kind != .Symbol ||
       reduction_collection_operation(e, fn.name) != "reduce_full" { return nil }
    record_view_dependency(e, fn.name)
    callback := map_name(args[0].text)
    defer delete(callback)
    source := map_name(args[2].text)
    defer delete(source)
    if _, local := result_path_lookup(frame, callback); local { return nil }
    if _, local := result_path_lookup(frame, source); local { return nil }
    ty := ""
    for p in frame.key.decl.params {
        if p.name == callback { return nil }
        if p.name == source { ty = p.ty }
    }
    if ty == "" { return nil }
    step, found := find_proc_decl(e, callback)
    if !found || len(step.params) != 2 { return nil }
    adapter, _ := mapping_implementation(e, fn.mapping_requirements[0].operation, ty, args[2].span)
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
    selected := selected_arguments(helper, args)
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
    if arg.slot == 1 && !strings.has_prefix(helper.params[arg.slot].ty, "^") {
        step := storage_reduction_step(frame, helper, args)
        if step == nil || step.params[0].ty != fmt.tprintf("^%s", ty) { return {} }
        effect := argument_storage(e, {decl = step, slot = 0})
        if !effect.returns_argument { return {} }
        effect.argument = arg
        return effect
    }
    if helper.params[arg.slot].ty != fmt.tprintf("^%s", ty) { return {} }
    return argument_storage(e, arg)
}
