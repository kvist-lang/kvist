package kvist

import "core:strings"

// The core or-else macro emits an Odin infix. Only a resolved Kvist
// procedure with two named results and a boolean flag gives us a
// contract here. A callback or an external name can have a different ABI.
optional_value_call :: proc(form: CST_Form) -> ^CST_Form {
    if form.kind != .List || len(form.items) != 4 ||
       !is_symbol(form.items[0], "odin-infix") || form.items[1].kind != .String ||
       form.items[1].text != `"or_else"` { return nil }
    call := &form.items[2]
    if call.kind != .List || len(call.items) == 0 || call.items[0].kind != .Symbol { return nil }
    return call
}

optional_value_reader :: proc(e: ^Emitter, form: CST_Form) -> ^Proc_Decl {
    call := optional_value_call(form)
    if e == nil || call == nil { return nil }
    decl, known := named_result_call_decl(e, call^)
    if !known || len(decl.returns.named) != 2 ||
       decl.returns.named[1].ty != "bool" { return nil }
    if _, local := lookup_local_type(e, decl.name); local { return nil }
    if specialized := optional_text_signature(e, decl, call.items[1:]); specialized != nil { return specialized }
    return decl
}

// The body of a statically parameterized wrapper is emitted once. Its
// signature suffices to protect temporary arguments and a lazy fallback.
// Only a selected implementation can establish where the bytes came from.
optional_static_text_type :: proc(e: ^Emitter, form: CST_Form) -> string {
    call := optional_value_call(form)
    if call == nil || e == nil { return "" }
    name := map_name(call.items[0].text)
    defer delete(name)
    local := lookup_local_binding(e, name)
    if local == nil || !local.static_callback { return "" }
    results, parsed := proc_type_return_types(local.ty)
    defer delete(results)
    if !parsed || len(results) != 2 || results[0] != "string" || results[1] != "bool" { return "" }
    return local.ty
}

optional_static_text_error :: proc(e: ^Emitter, form: CST_Form, ty: string) -> Compile_Error {
    context.allocator = context.temp_allocator
    inputs, parsed := proc_type_param_types(ty)
    args := form.items[2].items[1:]
    if parsed && len(inputs) == len(args) {
        for arg, i in args {
            if optional_value_may_own(e, arg, inputs[i]) {
                return {message = "or-else cannot keep an owned reader argument alive. Bind the argument separately and keep its owner alive", span = arg.span}
            }
        }
    }
    return optional_text_fallback_error(e, form.items[3])
}

optional_text_fallback_error :: proc(e: ^Emitter, fallback: CST_Form) -> Compile_Error {
    if optional_value_may_own(e, fallback, "string") {
        return {message = "or-else cannot combine a string view with an owned fallback. Bind the fallback separately and keep its owner alive", span = fallback.span}
    }
    return {}
}

// A bare result T cannot by itself describe storage. Resolve it only
// when a value parameter binds T and the actual call establishes string.
// The copy is local to this query and never replaces the generic body.
optional_text_signature :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form) -> ^Proc_Decl {
    ty := result_dependency_type(fn, 0)
    if ty == "string" || ty == "" { return nil }
    for p in fn.params {
        if !strings.has_prefix(p.ty, "$") || p.ty[1:] != ty { continue }
        context.allocator = context.temp_allocator
        params, result, ok := proc_decl_specialized_signature_for_args(e, fn, args)
        if !ok { return nil }
        specialized := new(Proc_Decl)
        specialized^ = fn^
        specialized.params, specialized.returns = params, result
        if result_dependency_type(specialized, 0) == "string" { return specialized }
        return nil
    }
    return nil
}

// A temporary inside a by-value argument has no binding to keep its
// storage alive. A known result can narrow the check to its input mask.
owned_reader_argument :: proc(e: ^Emitter, call: CST_Form, decl: ^Proc_Decl, sources := ~u128(0)) -> (Span, bool) {
    positions, scratch := direct_call_arguments(e, decl, call.items[1:])
    defer delete(scratch)
    for slot, i in positions {
        param := decl.params[i]
        if slot == 0 || param.ownership == .Owned || sources & (u128(1) << uint(slot-1)) == 0 { continue }
        if optional_value_may_own(e, call.items[slot], param.ty) { return call.items[slot].span, true }
    }
    return {}, false
}

// Odin discards the first result on a miss. A fresh allocation needs
// its own binding and cleanup even on that path.
optional_value_error :: proc(e: ^Emitter, form: CST_Form, decl: ^Proc_Decl) -> Compile_Error {
    call, fallback := form.items[2], form.items[3]
    ty := decl.returns.named[0].ty
    if type_text_is_managed_value(e, ty) {
        return {message = "or-else cannot discard a managed result on a miss. Bind the value and status separately", span = call.span}
    }
    if !type_text_is_slice(ty) && !type_text_is_string(ty) { return {} }
    if arg, owned := owned_reader_argument(e, call, decl); owned {
        return {message = "or-else cannot keep an owned reader argument alive. Bind the argument separately and keep its owner alive", span = arg}
    }
    origin := direct_named_result(e, decl, call.items[1:], 0)
    if type_text_is_string(ty) {
        if origin.kind == .Owned_Delete || origin.mixed || decl.returns.named[0].ownership == .Owned ||
           optional_text_slot(e, decl) == 0 {
            return {message = "or-else cannot discard an owned string result on a miss. Bind the value and status separately", span = call.span}
        }
        return optional_text_fallback_error(e, fallback)
    }
    if origin.kind == .Owned_Delete || origin.mixed || decl.returns.named[0].ownership == .Owned {
        return {message = "or-else cannot discard an owned slice result on a miss. Bind both results and handle cleanup on each path", span = call.span}
    }
    if optional_value_may_own(e, fallback, ty) {
        return {message = "or-else cannot combine a slice view with an owned fallback. Bind the fallback separately and keep its owner alive", span = fallback.span}
    }
    return {}
}

// A single allocating arm is enough to lose the owner. Inferring an
// unconditional destructor would instead require every arm to allocate.
optional_value_may_own :: proc(e: ^Emitter, value: CST_Form, ty: string) -> bool {
    switch decl_head_name(value) {
    case "if":
        if len(value.items) < 3 { return false }
        for arm in value.items[2:] {
            if optional_value_may_own(e, arm, ty) { return true }
        }
        return false
    case "do", "block":
        if len(value.items) >= 2 { return optional_value_may_own(e, value.items[len(value.items)-1], ty) }
    }
    if ty == "string" || type_text_is_slice(ty) {
        return aggregate_result_value_contains_owned_for_type(e, value, ty, nil)
    }
    // A constructor passed by value can hide the very same temporary.
    if form_is_struct_or_union_constructor(e, value) {
        for arg, i in value.items[1:] {
            field, found := ownership_ir_struct_field_for_call_arg(e, value, i+1)
            if found && optional_value_may_own(e, arg, field.ty) { return true }
        }
    }
    return false
}

// Both the selected view and the fallback can refer to local storage.
// Resolve the first slot against actual arguments, including keywords,
// and preserve uncertainty when there are several possible sources.
optional_value_sources :: proc(
    lowering: ^Ownership_IR_Lowering, form: CST_Form, decl: ^Proc_Decl,
    origins: ^[dynamic]Borrow_Origin, inferred: bool,
) {
    call := form.items[2]
    origin := direct_named_result(lowering.emitter, decl, call.items[1:], 0)
    for arg, i in call.items[1:] {
        if origin.sources & (u128(1) << uint(i)) != 0 {
            indirect := inferred || origin.kind != .Borrowed || origin.slot == 0
            optional_value_argument(lowering, arg, origins, indirect || origin.alternative, origin.field)
        }
    }
    optional_value_argument(lowering, form.items[3], origins, inferred)
}

projected_constructor_arg :: proc(e: ^Emitter, form: CST_Form, name: string) -> (CST_Form, bool) {
    if form.kind != .List || len(form.items) < 2 { return {}, false }
    for arg, i in form.items[1:] {
        if field, ok := ownership_ir_struct_field_for_call_arg(e, form, i+1); ok && field.name == name { return arg, true }
    }
    return {}, false
}

// Project only the selected field. A constructor can supply that field
// directly, without a local record binding.
optional_value_argument :: proc(
    lowering: ^Ownership_IR_Lowering, value: CST_Form, origins: ^[dynamic]Borrow_Origin, inferred: bool, field := "",
) {
    if field != "" {
        if value.kind == .Symbol {
            root, _ := ownership_ir_lookup_borrow_name(lowering, value.text)
            if selected, ok := ownership_ir_borrow_field(lowering, root, field); ok {
                append(origins, Borrow_Origin{selected, false, inferred})
                return
            }
        } else if arg, ok := projected_constructor_arg(lowering.emitter, value, field); ok {
            ownership_ir_argument_sources(lowering, arg, origins, inferred)
            return
        }
    }
    ownership_ir_argument_sources(lowering, value, origins, inferred)
}

// Bind only statically selected Kvist readers. A runtime callback with
// the same signature has no known body. Keep these selections scoped to
// one call, including when a wrapper forwards a reader under a new name.
Optional_Text_Reader :: struct {
    name: string,
    target: ^Proc_Decl,
    site: Span,
    next: ^Optional_Text_Reader,
}

optional_text_selected :: proc(e: ^Emitter, readers: ^Optional_Text_Reader, symbol: CST_Form) -> ^Proc_Decl {
    if readers == nil || symbol.kind != .Symbol { return nil }
    name := map_name(symbol.text)
    defer delete(name)
    local := lookup_local_binding(e, name)
    if local == nil || !local.static_callback { return nil }
    for reader := readers; reader != nil; reader = reader.next {
        if reader.name == name { return reader.target }
    }
    return nil
}

optional_text_readers :: proc(
    e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form, outer: ^Optional_Text_Reader,
) -> (readers: ^Optional_Text_Reader) {
    if len(args) == 0 { return nil }
    for &param, slot in decl.params {
        if !static_proc_param(param) { continue }
        split := selected_arguments(decl, args, e).named_start
        arg := static_transform_argument(args, split if split >= 0 else len(args), slot, &param)
        if arg.kind != .Symbol { continue }
        target := optional_text_selected(e, outer, arg)
        if target == nil && !arg.local_call {
            name: string
            name, target, _ = resolve_proc_call_decl(e, arg.text)
            delete(name)
        }
        if target == nil || len(target.body) == 0 || target.returns.kind != .Named ||
           len(target.returns.named) != 2 || target.returns.named[0].ty != "string" ||
           target.returns.named[1].ty != "bool" { continue }
        reader := new(Optional_Text_Reader, context.temp_allocator)
        reader^ = {param.name[1:], target, arg.span, readers}
        readers = reader
    }
    return
}

// Reuse the cycle guard for a recursive call with the same selections.
// Declaration order fixes the list order, independent of keyword order.
same_optional_text_readers :: proc(a, b: ^Optional_Text_Reader) -> bool {
    left, right := a, b
    for left != nil && right != nil {
        if left.name != right.name || left.target != right.target { return false }
        left, right = left.next, right.next
    }
    return left == right
}

// The generic wrapper is emitted only once. At its call site we know
// which procedure supplies the pair. Reject an allocating reader only
// if this exact callback reaches an or-else, even through a forwarder.
validate_optional_text_readers :: proc(e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form) -> Compile_Error {
    for reader := optional_text_readers(e, decl, args, nil); reader != nil; reader = reader.next {
        target := reader.target
        record_view_dependency(e, target.name)
        if target.returns.named[0].ownership != .Owned && !named_result_origin(e, target, 0).allocated &&
           optional_text_slot(e, target) != 0 { continue }
        seen: map[^Param]bool
        defer delete(seen)
        record_view_dependency(e, decl.name)
        for form in decl.body {
            if optional_text_discards(e, form, reader.name, &seen) {
                return {message = "or-else cannot discard an owned string result on a miss. Bind the value and status separately", span = reader.site}
            }
        }
    }
    return {}
}

optional_text_discards :: proc(e: ^Emitter, form: CST_Form, name: string, seen: ^map[^Param]bool) -> bool {
    if len(form.items) == 0 { return false }
    head := decl_head_name(form)
    switch head {
    case "quote", "quasiquote", "fn": return false
    case "let":
        if len(form.items) < 3 { return false }
        bindings, _, ok := parse_let_bindings(form.items[1])
        if !ok { return false }
        defer delete(bindings)
        for binding in bindings {
            if optional_text_discards(e, binding.value, name, seen) { return true }
            if binding_declares_mapped_name(binding, name) { return false }
        }
        for body in form.items[2:] {
            if optional_text_discards(e, body, name, seen) { return true }
        }
        return false
    case "odin-infix":
        if call := optional_value_call(form); call != nil && result_symbol_maps_to_name(call.items[0], name) { return true }
    }
    for item in form.items {
        if optional_text_discards(e, item, name, seen) { return true }
    }
    if head == "" || form.items[0].local_call { return false }
    for arg, i in form.items[1:] {
        if !result_symbol_maps_to_name(arg, name) { continue }
        callee_name := map_name(head)
        defer delete(callee_name)
        callee, known := find_proc_decl(e, callee_name)
        if !known { return false }
        slot, found := call_parameter_index(selected_arguments(callee, form.items[1:], e), i)
        if !found { continue }
        param := &callee.params[slot]
        if !static_proc_param(param^) || seen^[param] { continue }
        seen^[param] = true
        record_view_dependency(e, callee.name)
        for body in callee.body {
            if optional_text_discards(e, body, param.name[1:], seen) { return true }
        }
    }
    return false
}

// Use the same receiver, signature and body as emission. The stable
// specialization also keys recursive calls in the dependency query.
selected_text_wrapper :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form) -> ^Proc_Decl {
    if fn == nil || len(fn.protocol_items) == 0 { return fn }
    if fn.returns.kind != .Single && (len(fn.returns.named) != 2 || fn.returns.named[1].ty != "bool") { return fn }
    ty := result_dependency_type(fn, 0)
    candidate := ty == "string"
    for item in fn.protocol_items {
        if item.name != "" && item.name == ty { candidate = true; break }
    }
    if !candidate { return fn }
    record_view_dependency(e, fn.name)
    if selected, known := managed_proc_specialization_for_args(e, fn, args); known && result_dependency_type(selected, 0) == "string" {
        return selected
    }
    return fn
}

// An ordinary function can return the selected string. Follow the same
// result dependencies through its body, including aliases and forwarding
// calls. Only add possible borrow edges. A dependency is never evidence
// for a destructor or for allowing a new associated result type.
optional_text_call_sources :: proc(
    lowering: ^Ownership_IR_Lowering, call: CST_Form, origins: ^[dynamic]Borrow_Origin,
) {
    if call.kind != .List || len(call.items) < 2 || call.items[0].kind != .Symbol || call.items[0].local_call { return }
    e := lowering.emitter
    _, fn, _ := resolve_direct_source_call(e, call.items[0].text, call.items[1:])
    if fn == nil || fn.returns.kind != .Single || len(fn.params) > 64 || len(fn.body) == 0 { return }
    fn = selected_text_wrapper(e, fn, call.items[1:])
    if fn.returns.single_ty != "string" && optional_text_signature(e, fn, call.items[1:]) == nil { return }
    positions, scratch := direct_call_arguments(e, fn, call.items[1:])
    defer delete(scratch)
    for slot, i in positions {
        param := fn.params[i]
        if slot == 0 || static_proc_param(param) || param.ownership == .Owned || type_text_is_plain_value(e, param.ty) { continue }
        // A whole-record edge loses inline constructor inputs and
        // makes every field of a named record look like the owner.
        // Ask separately for each descriptor, including a possible
        // fallback from another field of the same record.
        if record, ok := find_struct_decl(e, param.ty); ok {
            for field in record.fields {
                if type_text_is_plain_value(e, field.ty) { continue }
                if optional_text_depends(e, fn, call.items[1:], i, field.name) {
                    optional_value_argument(lowering, call.items[slot], origins, true, field.name)
                }
            }
        } else if optional_text_depends(e, fn, call.items[1:], i, "") {
            ownership_ir_argument_sources(lowering, call.items[slot], origins, true)
        }
    }
}

optional_text_depends :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form, index: int, field: string) -> bool {
    seen: bool
    query := Result_Dependency_Query{projected = true, optional_view = &seen, optional_field = field}
    defer delete(query.states)
    bit := u64(1) << uint(index)
    if !result_dependency_proc(e, fn, 0, bit, &query, 0, args, bit if field != "" else 0) { return false }
    return seen || (field != "" && !query.uncertain && len(fn.body) == 1 && record_read_interval(e, fn.body[0]))
}
