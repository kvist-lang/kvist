package kvist

// A split owns a slice of descriptors. The bytes of each part still
// belong to the first argument, never to the separator or limit.
// Restrict automatic delete to the default allocator and positional calls.
mapcat_string_split :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if form.kind != .List || len(form.items) < 2 || form.items[0].kind != .Symbol ||
       form.items[0].local_call { return false }
    head := map_name(form.items[0].text)
    defer delete(head)
    _, member, ok := imported_interop_call_parts(head)
    if !ok { return false }
    arity: int
    switch member {
    case "split", "split_after", "split_lines_n", "split_lines_after_n": arity = 2
    case "split_n", "split_after_n": arity = 3
    case "split_lines", "split_lines_after": arity = 1
    case: return false
    }
    return len(form.items) == arity + 1 && first_keyword_arg_tail_start(form.items[1:]) < 0 &&
           imported_interop_call_matches(e, head, "core:strings", member)
}

// Collect facts across all paths. An unknown leaf prevents cleanup even
// if the other arm returns a fresh buffer. A real nil needs no special arm.
Mapcat_Buffer_Paths :: struct {
    allocated: bool,
    unknown: bool,
}

// A helper that returns one of its arguments forwards the ownership
// of that actual argument. Different calls need not have the same owner.
mapcat_forwarded_buffer :: proc(callee: ^Proc_Decl, form: CST_Form) -> (CST_Form, bool) {
    if len(callee.body) != 1 { return {}, false }
    value := reduction_forwarded_result(callee.body[0])
    for param, i in callee.params {
        if result_symbol_maps_to_name(value, param.name) { return form.items[i+1], true }
    }
    return {}, false
}

// The result may have a second name with a scheduled delete. Check each
// alias before following the initializer into its narrower lexical scope.
mapcat_buffer_stable :: proc(frame: Result_Path_Frame, local: Result_Path_Local, ty: string) -> bool {
    roots := make([]int, len(frame.locals))
    defer delete(roots)
    for candidate, i in frame.locals {
        roots[i] = i
        if candidate.count != 1 { continue }
        value := candidate.value
        outer := frame
        outer.locals = frame.locals[:candidate.scope]
        if callee, found := result_path_call(outer, value); found {
            if arg, forwarded := mapcat_forwarded_buffer(callee, value); forwarded { value = arg }
        }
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

mapcat_buffer_value :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string) -> bool {
    paths := frame.proof.buffer
    if form_is_owned_result_zero_value(form, .Slice) { return true }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        if local, found := result_path_lookup(frame, name); found && local.count == 1 {
            if !mapcat_buffer_stable(frame, local, ty) {
                paths.unknown = true
            }
            outer := frame
            outer.locals = frame.locals[:local.scope]
            outer.depth += 1
            return result_path_returns(outer, local.value, true)
        }
    }
    e := frame.proof.e
    if ty == "[]string" && mapcat_string_split(e, form) {
        name := map_name(form.items[0].text)
        defer delete(name)
        alias, _, _ := imported_interop_call_parts(name)
        _, shadowed := result_path_lookup(frame, alias)
        for p in frame.key.decl.params {
            if p.name == alias { shadowed = true }
        }
        if !shadowed {
            paths.allocated = true
            return true
        }
    }
    head := decl_head_name(form)
    if head == "make" && len(form.items) == 3 {
        target, _, valid := parse_type_text(form.items[1])
        defer delete(target)
        if valid && target == ty {
            elem, array := collection_element_type(ty)
            if array && type_text_is_plain_value(e, elem) {
                paths.allocated = true
                return true
            }
        }
    }
    if type_text_is_dynamic_array(ty) && form_is_owned_constructor_result(form) {
        elem, array := collection_element_type(ty)
        if array && type_text_is_plain_value(e, elem) {
            paths.allocated = true
            return true
        }
    }
    if callee, found := result_path_call(frame, form); found && callee.returns.kind == .Single {
        if arg, forwarded := mapcat_forwarded_buffer(callee, form); forwarded {
            return result_path_returns(frame, arg, true)
        }
        if callee.returns.single_ty == ty {
            return result_path_proc(frame.proof, {decl = callee}, frame.depth+1)
        }
    }
    paths.unknown = true
    // A window into a fresh buffer cannot be deleted as the original.
    // Recognize the hidden allocation even when its base is a local.
    if (head == "slice" || head == "odin-slice" || head == "__kvist_slice") && len(form.items) > 1 {
        return result_path_returns(frame, form.items[1], true)
    }
    return true
}

mapcat_buffer_cleanup :: proc(
    e: ^Emitter, callback: CST_Form, ty: string,
) -> (cleanup: bool, err: Compile_Error, ok: bool) {
    is_dynamic := type_text_is_dynamic_array(ty)
    if !is_dynamic && !type_text_is_slice(ty) { return false, {}, true }
    decl: ^Proc_Decl
    literal: Proc_Decl
    if callback.kind == .Symbol {
        name := map_name(callback.text)
        defer delete(name)
        decl, _ = find_proc_decl(e, name)
    } else if fn, _, parsed := parse_proc_literal_form(callback); parsed {
        literal = {params = fn.params, returns = fn.returns, body = fn.body}
        decl = &literal
    }
    if decl != nil {
        paths: Mapcat_Buffer_Paths
        proof := Result_Path_Proof{e = e, seen = make(map[Result_Dependency_Key]bool), buffer = &paths}
        defer delete(proof.seen)
        complete := result_path_proc(&proof, {decl = decl})
        if paths.allocated {
            if complete && !paths.unknown { return true, {}, true }
            return false, {
                message = "mapcat cannot clean up this callback safely. Return a whole fresh buffer on every non-nil path or only borrowed slices",
                span = callback.span,
            }, false
        }
    }
    if is_dynamic {
        return false, {
            message = "mapcat requires a provably owned dynamic array, a borrowed slice or a fixed array",
            span = callback.span,
        }, false
    }
    return false, {}, true
}
