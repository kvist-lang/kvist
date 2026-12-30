package kvist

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
    return decl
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
    origin := direct_named_result(e, decl, call.items[1:], 0)
    if type_text_is_string(ty) {
        if origin.kind == .Owned_Delete || origin.mixed || decl.returns.named[0].ownership == .Owned ||
           optional_text_slot(e, decl) == 0 {
            return {message = "or-else cannot discard an owned string result on a miss. Bind the value and status separately", span = call.span}
        }
        return {}
    }
    if origin.kind == .Owned_Delete || origin.mixed || decl.returns.named[0].ownership == .Owned {
        return {message = "or-else cannot discard an owned slice result on a miss. Bind both results and handle cleanup on each path", span = call.span}
    }
    if aggregate_result_value_contains_owned_for_type(e, fallback, decl.returns.named[0].ty, nil) {
        return {message = "or-else cannot combine a slice view with an owned fallback. Bind the fallback separately and keep its owner alive", span = fallback.span}
    }
    return {}
}

// Both the selected view and the fallback can refer to local storage.
// Resolve the first slot against actual arguments, including keywords,
// and preserve uncertainty when there are several possible sources.
optional_slice_sources :: proc(
    lowering: ^Ownership_IR_Lowering, form: CST_Form, decl: ^Proc_Decl,
    origins: ^[dynamic]Borrow_Origin, inferred: bool,
) {
    call := form.items[2]
    origin := direct_named_result(lowering.emitter, decl, call.items[1:], 0)
    for arg, i in call.items[1:] {
        if origin.sources & (u128(1) << uint(i)) != 0 {
            indirect := inferred || origin.kind != .Borrowed || origin.slot == 0
            optional_slice_argument(lowering, arg, origins, indirect)
        }
    }
    optional_slice_argument(lowering, form.items[3], origins, inferred)
}

// An inline literal has no binding of its own, but its backing array
// has the same lifetime as a named local.
optional_slice_argument :: proc(
    lowering: ^Ownership_IR_Lowering, value: CST_Form, origins: ^[dynamic]Borrow_Origin, inferred: bool,
) {
    if ownership_ir_nonempty_slice_literal(value, false) {
        storage := ownership_ir_add_borrow_place(lowering, "slice literal", value.span)
        lowering.result.places[storage].local_array_storage = true
        if lowering.current_scope_places != nil { append(lowering.current_scope_places, storage) }
        append(origins, Borrow_Origin{storage, true, inferred})
        return
    }
    ownership_ir_argument_sources(lowering, value, origins, inferred)
}
