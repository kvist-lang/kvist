package kvist

import "core:fmt"
import "core:strings"

// Shared return-path visitor. Inspect early returns and the implicit tail,
// resolving bindings in the scope that initialized them. Different result
// types use different obligations at the leaves.
Result_Path_Local :: struct {
    name: string,
    ty: string,
    value: CST_Form,
    index, count, scope: int,
    cleanup: bool,
    // A final binding has no later initializer that could alias it.
    body: []CST_Form,
}

Result_Path_Proof :: struct {
    e: ^Emitter,
    seen: map[Result_Dependency_Key]bool,
    // A freshly copied string is independent of the input but still
    // needs cleanup. Never count it as static text for an ownership proof.
    allow_copies: bool,
    // A fixed record can contain opaque tokens and static text, but no managed fields.
    fixed_record: bool,
    optional: ^Optional_Text_Paths,
    buffer: ^Mapcat_Buffer_Paths,
    mapcat_record: bool,
    try_storage: ^Try_Storage_Paths,
    named: ^Named_Result_Paths,
    projection: ^Projection_Paths,
    library_finish: ^Proc_Decl,
    library_site: Span,
    nested_cleanup: ^Nested_Cleanup_Paths,
    record_paths: ^Record_Result_Paths,
}

Result_Path_Frame :: struct {
    proof: ^Result_Path_Proof,
    key: Result_Dependency_Key,
    locals: []Result_Path_Local,
    depth: int,
}

result_path_proc :: proc(proof: ^Result_Path_Proof, key: Result_Dependency_Key, depth := 0) -> bool {
    if depth > 64 || len(key.decl.body) == 0 { return false }
    if key.decl.returns.kind == .Named &&
       key.decl.returns.named[key.result_index].ownership == .Owned { return false }
    // This is a conjunction over every reachable return. A back edge
    // adds no new obligation. The first failed obligation ends the proof.
    if proof.seen[key] { return true }
    proof.seen[key] = true
    frame := Result_Path_Frame{proof = proof, key = key, depth = depth}
    return result_path_body(frame, key.decl.body[:], true)
}

result_path_body :: proc(frame: Result_Path_Frame, body: []CST_Form, tail: bool) -> bool {
    if len(body) == 0 { return !tail }
    for form, i in body {
        if !result_path_returns(frame, form, tail && i == len(body)-1) { return false }
    }
    return true
}

result_path_returns :: proc(frame: Result_Path_Frame, form: CST_Form, tail: bool) -> bool {
    if frame.depth > 64 { return false }
    next := frame
    next.depth += 1
    decl := frame.key.decl
    slot := frame.key.result_index
    ty := result_dependency_type(decl, slot)
    count := result_dependency_count(decl)
    head, _ := form_head_symbol_text(form)
    if frame.proof.projection != nil && frame.proof.projection.checking_reads && head != "let" {
        return projection_read(frame, form)
    }
    switch head {
    case "quote", "quasiquote", "fn":
        return !tail
    case "return":
        if frame.proof.record_paths != nil { return record_result_exit(frame, form) }
        if (frame.proof.try_storage != nil || frame.proof.nested_cleanup != nil || frame.proof.fixed_record) && form.try_operand && len(form.items) == 1 {
            return try_array_result_untouched(decl, slot)
        }
        if len(form.items) == count+1 {
            if frame.proof.named != nil && type_text_is_map(ty) { return named_storage_exit(frame, form, ty) }
            for value in form.items[1:] {
                if result_form_contains_return(value) { return false }
            }
            if count == 1 && frame.proof.buffer != nil {
                return result_path_returns(next, form.items[1], true)
            }
            return result_path_value(next, form.items[slot+1], ty)
        }
        return len(form.items) == 2 && result_path_returns(next, form.items[1], true)
    case "let":
        if len(form.items) < 3 { return false }
        bindings, _, parsed := parse_let_bindings(form.items[1])
        if !parsed { return false }
        defer delete(bindings)
        if tail && frame.proof.named != nil && len(bindings) == 1 && len(form.items) == 3 &&
           named_tuple_relay(bindings[0], form.items[2], count) {
            // Resolve the initializer before introducing the new names.
            return result_path_returns(next, bindings[0].value, true)
        }
        locals: [dynamic]Result_Path_Local
        defer delete(locals)
        append(&locals, ..frame.locals)
        for binding in bindings {
            if binding.or_modifier != "" || !result_path_returns(next, binding.value, false) { return false }
            names := []string{binding.name}
            if binding.is_destructure || binding.is_result_binding { names = binding.pattern[:] }
            scope := len(locals)
            for name, i in names {
                cleanup := binding.deferred_delete || binding.err_deferred_delete || binding.defer_with_cleanup
                if cleanup && frame.proof.projection != nil { return false }
                append(&locals, Result_Path_Local{name, binding.ty, binding.value, i, len(names), scope, cleanup, nil})
            }
            next.locals = locals[:]
        }
        if len(locals) > len(frame.locals) { locals[len(locals)-1].body = form.items[2:] }
        return result_path_body(next, form.items[2:], tail)
    case "do", "block":
        return result_path_body(next, form.items[1:], tail)
    case "for", "match", "type-case":
        // The binder may shadow a parameter or local whose value was
        // proven static. A literal in an early return remains safe.
        if frame.proof.named != nil || frame.proof.projection != nil { return !tail && !result_form_contains_return(form) }
        next.locals = nil
        next.key.parameters = 0
    case "if":
        if len(form.items) < 3 || (tail && len(form.items) != 4) { return false }
        if !result_path_returns(next, form.items[1], false) { return false }
        for branch in form.items[2:] {
            if !result_path_returns(next, branch, tail) { return false }
        }
        return true
    }
    if tail {
        if frame.proof.record_paths != nil { return false }
        return !result_form_contains_return(form) && result_path_value(next, form, ty, slot, count)
    }
    for item in form.items {
        if len(item.items) > 0 && !result_path_returns(next, item, false) { return false }
    }
    return true
}

result_path_lookup :: proc(frame: Result_Path_Frame, name: string) -> (Result_Path_Local, bool) {
    for i := len(frame.locals)-1; i >= 0; i -= 1 {
        if frame.locals[i].name == name { return frame.locals[i], true }
    }
    return {}, false
}

// Limit parameter substitution to actual literal arguments and their direct
// forwarding. A native string parameter at the outermost call is unknown.
result_text_literal :: proc(frame: Result_Path_Frame, form: CST_Form) -> bool {
    if form.kind == .String { return true }
    if form.kind != .Symbol { return false }
    name := map_name(form.text)
    defer delete(name)
    if _, local := result_path_lookup(frame, name); local { return false }
    for param, i in frame.key.decl.params {
        if param.name == name {
            return i < 64 && frame.key.parameters & (u64(1) << uint(i)) != 0 &&
                   result_path_stable(frame, name, "string", frame.key.decl.body[:])
        }
    }
    return false
}

// Static callback parameters keep their introducing $ in the declaration.
// Neither direct lookup nor overload selection may bypass a local binding.
result_path_shadowed :: proc(frame: Result_Path_Frame, name: string) -> bool {
    if _, local := result_path_lookup(frame, name); local { return true }
    for p in frame.key.decl.params { if extension_type_name(p.name) == name { return true } }
    for result in frame.key.decl.returns.named { if result.name == name { return true } }
    return false
}

result_path_callee :: proc(frame: Result_Path_Frame, form: CST_Form) -> (^Proc_Decl, bool) {
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return nil, false }
    name := map_name(form.items[0].text)
    defer delete(name)
    if result_path_shadowed(frame, name) { return nil, false }
    return find_proc_decl(frame.proof.e, name)
}

result_path_call :: proc(frame: Result_Path_Frame, form: CST_Form) -> (^Proc_Decl, bool) {
    decl, found := result_path_callee(frame, form)
    if !found || len(decl.params) != len(form.items)-1 ||
       first_keyword_arg_tail_start(form.items[1:]) >= 0 { return nil, false }
    return decl, true
}

// The string slot may be cleaned unconditionally only if every return
// produces either a fresh allocation or the actual zero value. A borrowed
// string can have length zero and still point inside someone else's buffer.
Optional_Text_Paths :: struct {
    zero, allocated: bool,
}

optional_text_slot :: proc(e: ^Emitter, decl: ^Proc_Decl) -> int {
    if e == nil || decl.returns.kind != .Named || len(decl.returns.named) < 2 { return -1 }
    slot := -1
    for result, i in decl.returns.named {
        if type_text_is_plain_value_scalar(result.ty) { continue }
        if slot >= 0 || result.ty != "string" || result.ownership == .Borrowed { return -1 }
        slot = i
    }
    if slot < 0 { return -1 }
    paths: Optional_Text_Paths
    proof := Result_Path_Proof{e = e, optional = &paths}
    frame := Result_Path_Frame{proof = &proof, key = {decl = decl, result_index = slot}}
    if !result_path_body(frame, decl.body[:], true) || !paths.zero || !paths.allocated { return -1 }
    return slot
}

optional_text_value :: proc(frame: Result_Path_Frame, form: CST_Form) -> bool {
    paths := frame.proof.optional
    if form_is_owned_result_zero_value(form, .String) {
        paths.zero = true
        return true
    }
    head, call := form_head_symbol_text(form)
    if !call || len(form.items) < 2 || form.items[0].local_call { return false }
    e := frame.proof.e
    // An explicit allocator may have a different lifetime. Do not infer
    // ownership from a success flag, a local alias or a forwarded call.
    if (len(form.items) == 2 && (direct_string_clone(e, form) ||
        imported_interop_call_matches(e, head, "core:strings", "concatenate"))) ||
       ((head == "fmt.aprintf" || imported_interop_call_matches(e, head, "core:fmt", "aprintf")) &&
        first_keyword_arg_tail_start(form.items[1:]) < 0) {
        paths.allocated = true
        return true
    }
    return false
}

result_path_value :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string, index := 0, count := 1) -> bool {
    if frame.depth > 64 { return false }
    if frame.proof.mapcat_record { return count == 1 && mapcat_record_value(frame, form, ty) }
    if frame.proof.projection != nil { return projection_exit(frame, form, ty, index, count) }
    if frame.proof.named != nil { return named_result_value(frame, form, ty, index, count) }
    if frame.proof.nested_cleanup != nil {
        // Keep visiting other returns after an unknown branch so mixed
        // cleanup contracts are detected in either source order.
        if !nested_cleanup_value(frame, form, ty, index, count) { frame.proof.nested_cleanup.unknown = true }
        return true
    }
    if frame.proof.library_finish != nil {
        return library_view_result(frame, form, ty, count)
    }
    if frame.proof.try_storage != nil {
        valid := try_storage_value(frame, form, ty, index, count)
        if !valid && frame.proof.try_storage.mode == .Forwarded_Operation {
            // Continue looking for an operation in later branches, even
            // if an unrelated return already made this proof inconclusive.
            frame.proof.try_storage.unknown = true
            return true
        }
        return valid
    }
    if frame.proof.buffer != nil {
        return count == 1 && mapcat_buffer_value(frame, form, ty)
    }
    if frame.proof.optional != nil {
        return count == 1 && optional_text_value(frame, form)
    }
    if count == 1 && ty == "string" && result_text_literal(frame, form) { return true }
    if count == 1 && form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        local, found := result_path_lookup(frame, name)
        if !found && frame.proof.fixed_record && frame.key.parameters != 0 {
            // A checked by-value input can be embedded unchanged. Its
            // text has already been proven static at the calling site.
            fn := frame.key.decl
            for param, i in fn.params {
                if i >= 64 || param.name != name || param.ty != ty || ty == "string" { continue }
                return frame.key.parameters & (u64(1) << uint(i)) != 0 &&
                       !storage_has_opaque_code(fn.body[:]) &&
                       result_path_stable(frame, name, ty, fn.body[:])
            }
        }
        if !found || !result_path_stable(frame, name, ty, frame.key.decl.body[:]) { return false }
        outer := frame
        outer.depth += 1
        outer.locals = frame.locals[:local.scope]
        return result_path_value(outer, local.value, ty, local.index, local.count)
    }
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol ||
       form.items[0].local_call { return false }
    head := map_name(form.items[0].text)
    defer delete(head)
    if frame.proof.allow_copies && ty == "string" && count == 2 && index == 0 &&
       imported_interop_call_matches(frame.proof.e, head, "core:strings", "clone") {
        return true
    }
    if count == 1 && head == ty {
        if decl, found := find_struct_decl(frame.proof.e, ty); found {
            next := frame
            next.depth += 1
            return result_text_constructor(next, form, decl)
        }
    }
    decl, found := result_path_call(frame, form)
    if !found || result_dependency_count(decl) != count || result_dependency_type(decl, index) != ty {
        return false
    }
    key := Result_Dependency_Key{decl = decl, result_index = index}
    for param, i in decl.params {
        if i < 64 && param.ty == "string" && result_text_literal(frame, form.items[i+1]) {
            key.parameters |= u64(1) << uint(i)
        }
    }
    return result_path_proc(frame.proof, key, frame.depth+1)
}

// A helper that returns one of its arguments forwards the ownership
// of that actual argument. Different calls need not have the same owner.
result_forwarded_buffer :: proc(callee: ^Proc_Decl, form: CST_Form) -> (CST_Form, bool) {
    if len(callee.body) != 1 { return {}, false }
    value := reduction_forwarded_result(callee.body[0])
    positions := direct_argument_slots(callee, form.items[1:])
    defer delete(positions)
    for pos, slot in positions {
        if result_symbol_maps_to_name(value, callee.params[slot].name) { return form.items[pos], true }
    }
    return {}, false
}

// Peel identity calls before comparing a returned buffer with other
// names for the same storage. Each step visits a strict subexpression.
result_buffer_source :: proc(frame: Result_Path_Frame, form: CST_Form) -> CST_Form {
    value := form
    for {
        callee, found := result_path_callee(frame, value)
        if !found { break }
        record_view_dependency(frame.proof.e, callee.name)
        arg, forwarded := result_forwarded_buffer(callee, value)
        if !forwarded { break }
        value = arg
    }
    return value
}

// The result may have a second name with a scheduled delete. Check each
// alias before following the initializer into its narrower lexical scope.
result_buffer_stable :: proc(frame: Result_Path_Frame, local: Result_Path_Local, ty: string) -> bool {
    if local.count != 1 {
        return !local.cleanup && result_path_stable(frame, local.name, ty, frame.key.decl.body[:])
    }
    roots := make([]int, len(frame.locals))
    defer delete(roots)
    for candidate, i in frame.locals {
        roots[i] = i
        if candidate.count != 1 { continue }
        outer := frame
        outer.locals = frame.locals[:candidate.scope]
        value := result_buffer_source(outer, candidate.value)
        if value.kind != .Symbol { continue }
        name := map_name(value.text)
        defer delete(name)
        if base, found := result_path_lookup(outer, name); found && base.count == 1 {
            roots[i] = roots[base.scope]
        }
    }
    for candidate, i in frame.locals {
        if roots[i] != roots[local.scope] { continue }
        if candidate.cleanup || !result_path_stable(frame, candidate.name, ty, frame.key.decl.body[:]) {
            return false
        }
    }
    return true
}

// A descriptor passed by value still refers to the caller's storage.
// Check the selected formal slot, including named arguments, before a
// returned allocation can acquire another cleanup at its destination.
result_buffer_call_stable :: proc(frame: Result_Path_Frame, call: CST_Form, name: string, nested: bool) -> bool {
    // A local procedure value is checked against the borrowed callback
    // contract when it is bound. It has no global declaration to inspect.
    if call.kind != .List || len(call.items) < 2 || call.items[0].kind != .Symbol || call.items[0].local_call { return true }
    args := call.items[1:]
    for value, i in args {
        if !result_symbol_maps_to_name(result_buffer_source(frame, value), name) { continue }
        fn, found := result_path_callee(frame, call)
        if !found {
            head := map_name(call.items[0].text)
            defer delete(head)
            // Local procedure values borrow their by-value inputs.
            if result_path_shadowed(frame, head) { return true }
            if _, group := find_overload_decl(frame.proof.e, head); !group { return true }
            // Bindings outside the inspected return path can change the
            // selected overload. Never substitute an outer type for them.
            if nested { return false }
            fn = result_path_overload(frame, head, args)
            if fn == nil { return false }
        }
        arg := call_argument(selected_arguments(fn, args, frame.proof.e), i)
        if arg.decl == nil { continue }
        record_view_dependency(frame.proof.e, fn.name)
        effect := argument_storage(frame.proof.e, arg)
        if effect.kind == .Read || effect.kind == .Write_Elements { continue }
        if effect.kind != .Unknown { return false }
        // A pure identity only introduces another alias, checked at its
        // use. An unused parameter cannot affect storage. Other unresolved
        // native buffer uses are insufficient evidence for a second owner.
        param := fn.params[arg.slot]
        ty := native_array_type(frame.proof.e, param.ty)
        if !type_text_is_dynamic_array(ty) && !type_text_is_slice(ty) { continue }
        if len(fn.body) == 0 || storage_has_opaque_code(fn.body[:]) { return false }
        if len(fn.body) == 1 && result_symbol_maps_to_name(reduction_forwarded_result(fn.body[0]), param.name) { continue }
        for stmt in fn.body {
            if record_mentions(stmt, param.name) { return false }
        }
    }
    return true
}

// Aliases in a side expression are out of scope at the return. Check
// each alias from its introduction through later initializers and uses.
result_buffer_let_stable :: proc(frame: Result_Path_Frame, form: CST_Form, name, ty: string) -> bool {
    bindings, _, parsed := parse_let_bindings(form.items[1])
    defer delete(bindings)
    if !parsed { return false }
    aliases: [dynamic]string
    defer delete(aliases)
    append(&aliases, name)
    inner := frame
    locals: [dynamic]Result_Path_Local
    defer delete(locals)
    append(&locals, ..frame.locals)
    for b in bindings {
        source := result_buffer_source(inner, b.value)
        aliased := false
        for alias in aliases {
            if !result_path_stable(inner, alias, ty, []CST_Form{b.value}, true) { return false }
            if result_symbol_maps_to_name(source, alias) { aliased = true }
        }
        if aliased {
            if b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup { return false }
            if b.name != "" && !contains_text(aliases[:], b.name) { append(&aliases, b.name) }
        }
        // The initializer sees the old scope. Its binding shadows a
        // package procedure in subsequent initializers and the body.
        names := []string{b.name}
        if b.is_destructure || b.is_result_binding { names = b.pattern[:] }
        scope := len(locals)
        for local, i in names {
            append(&locals, Result_Path_Local{name = local, ty = b.ty, value = b.value,
                                               index = i, count = len(names), scope = scope})
        }
        inner.locals = locals[:]
    }
    for alias in aliases {
        if !result_path_stable(inner, alias, ty, form.items[2:], true) { return false }
    }
    return true
}

// A write to the result, its text or its backing storage invalidates the
// original proof. Replacing an independent nested record is safe only when
// its own constructor or factory satisfies the same obligation.
result_path_stable :: proc(
    frame: Result_Path_Frame, name, ty: string, forms: []CST_Form, nested := false,
) -> bool {
    // A protocol receiver can lend one slice field while the surrounding
    // record follows its own result-path proof. Check by-value buffer
    // calls only for the descriptor being tracked.
    actual := native_array_type(frame.proof.e, ty)
    buffer := (type_text_is_dynamic_array(actual) || type_text_is_slice(actual)) &&
              (frame.proof.buffer != nil || frame.proof.try_storage != nil || frame.proof.nested_cleanup != nil)
    for form in forms {
        if form.kind == .Symbol && strings.has_prefix(form.text, "&") {
            root := map_name(proc_literal_capture_root(form.text[1:]))
            defer delete(root)
            if root == name { return false }
        }
        if len(form.items) == 0 { continue }
        head, _ := form_head_symbol_text(form)
        if head == "quote" || head == "quasiquote" { continue }
        if buffer && !result_buffer_call_stable(frame, form, name, nested) { return false }
        // A native append may reallocate the buffer, but the same local
        // still owns it. Check the arguments for other address escapes.
        if frame.proof.try_storage != nil && head == "append" &&
           !form.items[0].local_call && len(form.items) >= 3 &&
           form.items[1].kind == .Symbol && strings.has_prefix(form.items[1].text, "&") {
            if !result_path_stable(frame, name, ty, form.items[2:], nested) { return false }
            continue
        }
        if (head == "set!" || head == "mut!" || head == "addr" || head == "mut" || head == "delete") && len(form.items) >= 2 {
            if frame.proof.buffer != nil && head == "set!" && len(form.items) == 3 &&
               result_symbol_maps_to_name(form.items[2], name) { return false }
            target := form.items[1]
            if target.kind == .Symbol {
                mapped := map_name(target.text)
                defer delete(mapped)
                if mapped == name {
                    if frame.proof.named != nil && head == "set!" { frame.proof.named.origin.changed = target.text }
                    return false
                }
                if dot := strings.index(mapped, "."); dot > 0 && mapped[:dot] == name {
                    if head != "set!" || len(form.items) != 3 { return false }
                    decl, found := find_struct_decl(frame.proof.e, ty)
                    if !found { return false }
                    field, ok := find_struct_field(decl, mapped[dot+1:])
                    if !ok { return false }
                    if !type_text_is_plain_value_scalar(field.ty) {
                        if _, nested := find_struct_decl(frame.proof.e, field.ty); !nested { return false }
                        if form.items[2].kind != .List || result_dependency_name(form.items[2], []string{name}) { return false }
                        next := frame
                        next.depth += 1
                        if !result_path_value(next, form.items[2], field.ty) { return false }
                    }
                }
            } else if result_dependency_name(target, []string{name}) {
                // Filling an allocated slot does not replace its buffer.
                if (frame.proof.buffer == nil && frame.proof.try_storage == nil) || head != "set!" || len(target.items) != 3 ||
                   decl_head_name(target) != "__kvist_index" ||
                   !result_symbol_maps_to_name(target.items[1], name) { return false }
            }
        }
        inner := nested
        switch head {
        case "fn", "for", "loop", "match", "type-case": inner = true
        case "let":
            // The bindings of the enclosing let are already in the
            // return frame. Other lets introduce new lexical scopes.
            inner = true
            for local in frame.locals {
                if len(local.body) > 0 && len(form.items) > 2 && &local.body[0] == &form.items[2] {
                    inner = nested
                    break
                }
            }
            if buffer && inner && len(form.items) > 2 && record_mentions(form, name) {
                if !result_buffer_let_stable(frame, form, name, ty) { return false }
                continue
            }
        }
        if !result_path_stable(frame, name, ty, form.items[:], inner) { return false }
    }
    return true
}

result_text_constructor :: proc(frame: Result_Path_Frame, form: CST_Form, decl: ^Struct_Decl) -> bool {
    e := frame.proof.e
    values := make(map[string]CST_Form)
    defer delete(values)
    owners: [dynamic]string
    defer delete_string_slice(&owners)
    named := struct_args_use_named_fields(form.items[1:])
    for arg, i in form.items[1:] {
        if named && i%2 == 0 { continue }
        field, ok := ownership_ir_struct_field_for_call_arg(e, form, i+1)
        if !ok { return false }
        values[field.name] = arg
        if type_text_is_managed_value(e, field.ty) && arg.kind == .Symbol {
            append(&owners, map_name(arg.text))
        }
    }
    for field in decl.fields {
        if type_text_is_managed_value(e, field.ty) || type_text_is_plain_value_scalar(field.ty) { continue }
        if frame.proof.fixed_record && (opaque_handle_type(e, field.ty) || type_text_is_plain_value(e, field.ty)) { continue }
        value, given := values[field.name]
        if !given {
            if !field.has_default { continue }
            return false
        }
        if field.ty == "string" && result_text_view(frame, value, owners[:]) { continue }
        if !result_path_value(frame, value, field.ty) { return false }
    }
    return true
}

// Recognize a thin getter by its runtime borrowing contract, never by the
// source package or function name. A Data lookup borrows from its receiver.
result_text_view :: proc(frame: Result_Path_Frame, form: CST_Form, owners: []string) -> bool {
    if len(owners) == 0 { return false }
    if form.kind == .Symbol {
        // Copying a text field between records must also copy the first
        // record's direct Data backing fields.
        name := map_name(form.text)
        defer delete(name)
        dot := strings.index(name, ".")
        if dot <= 0 { return false }
        root := name[:dot]
        local, found := result_path_lookup(frame, root)
        if !found || local.count != 1 { return false }
        outer := frame
        outer.locals = frame.locals[:local.scope]
        producer, called := result_path_call(outer, local.value)
        if !called { return false }
        ty := result_dependency_type(producer, 0)
        decl, known := find_struct_decl(frame.proof.e, ty)
        if !known { return false }
        backed := false
        for field in decl.fields {
            if !type_text_is_managed_value(frame.proof.e, field.ty) { continue }
            if !contains_text(owners, fmt.tprintf("%s.%s", root, field.name)) { return false }
            backed = true
        }
        return backed && result_path_value(frame, CST_Form{kind = .Symbol, text = root}, ty)
    }
    getter, called := result_path_call(frame, form)
    if !called || len(getter.params) != 1 || getter.params[0].ty != "Data" ||
       len(getter.body) != 1 || known_odin_call_lifetime(getter.body[0]) != .Borrowed ||
       len(getter.body[0].items) != 3 ||
       !result_symbol_maps_to_name(getter.body[0].items[2], getter.params[0].name) { return false }
    owner := form.items[1]
    if owner.kind == .List {
        lookup, found := result_path_call(frame, owner)
        if !found || len(lookup.body) != 1 || len(lookup.params) != 2 ||
           lookup.params[0].ty != "Data" || result_dependency_type(lookup, 0) != "Data" { return false }
        body := lookup.body[0]
        if len(body.items) != 3 || !is_symbol(body.items[0], "odin-get") ||
           !result_symbol_maps_to_name(body.items[1], lookup.params[0].name) { return false }
        owner = owner.items[1]
    }
    if owner.kind != .Symbol { return false }
    name := map_name(owner.text)
    defer delete(name)
    if !contains_text(owners, name) { return false }
    // Both uses must name an actual Data value. Lifting native text into
    // Data independently at the two argument sites would create two owners.
    if local, found := result_path_lookup(frame, name); found { return local.ty == "Data" }
    for param in frame.key.decl.params {
        if param.name == name { return param.ty == "Data" }
    }
    return false
}
