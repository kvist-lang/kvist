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

// Passing a borrowed parameter to another helper does not establish
// backing for the helper's return. Carry that distinction through every
// forwarding call, including recursive calls and non-leading arguments.
result_path_observes_argument :: proc(frame: Result_Path_Frame, arg: CST_Form, fn: ^Proc_Decl, slot: int) -> bool {
    param := fn.params[slot]
    if param.ownership == .Owned || param.mutable { return false }
    root, fields, _, projected := field_path_place_parts(arg)
    defer delete_string_slice(&fields)
    if !projected { root = arg }
    if root.kind != .Symbol { return false }
    for input, i in frame.key.decl.params {
        if i >= 64 || (frame.key.parameters | frame.key.observed_parameters) & (u64(1) << uint(i)) == 0 { continue }
        if input.ownership == .Owned || input.mutable || !result_symbol_maps_to_name(root, input.name) { continue }
        actual, known := result_projected_type(frame.proof.e, input.ty, fields[:])
        if !known { return false }
        if _, match := result_projection(frame.proof.e, actual, "", param.ty); match != .Unique { return false }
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
    if record, known := find_struct_decl(e, head); known {
        // A constructor may supply a nested by-value argument. Prove
        // its actual fields, including the text in the promoted record.
        if head != ty {
            if !shallow_copy_record_type(e, head) { return false }
            if _, match := result_projection(e, head, "", ty); match != .Unique { return false }
        }
        return result_text_constructor(next, form, record)
    }
    fn, found := result_path_call(frame, form)
    if !found { fn = result_path_overload(frame, head, form.items[1:]) }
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
    effect := storage_body_effect(frame, local.body[:len(local.body)-1], local.name, ty)
    return effect == .Read || effect == .Write_Elements
}
