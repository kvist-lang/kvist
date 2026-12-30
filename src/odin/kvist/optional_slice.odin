package kvist

import "core:strings"

// The core or-else macro emits an Odin infix. Only a resolved Kvist
// procedure with two named results and a boolean flag gives us a
// contract here. A callback or an external name can have a different ABI.
optional_value_reader :: proc(e: ^Emitter, form: CST_Form) -> ^Proc_Decl {
    if e == nil || form.kind != .List || len(form.items) != 4 ||
       !is_symbol(form.items[0], "odin-infix") || form.items[1].kind != .String ||
       form.items[1].text != `"or_else"` { return nil }
    call := form.items[2]
    if call.kind != .List || len(call.items) == 0 || call.items[0].kind != .Symbol { return nil }
    decl, known := named_result_call_decl(e, call)
    if !known || len(decl.returns.named) != 2 ||
       decl.returns.named[1].ty != "bool" { return nil }
    if _, local := lookup_local_type(e, decl.name); local { return nil }
    if specialized := optional_text_signature(e, decl, call.items[1:]); specialized != nil { return specialized }
    return decl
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

// Odin discards the first result on a miss. A fresh allocation needs
// its own binding and cleanup even on that path.
optional_value_error :: proc(e: ^Emitter, form: CST_Form, decl: ^Proc_Decl) -> Compile_Error {
    call, fallback := form.items[2], form.items[3]
    ty := decl.returns.named[0].ty
    if type_text_is_managed_value(e, ty) {
        return {message = "or-else cannot discard a managed result on a miss. Bind the value and status separately", span = call.span}
    }
    if !type_text_is_slice(ty) && !type_text_is_string(ty) { return {} }
    // The pair must stay intact for or_else. Owned argument expressions
    // cannot be silently left in the call without a matching cleanup.
    positions, scratch := direct_call_arguments(e, decl, call.items[1:])
    defer delete(scratch)
    for slot, i in positions {
        param := decl.params[i]
        if slot == 0 || param.ownership == .Owned { continue }
        if optional_value_may_own(e, call.items[slot], param.ty) {
            return {message = "or-else cannot keep an owned reader argument alive. Bind the argument separately and keep its owner alive", span = call.items[slot].span}
        }
    }
    origin := direct_named_result(e, decl, call.items[1:], 0)
    if type_text_is_string(ty) {
        if origin.kind == .Owned_Delete || origin.mixed || decl.returns.named[0].ownership == .Owned ||
           optional_text_slot(e, decl) == 0 {
            return {message = "or-else cannot discard an owned string result on a miss. Bind the value and status separately", span = call.span}
        }
        if optional_value_may_own(e, fallback, ty) {
            return {message = "or-else cannot combine a string view with an owned fallback. Bind the fallback separately and keep its owner alive", span = fallback.span}
        }
        return {}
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
        } else if form_is_struct_or_union_constructor(lowering.emitter, value) {
            for arg, i in value.items[1:] {
                member, ok := ownership_ir_struct_field_for_call_arg(lowering.emitter, value, i+1)
                if ok && member.name == field {
                    ownership_ir_argument_sources(lowering, arg, origins, inferred)
                    return
                }
            }
        }
    }
    // An inline array lives as long as a named local.
    if ownership_ir_nonempty_slice_literal(value, false) {
        storage := ownership_ir_add_borrow_place(lowering, "slice literal", value.span)
        lowering.result.places[storage].local_array_storage = true
        if lowering.current_scope_places != nil { append(lowering.current_scope_places, storage) }
        append(origins, Borrow_Origin{storage, true, inferred})
        return
    }
    ownership_ir_argument_sources(lowering, value, origins, inferred)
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
    if fn.returns.single_ty != "string" && optional_text_signature(e, fn, call.items[1:]) == nil { return }
    positions, scratch := direct_call_arguments(e, fn, call.items[1:])
    defer delete(scratch)
    for slot, i in positions {
        param := fn.params[i]
        if slot == 0 || param.ownership == .Owned || type_text_is_plain_value(e, param.ty) { continue }
        seen: bool
        query := Result_Dependency_Query{projected = true, optional_view = &seen}
        defer delete(query.states)
        if result_dependency_proc(e, fn, 0, u64(1) << uint(i), &query, 0) && seen {
            ownership_ir_argument_sources(lowering, call.items[slot], origins, true)
        }
    }
}
