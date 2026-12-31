package kvist

import "core:strings"

// A literal dynamic array owns its slots. A copied record may only contain
// plain data and text whose bytes are backed independently of those slots.
mapcat_record_type :: proc(e: ^Emitter, ty: string, depth := 0) -> bool {
    if depth > 16 { return false }
    record, known := find_struct_decl(e, ty)
    if !known { return false }
    for field in record.fields {
        if field.owns_string || field.owns_dynamic_array { return false }
        if field.ty == "string" || type_text_is_plain_value(e, field.ty) { continue }
        if !mapcat_record_type(e, field.ty, depth+1) { return false }
    }
    return true
}

mapcat_record_literal :: proc(frame: Result_Path_Frame, form: CST_Form, elem: string) -> bool {
    e := frame.proof.e
    if !mapcat_record_type(e, elem) { return false }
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

// A producer may pass its borrowed input to a helper that reads an
// opaque handle. Only the helper's by-value result may leave the call.
// Leave the parameter bit clear so no text or handle can depend on it.
mapcat_handle_input :: proc(frame: Result_Path_Frame, arg: CST_Form, param: Param) -> bool {
    if param.ownership == .Owned || param.mutable || arg.kind != .Symbol ||
       len(frame.key.decl.params) != 1 || frame.key.parameters & 1 == 0 { return false }
    input := frame.key.decl.params[0]
    if input.ty != param.ty || input.ownership == .Owned || !result_symbol_maps_to_name(arg, input.name) { return false }
    if _, local := result_path_lookup(frame, input.name); local { return false }
    e := frame.proof.e
    record, known := find_struct_decl(e, input.ty)
    if !known { return false }
    for field in record.fields {
        if field.owns_string || field.owns_dynamic_array { return false }
        if !type_text_is_plain_value(e, field.ty) && resolved_zero_type_text(e, field.ty) != "rawptr" { return false }
    }
    return result_path_stable(frame, input.name, input.ty, frame.key.decl.body[:])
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
                   mapcat_record_type(e, p.ty) && result_path_stable(frame, root, p.ty, frame.key.decl.body[:])
        }
        ensure_emitter_indexes(e)
        if idx, found := e.const_indices[name]; found {
            value := e.decls[idx].const_decl.value
            if value.kind == .String { return true }
            if value.kind == .List && form_is_literal_constructor_call(value, e) {
                next.key.parameters = 0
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
        if p.ty != "string" && !mapcat_record_type(e, p.ty) {
            if !mapcat_handle_input(frame, form.items[i+1], p) { return false }
            continue
        }
        if !result_path_value(next, form.items[i+1], p.ty) { return false }
        key.parameters |= u64(1) << uint(i)
    }
    return result_path_proc(frame.proof, key, next.depth)
}
