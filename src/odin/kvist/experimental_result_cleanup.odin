package kvist

import "core:strings"

// The extension describes an obligation on a producer, never on a type.
// A native nested dynamic array can just as easily hold borrowed buffers.
nested_array_type :: proc(ty: string) -> bool {
    return strings.has_prefix(ty, "[dynamic][dynamic]")
}

nested_cleanup_marker :: proc(decl: Proc_Decl) -> bool {
    return EXPERIMENTAL_EXTENSIONS && len(decl.body) > 0 &&
           decl_head_name(decl.body[0]) == "experimental-result-cleanup"
}

// The producer must already prove that it returns an owned allocation.
// Only the producer knows whether its inner buffers are independent.
nested_decl_cleanup :: proc(e: ^Emitter, decl: ^Proc_Decl) -> (string, Compile_Error) {
    marker := decl.body[0]
    if len(decl.body) < 2 || len(marker.items) != 2 || marker.items[1].kind != .Symbol ||
       decl.returns.kind != .Single || !nested_array_type(decl.returns.single_ty) {
        return "", {message = "result cleanup requires a named destructor and one nested dynamic array result", span = marker.span}
    }
    if decl.borrows_result || (!decl.owns_result && !proc_decl_infers_owned_result(e, decl)) {
        return "", {message = "result cleanup requires an owned outer array on every return path", span = marker.span}
    }
    name := map_name(marker.items[1].text)
    defer delete(name)
    cleanup, found := find_proc_decl(e, name)
    if !found || len(cleanup.params) != 1 || cleanup.returns.kind != .None ||
       !nested_array_type(cleanup.params[0].ty) {
        return "", {message = "destructor must accept one nested dynamic array and return nothing", span = marker.items[1].span}
    }
    item := strings.trim_prefix(cleanup.params[0].ty, "[dynamic][dynamic]")
    if cleanup.params[0].ty != decl.returns.single_ty &&
       !(strings.has_prefix(item, "$") && is_plain_identifier_text(item[1:])) {
        return "", {message = "destructor parameter must match the producer's nested array", span = marker.items[1].span}
    }
    return cleanup.name, {}
}

nested_result_cleanup :: proc(e: ^Emitter, form: CST_Form) -> string {
    if !EXPERIMENTAL_EXTENSIONS || e == nil || decl_head_name(form) == "" || form.items[0].local_call { return "" }
    if decl_head_name(form) == "if" && len(form.items) == 4 {
        head, _ := nested_conditional_cleanup(e, form)
        return head
    }
    _, decl, found := resolve_call_with_args(e, form.items[0].text, form.items[1:])
    if !found || decl.returns.kind != .Single || !nested_array_type(decl.returns.single_ty) { return "" }
    head, _ := nested_result_slot_cleanup(e, decl, 0)
    return head
}

// Only the selected branch runs. A nil result has no buffers, but
// every non-nil alternative must establish the same ownership contract.
nested_conditional_cleanup :: proc(e: ^Emitter, form: CST_Form) -> (head: string, mixed: bool) {
    if !EXPERIMENTAL_EXTENSIONS || e == nil || len(form.items) != 4 || decl_head_name(form) != "if" {
        return "", false
    }
    left, right := form.items[2], form.items[3]
    a, b := nested_result_cleanup(e, left), nested_result_cleanup(e, right)
    if left.kind == .Nil { return b, false }
    if right.kind == .Nil { return a, false }
    if a != b { return "", true }
    return a, false
}

Nested_Cleanup_Paths :: struct {
    head: string,
    unknown: bool,
}

nested_result_slot_cleanup :: proc(e: ^Emitter, decl: ^Proc_Decl, index: int) -> (string, bool) {
    paths := Nested_Cleanup_Paths{}
    proof := Result_Path_Proof{e = e, seen = make(map[Result_Dependency_Key]bool), nested_cleanup = &paths}
    defer delete(proof.seen)
    if !nested_cleanup_proc(&proof, decl, 0, index) || paths.unknown { return "", paths.head != "" }
    return paths.head, false
}

nested_cleanup_proc :: proc(proof: ^Result_Path_Proof, decl: ^Proc_Decl, depth, index: int) -> bool {
    if index >= result_dependency_count(decl) || !nested_array_type(result_dependency_type(decl, index)) ||
       decl.borrows_result || (decl.returns.kind == .Named && decl.returns.named[index].ownership == .Borrowed) { return false }
    if nested_cleanup_marker(decl^) {
        head, issue := nested_decl_cleanup(proof.e, decl)
        if issue.message != "" || (proof.nested_cleanup.head != "" && proof.nested_cleanup.head != head) { return false }
        proof.nested_cleanup.head = head
        return true
    }
    return result_path_proc(proof, {decl = decl, result_index = index}, depth)
}

nested_cleanup_value :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string, index, count: int) -> bool {
    if count == 1 && form.kind == .Nil { return true }
    if count == 1 && form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        local, found := result_path_lookup(frame, name)
        if !found || local.cleanup || !mapcat_buffer_stable(frame, local, ty) { return false }
        outer := frame
        outer.locals = frame.locals[:local.scope]
        outer.depth += 1
        return result_path_value(outer, local.value, ty, local.index, local.count)
    }
    if callee, found := result_path_call(frame, form); found {
        return result_dependency_count(callee) == count && nested_cleanup_proc(frame.proof, callee, frame.depth+1, index)
    }
    if decl_head_name(form) == "" || form.items[0].local_call { return false }
    e := frame.proof.e
    name := map_name(form.items[0].text)
    defer delete(name)
    group, found := find_overload_decl(e, name)
    if !found || group.derived_overload == nil { return false }
    // Resolve overloads in the scope that created the result. Looking up
    // the local receiver in the caller could select a different member.
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in frame.key.decl.params { bind_local_type(e, p.name, p.ty, p.ownership) }
    for local in frame.locals {
        if local.count != 1 { return false }
        local_ty := local.ty
        if local_ty == "" { local_ty, _ = obvious_form_type(e, local.value) }
        if local_ty == "" { return false }
        bind_local_type(e, local.name, local_ty)
    }
    callee, selected := resolve_overload_member(e, name, form.items[1:])
    return selected && callee != nil && result_dependency_count(callee) == count &&
           nested_cleanup_proc(frame.proof, callee, frame.depth+1, index)
}

// A group is borrowed until its enclosing array is destroyed. Apply the
// same projection checks to a named result as to a temporary collection.
check_nested_binding :: proc(
    e: ^Emitter, name, cleanup: string, binding: Binding, later: []Binding, body: []CST_Form, tail: bool,
) -> Compile_Error {
    if binding.deferred_delete || binding.err_deferred_delete ||
       (binding.defer_with_cleanup && !result_symbol_maps_to_name(binding.cleanup, cleanup)) {
        return {message = "use the producer's destructor or leave the nested result to automatic cleanup", span = binding.target_span}
    }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    bind_obvious_binding_types(e, binding)
    names := make([dynamic]string)
    defer delete(names)
    append(&names, name)
    for next in later {
        if err, bad := temporary_item_escape(e, []CST_Form{next.value}, names[:], owner = name); bad { return err }
        if (next.deferred_delete || next.defer_with_cleanup || next.err_deferred_delete) &&
           temporary_item_dependency(next.value, names[:]) {
            return {message = "cannot separately clean up storage borrowed from an owned group", span = next.target_span}
        }
        track_temporary_item_binding(e, next, &names, nested = true)
        bind_obvious_binding_types(e, next)
    }
    issue, _ := temporary_item_escape(e, body, names[:], tail, name)
    return issue
}

// The library owns both levels of storage. Replacing a row bypasses
// its release, and appending a borrowed row would later delete it.
nested_storage_mutation :: proc(e: ^Emitter, form: CST_Form, head: string, names: []string) -> bool {
    if len(form.items) < 2 { return false }
    target := form.items[1]
    if head == "set!" {
        if decl_head_name(target) == "__kvist_index" && len(target.items) >= 2 {
            target = target.items[1]
        }
        return target.kind == .Symbol && temporary_item_dependency(target, names)
    }
    if head != "clear" && head != "pop" && head != "resize" && head != "reserve" &&
       !form_is_native_append(e, form) { return false }
    if target.kind == .Symbol { target.text = strings.trim_prefix(target.text, "&") }
    return temporary_item_dependency(target, names)
}

// Just as for a temporary receiver, an independent result array may
// outlive the groups it was built from. Never infer this from the leaf
// type alone. An indexed row of plain integers is still a borrowed row.
nested_independent_array :: proc(e: ^Emitter, value: CST_Form) -> bool {
    if !EXPERIMENTAL_EXTENSIONS || decl_head_name(value) == "" ||
       !form_is_owned_result(value, e) { return false }
    ty, known := obvious_form_type(e, value)
    if !known { return false }
    item, array := dynamic_array_element_type(ty)
    return array && (type_text_is_plain_value(e, item) || type_text_is_managed_value(e, item))
}
