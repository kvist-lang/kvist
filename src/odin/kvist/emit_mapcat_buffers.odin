package kvist

import "core:fmt"
import "core:strings"

// A split owns a slice of descriptors. The bytes of each part still
// belong to the first argument, never to the separator or limit.
// Restrict automatic delete to the default allocator and positional calls.
native_string_split_call :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if form.kind != .List || len(form.items) < 2 || form.items[0].kind != .Symbol ||
       form.items[0].local_call { return false }
    head := map_name(form.items[0].text)
    defer delete(head)
    alias, member, ok := imported_interop_call_parts(head)
    if !ok || e == nil { return false }
    if _, local := lookup_local_type(e, alias); local { return false }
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

// Only plain elements are independent after a shallow clone. Match
// the default allocator on the actual Odin package, including aliases.
native_plain_slice_clone :: proc(e: ^Emitter, form: CST_Form, ty: string) -> bool {
    if !type_text_is_slice(ty) || len(form.items) != 2 || form.items[0].local_call { return false }
    head := decl_head_name(form)
    alias, member, ok := imported_interop_call_parts(head)
    if !ok || member != "clone" || !imported_interop_call_matches(e, head, "core:slice", member) { return false }
    mapped := map_name(alias)
    defer delete(mapped)
    if _, local := lookup_local_type(e, mapped); local { return false }
    elem, known := collection_element_type(ty)
    return known && type_text_is_plain_value(e, elem)
}

// Reading an element copies a descriptor, so the temporary array may
// be released immediately. The text still borrows the first split argument.
native_split_projection :: proc(e: ^Emitter, form: CST_Form) -> bool {
    return len(form.items) == 3 &&
           (decl_head_name(form) == "odin-get" || decl_head_name(form) == "__kvist_index") &&
           native_string_split_call(e, form.items[1])
}

// An ordinary call keeps the split and the index at their original
// evaluation sites, even inside a short-circuit expression or a loop.
emit_split_projection :: proc(e: ^Emitter, target, index: string) -> string {
    if e.features != nil { e.features.core_split_part = true }
    return emit_call_text("kvist_split_part", []string{target, "context.allocator", index})
}

// Collect facts across all paths. An unknown leaf prevents cleanup even
// if the other arm returns a fresh buffer. A real nil needs no special arm.
Mapcat_Buffer_Paths :: struct {
    allocated: bool,
    unsupported_element: bool,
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
    e := frame.proof.e
    ty := resolved_zero_type_text(e, ty, preserve_distinct = true)
    if form_is_owned_result_zero_value(form, .Slice) { return true }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        if local, found := result_path_lookup(frame, name); found && local.count == 1 {
            // A slot write can change the backing of a copied field even
            // when the local still owns its original array.
            if elem, array := dynamic_array_element_type(ty); array && !type_text_is_plain_value(e, elem) &&
               !mapcat_record_local_stable(frame, local, ty) {
                paths.unknown = true
                return true
            }
            if !mapcat_buffer_stable(frame, local, ty) {
                paths.unknown = true
            }
            outer := frame
            outer.locals = frame.locals[:local.scope]
            outer.depth += 1
            return result_path_returns(outer, local.value, true)
        }
    }
    if (ty == "[]string" && native_string_split_call(e, form)) || native_plain_slice_clone(e, form, ty) {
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
        if valid && native_array_type(e, target) == ty {
            elem, array := collection_element_type(ty)
            // The descriptor array from make([]string, n) has the
            // same lifetime as strings.split's result. Neither owns the
            // strings' bytes. Other non-plain items may need deep cleanup.
            paths.allocated = true
            if !array || (elem != "string" && !type_text_is_plain_value(e, elem)) {
                paths.unsupported_element = true
            }
            return true
        }
    }
    if type_text_is_dynamic_array(ty) && form_is_owned_constructor_result(form, e) {
        elem, array := collection_element_type(ty)
        if array && (type_text_is_plain_value(e, elem) || mapcat_record_literal(frame, form, elem)) {
            paths.allocated = true
            return true
        }
    }
    if callee, found := result_path_call(frame, form); found && callee.returns.kind == .Single {
        record_view_dependency(e, callee.name)
        if arg, forwarded := mapcat_forwarded_buffer(callee, form); forwarded {
            return result_path_returns(frame, arg, true)
        }
        if resolved_zero_type_text(e, callee.returns.single_ty, preserve_distinct = true) == ty {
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

// Both mapcat and the native projections need a proof for slot zero.
// A successful projection transfers the buffer. A miss discards it.
callback_buffer_paths :: proc(e: ^Emitter, decl: ^Proc_Decl) -> (paths: Mapcat_Buffer_Paths, complete: bool) {
    if decl.name != "" { record_view_dependency(e, decl.name) }
    proof := Result_Path_Proof{e = e, seen = make(map[Result_Dependency_Key]bool), buffer = &paths}
    defer delete(proof.seen)
    // A unary callback borrows its input. Helpers must establish their
    // own argument provenance before forwarding any descriptor.
    key := Result_Dependency_Key{decl = decl}
    if len(decl.params) == 1 { key.parameters = 1 }
    complete = result_path_proc(&proof, key)
    return
}

// Only an independent dynamic buffer with plain elements can be discarded
// by a projection. Borrowed or mixed results remain the callback's concern.
projection_owns_buffer :: proc(e: ^Emitter, decl: ^Proc_Decl) -> bool {
    if decl == nil || len(decl.returns.named) != 2 || decl.returns.named[1].ty != "bool" { return false }
    ty := decl.returns.named[0].ty
    return type_text_is_dynamic_array(ty) && mapped_projection_owns_buffer(e, decl, ty)
}

// A mapped copy can be a fresh dynamic array or a whole make([]T, n).
// A slice of the input is never a new owner, even if it starts at zero.
mapped_projection_owns_buffer :: proc(e: ^Emitter, decl: ^Proc_Decl, ty: string) -> bool {
    if decl == nil || len(decl.body) == 0 || (!type_text_is_dynamic_array(ty) && !type_text_is_slice(ty)) { return false }
    element, array := collection_element_type(ty)
    if !array || !type_text_is_plain_value(e, element) { return false }
    paths, complete := callback_buffer_paths(e, decl)
    return complete && paths.allocated && !paths.unknown && !paths.unsupported_element
}

// Only a slice or a record carrying one slice and otherwise plain
// values is known to lose the original owner. A record with its own
// dynamic-array field may explicitly transfer ownership instead.
projection_view_type :: proc(e: ^Emitter, ty: string) -> bool {
    if type_text_is_slice(ty) { return true }
    record, known := find_struct_decl(e, ty)
    if !known { return false }
    slices := 0
    for field in record.fields {
        if type_text_is_slice(field.ty) { slices += 1 }
        else if !type_text_is_plain_value(e, field.ty) { return false }
    }
    return slices == 1
}

mapped_projection_view :: proc(e: ^Emitter, decl: ^Proc_Decl, ty: string, callback: CST_Form) -> bool {
    if !projection_view_type(e, ty) { return false }
    if _, selector := field_from_selector(callback); selector { return true }
    if decl == nil || len(decl.params) == 0 || len(decl.params) > 64 { return false }
    query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State), projected = true, trace_views = true}
    defer delete(query.states)
    mask := u64(1) << uint(len(decl.params)-1)
    return result_dependency_proc(e, decl, 0, mask, &query, 0) && !query.uncertain
}

// Returning the entire slice can hand off a fresh allocation. Check
// both arms for a direct window even when the first arm forwards it.
projection_returns_window :: proc(form: CST_Form, name: string) -> bool {
    switch decl_head_name(form) {
    case "if":
        if len(form.items) < 3 { return false }
        for arm in form.items[2:] {
            if projection_returns_window(arm, name) { return true }
        }
    case "return", "reduced", "do", "block":
        return len(form.items) > 1 && projection_returns_window(form.items[len(form.items)-1], name)
    case "slice", "odin-slice", "__kvist_slice":
        return len(form.items) > 1 && !native_slice_is_complete(form) &&
               result_symbol_maps_to_name(form.items[1], name)
    }
    return false
}

// A non-scalar accumulator can preserve its previous value, keep a
// temporary view or receive an independent copy. Follow the reducer's
// item separately from its accumulator, including through reduced.
// A whole owned buffer may also become the accumulator itself.
projection_fold_cleanup :: proc(
    e: ^Emitter, reducer: CST_Form, acc, item: string, view: bool,
) -> (independent: bool, issue: Compile_Error) {
    if !view && item != acc && !projection_view_type(e, acc) {
        return false, {}
    }
    fn: Proc_Literal
    if reducer.kind == .Symbol {
        name := map_name(reducer.text)
        defer delete(name)
        decl, found := find_proc_decl(e, name)
        if !found || decl == nil { return false, {} }
        record_view_dependency(e, decl.name)
        fn = {params = decl.params, body = decl.body, returns = decl.returns}
    } else {
        parsed: bool
        fn, _, parsed = parse_proc_literal_form(reducer)
        if !parsed { return false, {} }
    }
    if len(fn.body) == 0 || len(fn.params) != 2 || fn.params[0].ty != acc ||
       fn.params[1].ty != item || fn.returns.kind != .Single || fn.returns.single_ty != acc {
        return false, {}
    }
    scope := proc_literal_emitter(e, fn.returns)
    defer strings.builder_destroy(&scope.builder)
    defer delete(scope.local_types)
    scope.checked_bodies = e.checked_bodies
    if reducer.kind != .Symbol { append(&scope.local_types, ..e.local_types[:]) }
    for p in fn.params { bind_local_type(&scope, p.name, p.ty) }
    frame := Scratch_Frame{params = fn.params[:]}
    budget := 1024
    for stmt in fn.body {
        if err := scratch_stores(&scope, &frame, stmt, {fn.params[1].name}, nil, &budget, 0); err.message != "" {
            return false, {message = "cannot save a view of a temporary projected row outside the reducer. Copy the elements first", span = reducer.span}
        }
    }
    if budget <= 0 { return false, {} }
    query := Result_Dependency_Query{
        states = make(map[Result_Dependency_Key]Result_Dependency_State),
        projected = true, trace_views = true, reduced = reducer.kind == .List,
    }
    defer delete(query.states)
    keeps := result_dependency_body(&scope, fn.body[:], {fn.params[1].name}, acc, 0, 1, &query, 0)
    if query.uncertain { return false, {} }
    if keeps && !view && item == acc &&
       !projection_returns_window(fn.body[len(fn.body)-1], fn.params[1].name) {
        // A fresh whole slice has the same shape as a borrowed view.
        // Preserve the caller's handoff when forwarding that owner.
        return false, {}
    }
    if keeps {
        return false, {message = "cannot keep a view of a temporary projected row in the accumulator. Copy the elements or reduce a caller-owned source", span = reducer.span}
    }
    return true, {}
}

// A [value, bool] signature does not promise to discard the rejected
// value. Require every use of this parameter to bind the pair directly
// and inspect its value only under the original success flag. Forwarding,
// modifying the flag or handling a rejected value defeats this proof.
projection_uses_guarded_value :: proc(pair: CST_Form, body: []CST_Form, callback: string) -> bool {
    if pair.kind != .Vector || len(pair.items) != 2 || pair.items[0].kind != .Symbol ||
       pair.items[1].kind != .Symbol || record_mentions(pair, callback) { return false }
    value, flag := map_name(pair.items[0].text), map_name(pair.items[1].text)
    defer delete(value)
    defer delete(flag)
    if value == flag || value == "_" || flag == "_" { return false }
    guarded := false
    for stmt in body {
        if record_mentions(stmt, callback) { return false }
        if decl_head_name(stmt) == "if" && len(stmt.items) == 4 && !stmt.items[0].local_call &&
           result_symbol_maps_to_name(stmt.items[1], flag) {
            hit, miss := stmt.items[2], stmt.items[3]
            if record_mentions(miss, value) || record_mentions(miss, flag) || record_mentions(hit, flag) { return false }
            guarded = guarded || record_mentions(hit, value)
        } else if record_mentions(stmt, value) || record_mentions(stmt, flag) { return false }
    }
    return guarded
}

projection_checks_hits :: proc(form: CST_Form, callback: string, checked: ^bool) -> bool {
    if form.kind == .Symbol { return !record_mentions(form, callback) }
    if decl_head_name(form) == "let" && len(form.items) >= 3 && form.items[1].kind == .Vector &&
       len(form.items[1].items) == 2 {
        pair, call := form.items[1].items[0], form.items[1].items[1]
        if call.kind == .List && len(call.items) > 0 && result_symbol_maps_to_name(call.items[0], callback) {
            for arg in call.items[1:] { if record_mentions(arg, callback) { return false } }
            if !projection_uses_guarded_value(pair, form.items[2:], callback) { return false }
            checked^ = true
            return true
        }
    }
    for child in form.items {
        if !projection_checks_hits(child, callback, checked) { return false }
    }
    return true
}

projection_discards_misses :: proc(e: ^Emitter, contract: Collection_Contract) -> bool {
    consumer := contract.decl
    record_view_dependency(e, consumer.name)
    if storage_has_opaque_code(consumer.body[:]) { return false }
    callback := extension_type_name(consumer.params[contract.callback].name)
    checked := false
    for stmt in consumer.body {
        if !projection_checks_hits(stmt, callback, &checked) { return false }
    }
    return checked
}

// Two callbacks with the same signature can disagree about ownership.
// Adapt the static callback at this use, never the shared reduction body.
projection_callback_text :: proc(
    e: ^Emitter, paths: []Collection_Contract, idx: int, arg: CST_Form, text: string, captures: []string = nil,
) -> string {
    if arg.local_call { return text }
    // Several receiver paths can end at the same formal callback. Its
    // signature and guarded uses are shared, so adapt the argument once.
    contract: Collection_Contract
    for path in paths {
        if path.callback == idx && path.outputs == 2 &&
           (path.result == .Projection || path.result == .Optional_Projection) {
            contract = path
            break
        }
    }
    if contract.decl == nil { return text }
    decl: ^Proc_Decl
    literal: Proc_Decl
    if arg.kind == .Symbol {
        if _, local := lookup_local_type(e, text); local { return text }
        decl, _ = find_proc_decl(e, text)
    } else if decl_head_name(arg) == "fn" {
        fn, _, parsed := parse_proc_literal_form(arg)
        if !parsed { return text }
        literal = {params = fn.params, returns = fn.returns, body = fn.body}
        decl = &literal
    }
    if decl == nil || len(decl.params) != contract.arity || !projection_owns_buffer(e, decl) ||
       !projection_discards_misses(e, contract) { return text }
    ty := decl.returns.named[0].ty

    // Captured values precede the ordinary callback parameters in Odin.
    params, args: strings.Builder
    defer strings.builder_destroy(&params)
    defer strings.builder_destroy(&args)
    for i in 0..<len(captures)+len(decl.params) {
        input: string
        if i < len(captures) {
            local, known := lookup_local_type(e, captures[i])
            if !known { return text }
            input = proc_literal_capture_param(captures[i], local).ty
        } else {
            input = decl.params[i-len(captures)].ty
        }
        if strings.contains(input, "$") || type_text_has_managed_lifecycle(e, input) { return text }
        if i > 0 {
            strings.write_string(&params, ", ")
            strings.write_string(&args, ", ")
        }
        name := fmt.tprintf("kvist_projection_%d", i)
        if name == text { name = "kvist_projection_arg" }
        fmt.sbprintf(&params, "%s: %s", name, input)
        strings.write_string(&args, name)
    }
    return fmt.tprintf(
        "proc(%s) -> (%s, bool) {{ kvist_item, kvist_ok := (%s)(%s); if !kvist_ok {{ %s(kvist_item); return nil, false }}; return kvist_item, true }}",
        strings.to_string(params), ty, text, strings.to_string(args), native_delete_target(e),
    )
}

mapcat_buffer_cleanup :: proc(
    e: ^Emitter, decl: ^Proc_Decl, span: Span, ty: string,
) -> (cleanup: bool, err: Compile_Error, ok: bool) {
    is_dynamic := type_text_is_dynamic_array(ty)
    if !is_dynamic && !type_text_is_slice(ty) { return false, {}, true }
    if len(decl.body) > 0 {
        paths, complete := callback_buffer_paths(e, decl)
        if paths.unsupported_element {
            return false, {
                message = "mapcat cannot release this fresh buffer safely. Return plain elements or strings with stable backing storage, or manage the buffer explicitly",
                span = span,
            }, false
        }
        if paths.allocated {
            if complete && !paths.unknown { return true, {}, true }
            return false, {
                message = "mapcat cannot clean up this callback safely. Return a whole fresh buffer on every non-nil path or only borrowed slices",
                span = span,
            }, false
        }
    }
    if is_dynamic {
        return false, {
            message = "mapcat requires a provably owned dynamic array, a borrowed slice or a fixed array",
            span = span,
        }, false
    }
    return false, {}, true
}

// Unlike a direct mapcat step, a generic wrapper can be instantiated
// with several callbacks of the same type. Its one body cannot decide
// which individual slice results to delete. Preserve the borrowed-slice
// contract and diagnose known allocations where the callback is passed.
static_transform_borrows_slice :: proc(
    e: ^Emitter, name: string, form: CST_Form, seen: ^map[^Param]bool, transform := false,
) -> bool {
    if len(form.items) == 0 { return false }
    head := decl_head_name(form)
    if head == "quote" || head == "quasiquote" { return false }
    if transform && len(form.items) == 2 {
        if kind, step := transform_step_kind(head, e); step && (kind == .Mapcat || kind == .Map) {
            arg := form.items[1]
            return !arg.bound_transform && result_symbol_maps_to_name(arg, name)
        }
    }
    xf := transform_argument_index(form)
    for item, i in form.items {
        if static_transform_borrows_slice(e, name, item, seen, i == xf || (transform && head == "comp")) { return true }
    }
    if head == "" || transform || xf >= 0 { return false }
    args := form.items[1:]
    for arg in args {
        if !result_symbol_maps_to_name(arg, name) { continue }
        // This is a call in the wrapper's body. A local at the outer call
        // site must not mask the wrapper's callee.
        callee_name := map_name(head)
        defer delete(callee_name)
        callee, known := find_proc_decl(e, callee_name)
        if !known || form.items[0].local_call { return false }
        resolution := keyword_args_call_resolution(e, callee, args)
        if resolution.mode == .Ambiguous { return false }
        positional := resolution.split if resolution.mode == .Named else len(args)
        for &param, i in callee.params {
            if !static_proc_param(param) || &param in seen^ { continue }
            value := static_transform_argument(args, positional, i, &param)
            if !result_symbol_maps_to_name(value, name) { continue }
            // A recursive path can revisit a procedure through another
            // parameter. Only skip the exact parameter already traversed.
            seen^[&param] = true
            for body in callee.body {
                if static_transform_borrows_slice(e, param.name[1:], body, seen) { return true }
            }
        }
        break
    }
    return false
}

static_transform_argument :: proc(args: []CST_Form, positional, index: int, param: ^Param) -> CST_Form {
    if index < positional { return args[index] }
    for idx := positional; idx+1 < len(args); idx += 2 {
        if key, known := brace_key_name(args[idx]); known && key == param.name {
            return args[idx+1]
        }
    }
    return param.default_value
}

validate_static_transform_buffers :: proc(
    e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form, resolution: Keyword_Args_Call_Resolution,
) -> Compile_Error {
    if resolution.mode == .Ambiguous { return {} }
    positional := resolution.split if resolution.mode == .Named else len(args)
    params: for &param, i in callee.params {
        if !static_proc_param(param) { continue }
        output, ok := proc_type_single_return_type(param.ty)
        if !ok || !type_text_is_slice(output) { continue }
        seen := make(map[^Param]bool)
        defer delete(seen)
        seen[&param] = true
        borrowed := false
        for form in callee.body {
            if static_transform_borrows_slice(e, param.name[1:], form, &seen) { borrowed = true; break }
        }
        if !borrowed { continue }
        arg := static_transform_argument(args, positional, i, &param)
        candidate: Proc_Decl
        if arg.kind == .Symbol {
            name, decl, known := resolve_proc_call_decl(e, arg.text)
            defer delete(name)
            if _, local := lookup_local_type(e, name); local { continue }
            if !known {
                inputs, parsed := proc_type_param_types(param.ty)
                defer delete(inputs)
                defer for input in inputs { delete(input) }
                if !parsed { continue params }
                decl = callback_member_for_inputs(e, name, inputs[:])
                if decl == nil { continue params }
            }
            candidate = decl^
        } else if decl_head_name(arg) == "fn" {
            fn, _, parsed := parse_proc_literal_form(arg)
            if !parsed { continue }
            candidate = {params = fn.params, returns = fn.returns, body = fn.body}
        } else {
            continue
        }
        if candidate.returns.kind != .Single || !type_text_is_slice(candidate.returns.single_ty) { continue }
        cleanup, err, valid := mapcat_buffer_cleanup(e, &candidate, arg.span, candidate.returns.single_ty)
        if !valid { return err }
        if cleanup {
            return {message = "static transform callback must return a borrowed slice. Use the allocating callback directly in mapcat for automatic cleanup", span = arg.span}
        }
    }
    return {}
}
