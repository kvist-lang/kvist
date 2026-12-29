package kvist

import "core:fmt"
import "core:strings"

Native_Result_Local :: struct {
    name: string,
    ty: string,
    leaves: [dynamic]Struct_Field,
    owned: bool,
}

native_result_clone_field :: proc(field: Struct_Field) -> Struct_Field {
    cloned := clone_struct_field_slice([]Struct_Field{field})
    result := cloned[0]
    delete(cloned)
    return result
}

native_result_local_type :: proc(e: ^Emitter, form: CST_Form, locals: []Native_Result_Local) -> string {
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        for index := len(locals)-1; index >= 0; index -= 1 {
            if locals[index].name == name { return locals[index].ty }
        }
    }
    if ty, known := obvious_form_type(e, form); known { return ty }
    return ""
}

native_result_owned_names :: proc(locals: []Native_Result_Local) -> (names: [dynamic]string) {
    for local in locals { if local.owned { append(&names, local.name) } }
    return
}

native_result_prefix_fields :: proc(fields: ^[dynamic]Struct_Field, children: []Struct_Field, prefix: string) {
    for child in children {
        field := native_result_clone_field(child)
        delete(field.name)
        field.name = strings.clone(prefix)
        if child.name != "" {
            delete(field.name)
            field.name = fmt.aprintf("%s.%s", prefix, child.name)
        }
        append(fields, field)
    }
}

// The optional-error form of strings.clone has no source declaration
// to supply its first slot's type. Prove a direct, single transfer of the
// fresh text into the result. An alias or another use requires more analysis.
native_result_stores_clone :: proc(
    e: ^Emitter, binding: Binding, later: []Binding, body: []CST_Form, name, ty: string,
) -> bool {
    if name == "" || binding.deferred_delete || binding.defer_with_cleanup ||
       !direct_string_clone(e, binding.value) || len(body) == 0 { return false }
    for b in later {
        if result_dependency_name(b.value, []string{name}) || binding_declares_mapped_name(b, name) { return false }
    }
    for item in body[:len(body)-1] {
        if result_dependency_name(item, []string{name}) { return false }
    }
    tail := body[len(body)-1]
    if len(tail.items) == 2 && is_symbol(tail.items[0], "return") { tail = tail.items[1] }
    if tail.kind != .List || len(tail.items) == 0 || !result_symbol_maps_to_name(tail.items[0], ty) { return false }
    stored := false
    for arg in tail.items[1:] {
        if !result_dependency_name(arg, []string{name}) { continue }
        if stored || !result_symbol_maps_to_name(arg, name) { return false }
        stored = true
    }
    return stored
}

// Refine the existing top-level ownership proof into actual native leaves.
// Procedure calls use fixed-point declaration facts instead of restarting
// whole-procedure lifetime inference inside recursive expression queries.
native_result_expr_leaves :: proc(
    e: ^Emitter, form: CST_Form, ty: string, locals: []Native_Result_Local,
    result_index := 0, result_count := 1, depth := 0,
) -> (fields: [dynamic]Struct_Field) {
    if depth > 24 || ty == "" { return }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        for index := len(locals)-1; index >= 0; index -= 1 {
            local := locals[index]
            if local.name == name { return clone_struct_field_slice(local.leaves[:]) }
            prefix := fmt.tprintf("%s.", local.name)
            if strings.has_prefix(name, prefix) {
                selected := name[len(prefix):]
                for leaf in local.leaves {
                    if leaf.name == selected || strings.has_prefix(leaf.name, fmt.tprintf("%s.", selected)) {
                        field := native_result_clone_field(leaf)
                        delete(field.name)
                        field.name = strings.clone(leaf.name[len(selected):])
                        if strings.has_prefix(field.name, ".") {
                            trimmed := strings.clone(field.name[1:])
                            delete(field.name); field.name = trimmed
                        }
                        append(&fields, field)
                    }
                }
                return
            }
        }
        return
    }
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol { return }
    head := form.items[0].text
    if head == "return" {
        if len(form.items) == result_count+1 {
            return native_result_expr_leaves(e, form.items[result_index+1], ty, locals, depth=depth+1)
        }
        if len(form.items) == 2 {
            return native_result_expr_leaves(e, form.items[1], ty, locals, result_index, result_count, depth+1)
        }
        return
    }
    if head == "do" || head == "block" {
        if len(form.items) > 1 { return native_result_expr_leaves(e, form.items[len(form.items)-1], ty, locals, result_index, result_count, depth+1) }
        return
    }
    if head == "if" && len(form.items) == 4 {
        lhs := native_result_expr_leaves(e, form.items[2], ty, locals, result_index, result_count, depth+1)
        rhs := native_result_expr_leaves(e, form.items[3], ty, locals, result_index, result_count, depth+1)
        defer delete_struct_field_slice(&rhs)
        if ownership_ir_struct_fields_match(lhs[:], rhs[:]) { return lhs }
        delete_struct_field_slice(&lhs)
        return
    }
    if head == "let" && len(form.items) >= 3 {
        bindings, _, parsed := parse_let_bindings(form.items[1])
        if !parsed { return }
        defer delete(bindings)
        scoped: [dynamic]Native_Result_Local
        append(&scoped, ..locals)
        defer {
            for &local in scoped[len(locals):] { delete_struct_field_slice(&local.leaves); delete(local.ty) }
            delete(scoped)
        }
        for binding, binding_index in bindings {
            names := []string{binding.name}
            if binding.is_destructure || binding.is_result_binding { names = binding.pattern[:] }
            for name, slot in names {
                local_ty := binding.ty
                if local_ty == "" {
                    local_ty = native_result_local_type(e, binding.value, scoped[:])
                    if len(names) > 1 {
                        call_head, _ := form_head_symbol_text(binding.value)
                        if _, called, found := resolve_proc_call_decl(e, call_head); found && called != nil &&
                           called.returns.kind == .Named && slot < len(called.returns.named) {
                            local_ty = called.returns.named[slot].ty
                        }
                    }
                }
                if local_ty == "" && slot == 0 && len(names) == 2 &&
                   native_result_stores_clone(e, binding, bindings[binding_index+1:], form.items[2:], name, ty) {
                    local_ty = "string"
                }
                leaves := native_result_expr_leaves(e, binding.value, local_ty, scoped[:], slot, len(names), depth+1)
                lifecycle, lifecycle_known := infer_result_lifecycle(e, binding.value, slot, len(names))
                if lifecycle_known && lifecycle.condition == .Always && result_lifecycle_is_owned(lifecycle) {
                    if local_ty == "" { local_ty = lifecycle.result_type }
                    if len(leaves) == 0 && type_supports_automatic_native_delete(local_ty) {
                        append(&leaves, Struct_Field{name=strings.clone(""), source_name=strings.clone(""), ty=strings.clone(local_ty)})
                    }
                }
                owned := len(leaves) == 1 && leaves[0].name == ""
                append(&scoped, Native_Result_Local{name, strings.clone(local_ty), leaves, owned})
                result_lifecycle_delete(&lifecycle)
            }
        }
        return native_result_expr_leaves(e, form.items[len(form.items)-1], ty, scoped[:], result_index, result_count, depth+1)
    }
    if type_supports_automatic_native_delete(ty) {
        names := native_result_owned_names(locals)
        defer delete(names)
        if aggregate_result_value_contains_owned_for_type(e, form, ty, names[:]) {
            append(&fields, Struct_Field{name=strings.clone(""), source_name=strings.clone(""), ty=strings.clone(ty)})
        }
        return
    }
    decl, is_struct := find_struct_decl(e, strings.trim_space(ty))
    if !is_struct || type_text_has_managed_lifecycle(e, ty) { return }
    mapped := map_name(head)
    defer delete(mapped)
    if mapped == decl.name {
        for item, index in form.items[1:] {
            field, found := ownership_ir_struct_field_for_call_arg(e, form, index+1)
            if !found { continue }
            children := native_result_expr_leaves(e, item, field.ty, locals, depth=depth+1)
            native_result_prefix_fields(&fields, children[:], field.name)
            delete_struct_field_slice(&children)
        }
        return
    }
    if _, called, found := resolve_proc_call_decl(e, head); found && called != nil {
        if result_count == 1 && result_index == 0 {
            return proc_call_owned_result_fields(e, form)
        }
        return infer_proc_native_result_leaves(e, called, result_index, result_count, depth+1)
    }
    return
}

infer_proc_native_result_leaves :: proc(e: ^Emitter, decl: ^Proc_Decl, result_index := 0, result_count := 1, depth := 0) -> (fields: [dynamic]Struct_Field) {
    if depth > 24 || decl == nil || len(decl.body) == 0 { return }
    result_struct, found := proc_struct_return_at(e, decl, result_index, result_count)
    if !found { return }
    eligible: [dynamic]int
    if result_index == 0 && result_count == 1 {
        append(&eligible, ..decl.owned_result_fields[:])
    } else {
        inferred, known, uncertain := proc_decl_infer_owned_result_fields_at(e, decl, result_index, result_count)
        defer delete(inferred)
        if !known || uncertain { return }
        append(&eligible, ..inferred[:])
    }
    defer delete(eligible)
    if len(eligible) == 0 { return }
    locals: [dynamic]Native_Result_Local
    defer {
        for &local in locals { delete_struct_field_slice(&local.leaves); delete(local.ty) }
        delete(locals)
    }
    for param in decl.params {
        leaves: [dynamic]Struct_Field
        if param.ownership == .Owned {
            ownership_ir_append_owned_leaf_fields(e, Struct_Field{name="", ty=param.ty}, "", &leaves)
        }
        append(&locals, Native_Result_Local{param.name, strings.clone(param.ty), leaves, param.ownership == .Owned})
    }
    inferred := native_result_expr_leaves(e, decl.body[len(decl.body)-1], result_struct.name, locals[:], result_index, result_count, depth+1)
    defer delete_struct_field_slice(&inferred)
    for leaf in inferred {
        for index in eligible {
            if index < 0 || index >= len(result_struct.fields) { continue }
            name := result_struct.fields[index].name
            if leaf.name == name || strings.has_prefix(leaf.name, fmt.tprintf("%s.", name)) {
                append(&fields, native_result_clone_field(leaf))
                break
            }
        }
    }
    return
}

// A constructor wrapper normally borrows a string argument. At a particular
// call it can instead store a fresh anonymous allocation, just like a direct
// constructor. Require one exact destination, no other uses of the parameter
// and no intervening calls. A local string always keeps its previous owner.
string_constructor_field :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, slot: int) -> ^Struct_Field {
    if fn == nil || fn.returns.kind != .Single || len(fn.body) != 1 ||
       slot < 1 || slot >= len(form.items) || form.items[0].local_call { return nil }
    arg := form.items[slot]
    if arg.kind != .List || len(arg.items) == 0 || arg.items[0].kind != .Symbol || arg.items[0].local_call { return nil }
    args := form.items[1:]
    param, matched := ownership_ir_call_parameter_index(fn, args, first_keyword_arg_tail_start(args), slot-1)
    if !matched || fn.params[param].ty != "string" || fn.params[param].ownership == .Owned { return nil }
    ctor := fn.body[0]
    if decl_head_name(ctor) == "return" && len(ctor.items) == 2 { ctor = ctor.items[1] }
    record, ok := proc_single_struct_return(e, fn)
    if !ok || ctor.kind != .List || len(ctor.items) < 2 || !result_symbol_maps_to_name(ctor.items[0], record.name) { return nil }
    field: ^Struct_Field
    for value, i in ctor.items[1:] {
        if value.kind == .Keyword { continue }
        if value.kind == .List || value.kind == .Vector || value.kind == .Brace || value.kind == .Set { return nil }
        if !result_symbol_maps_to_name(value, fn.params[param].name) { continue }
        destination, known := ownership_ir_struct_field_for_call_arg(e, ctor, i+1)
        if field != nil || !known || destination.ty != "string" { return nil }
        field = destination
    }
    if field != nil { record_view_dependency(e, fn.name) }
    return field
}

fresh_string_constructor_field :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, slot: int) -> ^Struct_Field {
    field := string_constructor_field(e, form, fn, slot)
    if field == nil { return nil }
    arg := form.items[slot]
    // Use fixed-point facts for user procedures to avoid re-entering
    // lifetime inference on a recursive call. A custom allocator or a
    // conditional foreign result cannot establish the default destructor.
    producer := decl_head_name(arg)
    if _, called, found := resolve_proc_call_decl(e, producer); found {
        if !called.owns_result || called.borrows_result || called.returns.kind != .Single ||
           called.returns.single_ty != "string" { return nil }
        record_view_dependency(e, called.name)
    } else if !(len(arg.items) == 2 &&
                (imported_interop_call_matches(e, producer, "core:strings", "clone") ||
                 imported_interop_call_matches(e, producer, "core:strings", "concatenate"))) &&
              !imported_interop_call_matches(e, producer, "core:fmt", "aprintf") {
        return nil
    }
    return field
}
