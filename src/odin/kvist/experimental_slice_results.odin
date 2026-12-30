package kvist

import "core:fmt"

// Protocol slices have an implementation-specific lifetime. Resolve once
// the receiver is concrete, including in a separately emitted initializer.
operation_slice_binding :: proc(e: ^Emitter, b: Binding) -> (int, Result_Lifecycle_Kind) {
    when EXPERIMENTAL_EXTENSIONS {
        if len(b.pattern) < 2 || decl_head_name(b.value) == "" { return -1, .Unknown }
        decl, found := named_result_call_decl(e, b.value)
        if !found || len(decl.returns.named) != len(b.pattern) { return -1, .Unknown }
        for result, i in decl.returns.named {
            if !type_text_is_slice(result.ty) { continue }
            if concrete, ok := managed_proc_specialization_for_args(e, decl, b.value.items[1:]); ok {
                decl = concrete
            }
            kind := try_storage_slot(e, decl, i, .Forwarded_Operation)
            if kind != .Unknown { return i, kind }
        }
    }
    return -1, .Unknown
}

// Follow the value of a let or branch as well as explicit cleanup inside
// it. An expression that only reads the slice, e.g. (make []byte (len xs)),
// creates no alias. A single borrowed alternative forbids cleanup.
borrowed_slice_cleanup :: proc(
    e: ^Emitter, remaining: []Binding, body: []CST_Form, borrowed: []string,
) -> (site: Span, cleanup, aliases: bool) {
    names: [dynamic]string
    defer delete(names)
    append(&names, ..borrowed)
    for b in remaining {
        location, found, view := borrowed_slice_form_cleanup(e, b.value, names[:])
        if found { return location, true, false }
        if view && (b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup) {
            return b.value.span, true, false
        }
        declared: [dynamic]string
        defer delete(declared)
        binding_declared_names_append(b, &declared)
        for name in declared { binding_names_remove(&names, name) }
        if view && !is_discard_binding_name(b.name) { binding_names_append_unique(&names, b.name) }
        if len(names) == 0 { return }
    }
    for item in body {
        site, cleanup, aliases = borrowed_slice_form_cleanup(e, item, names[:])
        if cleanup { return }
    }
    return
}

borrowed_slice_form_cleanup :: proc(
    e: ^Emitter, form: CST_Form, names: []string,
) -> (site: Span, cleanup, aliases: bool) {
    if form.kind == .Symbol { return {}, false, borrowed_name_tracked(form, names) }
    if len(form.items) == 0 { return }
    head := decl_head_name(form)
    switch head {
    case "quote", "quasiquote", "fn": return
    case "let":
        if len(form.items) < 3 { return }
        bindings, _, ok := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if ok { return borrowed_slice_cleanup(e, bindings[:], form.items[2:], names) }
    }
    for name in names {
        if form_is_delete_of_name(e, form, name) { return form.span, true, false }
    }
    for arg, i in form.items {
        location, found, view := borrowed_slice_form_cleanup(e, arg, names)
        if found { return location, true, false }
        if i == 0 || !view { continue }
        if head == "delete" || call_arg_targets_owned_param(e, form, i) { return arg.span, true, false }
        switch head {
        case "__kvist_slice", "odin-slice": aliases = aliases || i == 1
        case "if": aliases = aliases || i >= 2
        case "do", "block": aliases = aliases || i == len(form.items)-1
        case "case", "type-case", "match":
            aliases = aliases || (i >= 3 && (i%2 == 1 || i == len(form.items)-1))
        case "cond": aliases = aliases || i%2 == 0
        }
    }
    return
}

validate_slice_binding :: proc(e: ^Emitter, b: Binding, later: []Binding, body: []CST_Form) -> (Compile_Error, bool) {
    i, kind := operation_slice_binding(e, b)
    name := b.name
    if i >= 0 {
        name = b.pattern[i]
    } else if EXPERIMENTAL_EXTENSIONS && decl_head_name(b.value) == "let" && len(b.pattern) == 0 {
        lifecycle, known := infer_result_lifecycle(e, b.value, 0, 1)
        defer result_lifecycle_delete(&lifecycle)
        if known && lifecycle.operation_slice { kind = lifecycle.kind }
    }
    if kind == .Borrowed {
        site := b.value.span
        cleanup := binding_has_explicit_cleanup_for_name(b, name)
        if !cleanup && !is_discard_binding_name(name) {
            site, cleanup, _ = borrowed_slice_cleanup(e, later, body, []string{name})
        }
        if cleanup {
            return {message = "cannot attach cleanup to a borrowed protocol slice. Keep the input owner alive", span = site}, false
        }
    } else if kind == .Owned_Delete && b.or_modifier == "or-return" {
        return {message = ":or-return cannot overwrite an owned protocol slice safely. Use try or return the results explicitly", span = b.value.span}, false
    }
    return {}, true
}

// A view can cross a procedure boundary only while the caller still owns
// the backing storage. Follow lexical aliases, never a local constructor.
slice_input_survives_return :: proc(frame: Result_Path_Frame, value: CST_Form) -> bool {
    if value.kind != .Symbol || frame.depth > 64 { return false }
    name := map_name(value.text)
    defer delete(name)
    if local, ok := result_path_lookup(frame, name); ok {
        if local.cleanup || local.count != 1 || !result_path_stable(frame, name, local.ty, frame.key.decl.body[:]) { return false }
        outer := frame
        outer.locals = frame.locals[:local.scope]
        outer.depth += 1
        return slice_input_survives_return(outer, local.value)
    }
    for param in frame.key.decl.params {
        if param.name == name && param.ownership != .Owned {
            return result_path_stable(frame, name, param.ty, frame.key.decl.body[:])
        }
    }
    return false
}

slice_call_inputs_survive_return :: proc(frame: Result_Path_Frame, form: CST_Form, callee: ^Proc_Decl) -> bool {
    if len(callee.params)+1 != len(form.items) { return false }
    for param, i in callee.params {
        if type_text_is_plain_value(frame.proof.e, param.ty) { continue }
        if !slice_input_survives_return(frame, form.items[i+1]) { return false }
    }
    return true
}

validate_forwarded_slices :: proc(e: ^Emitter, decl: ^Proc_Decl, site: Span) -> (Compile_Error, bool) {
    if decl.operation_slice != .Unknown || len(decl.returns.named) < 2 { return {}, true }
    // An ordinary wrapper can duplicate the adapter's one buffer into
    // two named slots. Independent slot proofs would schedule two deletes.
    slices := 0
    for slot in decl.returns.named {
        if type_text_is_slice(slot.ty) { slices += 1 }
    }
    for slot, i in decl.returns.named {
        if !type_text_is_slice(slot.ty) { continue }
        operation := false
        kind := try_storage_slot(e, decl, i, .Forwarded_Operation, &operation)
        if operation && slices > 1 {
            location := site
            if location.end == 0 && len(decl.body) > 0 { location = decl.body[0].span }
            return {message = "cannot forward a protocol slice alongside another slice. Return one buffer and its bounds", span = location}, false
        }
        if operation && kind == .Unknown {
            return {message = fmt.tprintf("cannot prove slice ownership for %s in %s. Return fresh storage or a stable input view on every path", slot.name, decl.name), span = site}, false
        }
    }
    return {}, true
}
