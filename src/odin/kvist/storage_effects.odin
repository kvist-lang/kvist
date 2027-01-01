package kvist

import "core:strings"

// Determine a concrete overload from the producer's arguments, without
// using the lexical bindings at the consumer of the transform.
result_path_overload :: proc(frame: Result_Path_Frame, name: string, args: []CST_Form) -> ^Proc_Decl {
    e := frame.proof.e
    if result_path_shadowed(frame, name) { return nil }
    group, known := find_overload_decl(e, name)
    if !known { return nil }
    scope := proc_literal_emitter(e, {})
    defer strings.builder_destroy(&scope.builder)
    defer delete(scope.local_types)
    for p in frame.key.decl.params { bind_local_type(&scope, extension_type_name(p.name), p.ty) }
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
        if !ok {
            root, fields, _, field := field_path_place_parts(arg)
            defer delete_string_slice(&fields)
            if !field { return nil }
            base, typed := obvious_form_type(&scope, root)
            if !typed { return nil }
            ty, ok = result_projected_type(&scope, base, fields[:])
            if !ok { return nil }
        }
        inputs[i] = ty
    }
    if exact := callback_member_for_inputs(&scope, name, inputs); exact != nil { return exact }
    return result_projected_overload(&scope, group, inputs)
}

storage_slot_address :: proc(e: ^Emitter, arg: CST_Form, name, ty, target: string) -> bool {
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

// Storage is preserved only when every reachable use is a read or an
// in-place element write. This query concerns the selected descriptor,
// not the ownership of the result or the lifetime of copied fields.
Storage_Uses :: map[Buffer_Parameter]Storage_Effect

storage_body_effect :: proc(frame: Result_Path_Frame, forms: []CST_Form, name, ty: string) -> Storage_Effect {
    uses: Storage_Uses
    defer delete(uses)
    if storage_has_opaque_code(forms) { return .Unknown }
    return storage_uses(frame, forms, name, ty, &uses)
}

storage_uses :: proc(
    frame: Result_Path_Frame, forms: []CST_Form, name, ty: string, uses: ^Storage_Uses,
) -> Storage_Effect {
    if frame.depth > 32 { return .Unknown }
    e := frame.proof.e
    indirect := strings.has_prefix(ty, "^")
    base := strings.trim_prefix(ty, "^")
    record, _ := find_struct_decl(e, base)
    array := type_text_is_dynamic_array(ty)
    scalar := indirect && type_text_is_plain_value_scalar(base)
    next := frame
    next.depth += 1
    effect := Storage_Effect.Read
    for form in forms {
        if !record_mentions(form, name) { continue }
        if scalar && storage_descriptor(form, name, true) { continue }
        head, call := form_head_symbol_text(form)
        if !call || form.items[0].local_call { return .Unknown }
        args := form.items[1:]
        part := Storage_Effect.Read
        switch head {
        case "inc!", "dec!", "toggle!", "negate!":
            if !scalar || len(args) != 1 || !storage_descriptor(args[0], name, true) { return .Unknown }
            part = .Write_Elements
        case "set!", "mut!":
            if scalar {
                if len(args) < 2 || !storage_descriptor(args[0], name, true) { return .Unknown }
                for arg in args[1:] { if record_mentions(arg, name) { return .Unknown } }
                part = .Write_Elements
                break
            }
            if head != "set!" || (record == nil && !plain_storage_elements(base)) { return .Unknown }
            if !storage_element_store(form, name, indirect, record) { return .Unknown }
            part = .Write_Elements
        case "if":
            if len(args) != 3 { return .Unknown }
            branches := args
            if storage_predicate(frame, args[0], name, indirect) { branches = args[1:] }
            part = storage_uses(next, branches, name, ty, uses)
        case "do", "and", "or", "not":
            part = storage_uses(next, args, name, ty, uses)
        case "=", "!=", "<", ">", "<=", ">=":
            for arg in args {
                if !record_mentions(arg, name) { continue }
                if record == nil || arg.kind != .Symbol || strings.has_prefix(arg.text, "&") ||
                   !strings.contains(arg.text, ".") { return .Unknown }
            }
        case "for":
            if len(args) < 2 || args[0].kind != .Vector { return .Unknown }
            header := args[0].items[:]
            if array {
                // The index can shadow a parameter of an unrelated type.
                if len(header) != 3 || !is_symbol(header[0], "_") || header[1].kind != .Symbol ||
                   record_mentions(header[1], name) || !result_symbol_maps_to_name(header[2], name) { return .Unknown }
                index := map_name(header[1].text)
                defer delete(index)
                locals := make([]Result_Path_Local, len(frame.locals)+1)
                defer delete(locals)
                copy(locals, frame.locals)
                locals[len(frame.locals)] = {name = index, ty = "int", count = 1, scope = len(frame.locals)}
                loop := next
                loop.locals = locals
                part = storage_uses(loop, args[1:], name, ty, uses)
            } else {
                if record_mentions(args[0], name) { return .Unknown }
                // An unrelated iteration has unknown binding types. Keep
                // direct field operations, but never guess an overload.
                bindings: [dynamic]string
                defer delete(bindings)
                append_for_shadow_names(args[0], &bindings)
                locals: [dynamic]Result_Path_Local
                defer delete(locals)
                append(&locals, ..frame.locals)
                for binding in bindings { append(&locals, Result_Path_Local{name = binding}) }
                loop := next
                loop.locals = locals[:]
                part = storage_uses(loop, args[1:], name, ty, uses)
            }
        case:
            part = storage_helper_effect(next, form, name, ty, uses)
        }
        if part == .Unknown { return .Unknown }
        if part == .Write_Elements { effect = part }
    }
    return effect
}

// A void helper can update several arguments. Resolve the declaration
// in the producer's scope and check every occurrence, including reordered
// named arguments. An in-progress edge supplies no evidence for a cycle.
storage_helper_effect :: proc(
    frame: Result_Path_Frame, form: CST_Form, name, ty: string, uses: ^Storage_Uses,
) -> Storage_Effect {
    if record_mentions(form.items[0], name) { return .Unknown }
    e := frame.proof.e
    args := form.items[1:]
    fn, found := result_path_callee(frame, form)
    if !found {
        mapped := map_name(form.items[0].text)
        defer delete(mapped)
        fn = result_path_overload(frame, mapped, args)
    }
    if fn == nil || fn.returns.kind != .None || len(fn.body) == 0 { return .Unknown }
    positions, fallback := direct_call_arguments(e, fn, args)
    defer delete(fallback)
    if len(positions) != len(fn.params) { return .Unknown }
    selected := selected_arguments(fn, args, e)
    effect := Storage_Effect.Read
    for arg, i in args {
        if !record_mentions(arg, name) { continue }
        if native_result_is_measurement(e, arg) &&
           result_symbol_maps_to_name(arg.items[len(arg.items)-1], name) {
            if result_path_shadowed(frame, decl_head_name(arg)) { return .Unknown }
            continue
        }
        slot, known := call_parameter_index(selected, i)
        if !known { return .Unknown }
        p := fn.params[slot]
        if p.mutable || p.ownership == .Owned { return .Unknown }
        target := native_array_type(e, p.ty)
        if result_symbol_maps_to_name(arg, name) {
            if target != ty { return .Unknown }
        } else if !type_text_is_dynamic_array(ty) || !storage_slot_address(e, arg, name, ty, target) {
            return .Unknown
        }
        key := Buffer_Parameter{fn, slot}
        part, seen := uses^[key]
        if !seen {
            uses^[key] = .Unknown
            record_view_dependency(e, fn.name)
            if storage_has_opaque_code(fn.body[:]) { return .Unknown }
            callee := Result_Path_Frame{proof = frame.proof, key = {decl = fn}, depth = frame.depth}
            part = storage_uses(callee, fn.body[:], p.name, target, uses)
            uses^[key] = part
        }
        if part == .Unknown { return .Unknown }
        if part == .Write_Elements { effect = part }
    }
    return effect
}
