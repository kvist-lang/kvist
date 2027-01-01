package kvist

import "core:strings"

// A literal dynamic array owns its slots. A copied record may only contain
// plain data and text whose bytes are backed independently of those slots.
shallow_copy_record_type :: proc(e: ^Emitter, ty: string, depth := 0) -> bool {
    if depth > 16 { return false }
    record, known := find_struct_decl(e, ty)
    if !known { return false }
    for field in record.fields {
        if field.owns_string || field.owns_dynamic_array { return false }
        if field.ty == "string" || type_text_is_plain_value(e, field.ty) { continue }
        if !shallow_copy_record_type(e, field.ty, depth+1) { return false }
    }
    return true
}

mapcat_record_literal :: proc(frame: Result_Path_Frame, form: CST_Form, elem: string) -> bool {
    e := frame.proof.e
    if !shallow_copy_record_type(e, elem) { return false }
    slots := form
    if form.kind == .List { slots = form.items[1] }
    if slots.kind != .Vector { return false }
    proof := Result_Path_Proof{e = e, seen = make(map[Result_Dependency_Key]bool), mapcat_record = true}
    defer delete(proof.seen)
    element := frame
    element.proof = &proof
    for slot in slots.items {
        if !result_path_value(element, slot, elem) { return false }
    }
    return true
}

// Determine a concrete overload from the producer's arguments, without
// using the lexical bindings at the consumer of the transform.
mapcat_record_overload :: proc(frame: Result_Path_Frame, name: string, args: []CST_Form) -> ^Proc_Decl {
    e := frame.proof.e
    if _, found := find_overload_decl(e, name); !found { return nil }
    scope := proc_literal_emitter(e, {})
    defer strings.builder_destroy(&scope.builder)
    defer delete(scope.local_types)
    for p in frame.key.decl.params { bind_local_type(&scope, p.name, p.ty) }
    for local in frame.locals {
        if local.count != 1 { return nil }
        ty := local.ty
        if ty == "" { ty, _ = obvious_form_type(&scope, local.value) }
        if ty == "" { return nil }
        bind_local_type(&scope, local.name, ty)
    }
    inputs := make([]string, len(args))
    defer delete(inputs)
    for arg, i in args {
        ty, ok := obvious_form_type(&scope, arg)
        if !ok { return nil }
        inputs[i] = ty
    }
    return callback_member_for_inputs(&scope, name, inputs)
}

// Passing a borrowed parameter to another helper does not establish
// backing for the helper's return. Carry that distinction through every
// forwarding call, including recursive calls and non-leading arguments.
result_path_observes_argument :: proc(frame: Result_Path_Frame, arg: CST_Form, fn: ^Proc_Decl, slot: int) -> bool {
    param := fn.params[slot]
    if arg.kind != .Symbol || param.ownership == .Owned || param.mutable { return false }
    for input, i in frame.key.decl.params {
        if i >= 64 || (frame.key.parameters | frame.key.observed_parameters) & (u64(1) << uint(i)) == 0 { continue }
        if input.ty != param.ty || input.ownership == .Owned || input.mutable ||
           !result_symbol_maps_to_name(arg, input.name) { continue }
        if _, local := result_path_lookup(frame, input.name); local { return false }
        if storage_has_opaque_code(fn.body[:]) { return false }
        if record, known := find_struct_decl(frame.proof.e, param.ty); known {
            for field in record.fields {
                if !type_text_is_plain_value(frame.proof.e, field.ty) &&
                   procedure_may_clean_parameter_field(fn, slot, field.name, frame.proof.e) { return false }
            }
        }
        callee := Result_Path_Frame{proof = frame.proof, key = {decl = fn}, depth = frame.depth+1}
        return result_path_stable(frame, input.name, input.ty, frame.key.decl.body[:]) &&
               result_path_stable(callee, param.name, param.ty, fn.body[:])
    }
    return false
}

// Follow literal text, borrowed inputs and the actual arguments of a
// producer. Neither a string-producing allocation nor a local view
// suffices as a proof of stable backing.
mapcat_record_value :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string) -> bool {
    e := frame.proof.e
    next := frame
    next.depth += 1
    if type_text_is_plain_value(e, ty) || (ty == "string" && result_text_literal(frame, form)) { return true }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        root := proc_literal_capture_root(name)
        if local, found := result_path_lookup(frame, root); found {
            if root != name || local.cleanup || local.count != 1 ||
               !result_path_stable(frame, name, ty, frame.key.decl.body[:]) { return false }
            next.locals = frame.locals[:local.scope]
            return result_path_value(next, local.value, ty)
        }
        for p, i in frame.key.decl.params {
            if p.name != root { continue }
            return i < 64 && frame.key.parameters & (u64(1) << uint(i)) != 0 &&
                   shallow_copy_record_type(e, p.ty) && result_path_stable(frame, root, p.ty, frame.key.decl.body[:])
        }
        ensure_emitter_indexes(e)
        if idx, found := e.const_indices[name]; found {
            value := e.decls[idx].const_decl.value
            if value.kind == .String { return true }
            if value.kind == .List && form_is_literal_constructor_call(value, e) {
                next.key.parameters, next.key.observed_parameters = 0, 0
                next.locals = nil
                return result_path_value(next, value, ty)
            }
        }
        return false
    }
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol || form.items[0].local_call { return false }
    head := map_name(form.items[0].text)
    defer delete(head)
    if head == "if" && len(form.items) == 4 {
        return result_path_value(next, form.items[2], ty) && result_path_value(next, form.items[3], ty)
    }
    if head == ty {
        if record, known := find_struct_decl(e, ty); known {
            return result_text_constructor(next, form, record)
        }
    }
    fn, found := result_path_call(frame, form)
    if !found { fn = mapcat_record_overload(frame, head, form.items[1:]) }
    if fn == nil || fn.returns.kind != .Single || fn.returns.single_ty != ty ||
       fn.returns.single_ownership == .Owned || len(fn.params) != len(form.items)-1 || len(fn.params) > 64 { return false }
    record_view_dependency(e, fn.name)
    key := Result_Dependency_Key{decl = fn}
    for p, i in fn.params {
        if type_text_is_plain_value(e, p.ty) { continue }
        if p.ty != "string" && !shallow_copy_record_type(e, p.ty) {
            if !result_path_observes_argument(frame, form.items[i+1], fn, i) { return false }
            key.observed_parameters |= u64(1) << uint(i)
            continue
        }
        if !result_path_value(next, form.items[i+1], p.ty) { return false }
        key.parameters |= u64(1) << uint(i)
    }
    return result_path_proc(frame.proof, key, next.depth)
}

// The literal proof still checks every field at construction. Between
// construction and return, every use must preserve those backing stores.
// A later initializer, an alias or an uninspected call defeats the proof.
mapcat_record_local_stable :: proc(frame: Result_Path_Frame, local: Result_Path_Local, ty: string) -> bool {
    if len(local.body) == 0 || storage_has_opaque_code(local.body) ||
       !form_is_owned_constructor_result(local.value, frame.proof.e) { return false }
    last := local.body[len(local.body)-1]
    if decl_head_name(last) == "return" && len(last.items) == 2 { last = last.items[1] }
    if !result_symbol_maps_to_name(last, local.name) { return false }
    return record_buffer_preserved(frame, local.body[:len(local.body)-1], local.name, ty)
}

// Follow a borrowed descriptor or a pointer to a particular slot's
// record. Scalar writes cannot change a text descriptor or its lifetime.
record_buffer_preserved :: proc(frame: Result_Path_Frame, forms: []CST_Form, name, ty: string) -> bool {
    if frame.depth > 32 { return false }
    e := frame.proof.e
    _, array := dynamic_array_element_type(ty)
    record, _ := find_struct_decl(e, strings.trim_prefix(ty, "^"))
    next := frame
    next.depth += 1
    for form in forms {
        if !record_mentions(form, name) { continue }
        head, call := form_head_symbol_text(form)
        if !call || form.items[0].local_call { return false }
        args := form.items[1:]
        switch head {
        case "set!":
            if record == nil || !storage_element_store(form, name, true, record) { return false }
        case "if", "do", "and", "or", "not":
            if !record_buffer_preserved(next, args, name, ty) { return false }
        case "=", "!=", "<", ">", "<=", ">=":
            for arg in args {
                if !record_mentions(arg, name) { continue }
                if record == nil || arg.kind != .Symbol || strings.has_prefix(arg.text, "&") ||
                   !strings.contains(arg.text, ".") { return false }
            }
        case "for":
            if len(args) < 2 || args[0].kind != .Vector { return false }
            header := args[0].items[:]
            loop := next
            if array {
                // Resolve helper overloads in the loop's scope. The index
                // can shadow a parameter of an unrelated type.
                if len(header) != 3 || !is_symbol(header[0], "_") || header[1].kind != .Symbol ||
                   record_mentions(header[1], name) || !result_symbol_maps_to_name(header[2], name) { return false }
                index := map_name(header[1].text)
                defer delete(index)
                locals := make([]Result_Path_Local, len(frame.locals)+1)
                defer delete(locals)
                copy(locals, frame.locals)
                locals[len(frame.locals)] = {name = index, ty = "int", count = 1, scope = len(frame.locals)}
                loop.locals = locals
                if !record_buffer_preserved(loop, args[1:], name, ty) { return false }
            } else {
                // Pointer uses below this point are direct field reads
                // and stores only. They cannot dispatch another helper.
                if record_mentions(args[0], name) || !record_buffer_preserved(next, args[1:], name, ty) { return false }
            }
        case:
            if !array || !record_buffer_call_preserves(next, form, name, ty) { return false }
        }
    }
    return true
}

// Resolve the exact helper and inspect each alias independently. A call
// returning a value could export the address even without a slot write.
record_buffer_call_preserves :: proc(frame: Result_Path_Frame, form: CST_Form, name, ty: string) -> bool {
    if record_mentions(form.items[0], name) { return false }
    e := frame.proof.e
    args := form.items[1:]
    fn, found := result_path_call(frame, form)
    if !found {
        mapped := map_name(form.items[0].text)
        defer delete(mapped)
        fn = mapcat_record_overload(frame, mapped, args)
    }
    if fn == nil || len(fn.params) != len(args) || fn.returns.kind != .None || len(fn.body) == 0 ||
       storage_has_opaque_code(fn.body[:]) { return false }
    record_view_dependency(e, fn.name)
    callee := Result_Path_Frame{proof = frame.proof, key = {decl = fn}, depth = frame.depth}
    for arg, i in args {
        if !record_mentions(arg, name) { continue }
        if native_result_is_measurement(e, arg) &&
           result_symbol_maps_to_name(arg.items[len(arg.items)-1], name) { continue }
        p := fn.params[i]
        if p.mutable || p.ownership == .Owned { return false }
        target := native_array_type(e, p.ty)
        if result_symbol_maps_to_name(arg, name) {
            if target != ty { return false }
        } else if !record_buffer_slot_address(e, arg, name, ty, target) { return false }
        if !record_buffer_preserved(callee, fn.body[:], p.name, target) { return false }
    }
    return true
}

record_buffer_slot_address :: proc(e: ^Emitter, arg: CST_Form, name, ty, target: string) -> bool {
    if decl_head_name(arg) != "addr" || len(arg.items) != 2 || arg.items[0].local_call ||
       !strings.has_prefix(target, "^") { return false }
    place := arg.items[1]
    slot, fields, span, projected := field_path_place_parts(place)
    defer delete(fields)
    if !projected { slot = place }
    if decl_head_name(slot) != "__kvist_index" || len(slot.items) != 3 || slot.items[0].local_call ||
       !result_symbol_maps_to_name(slot.items[1], name) || record_mentions(slot.items[2], name) { return false }
    elem, _ := dynamic_array_element_type(ty)
    field_ty, _, known := struct_field_type_for_update_path(e, elem, fields[:], "addr", span)
    return known && strings.trim_prefix(target, "^") == field_ty
}
