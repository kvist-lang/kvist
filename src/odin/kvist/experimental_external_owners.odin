package kvist

import "core:strings"

// The caller owns the list and borrows its declarations. A helper body
// can use the same spelling as an unrelated local at the call site.
external_view_candidates :: proc(e: ^Emitter, form: CST_Form, infer_arguments: bool) -> (members: [dynamic]^Proc_Decl) {
    if form.kind != .List || len(form.items) < 2 || len(form.items) > 65 ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return }
    name, fn, _ := resolve_proc_call_decl(e, form.items[0].text)
    defer delete(name)
    if fn != nil { append(&members, fn); return }
    group, found := find_overload_decl(e, name)
    if !found || group.operation != nil || group.derived_overload != nil ||
       len(group.extension_members) != 0 { return }
    return ordinary_overload_candidates(e, group, form.items[1:], infer_arguments)
}

// A bit denotes an actual argument, not a formal parameter. This lets
// differently ordered named arguments and overloads share the same test.
// These are possible storage sources, never proof of an owned result.
external_view_inputs :: proc(
    e: ^Emitter, form: CST_Form, index: int, query: ^Result_Dependency_Query, depth: int,
) -> u64 {
    if depth > 48 { return 0 }
    candidates := external_view_candidates(e, form, true)
    defer delete(candidates)
    common: u64
    for member, i in candidates {
        inputs := external_member_inputs(e, member, form.items[1:], index, query, depth)
        if inputs == 0 || (i > 0 && inputs != common) { return 0 }
        common = inputs
    }
    return common
}

external_member_inputs :: proc(
    e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form, index: int, query: ^Result_Dependency_Query, depth: int,
) -> (inputs: u64) {
    if result_dependency_type(fn, index) not_in e.external_views { return 0 }
    call := selected_arguments(fn, args, e)
    for _, i in args {
        param, found := call_parameter_index(call, i)
        if !found || param >= 64 { continue }
        // The nearest declared boundary is authoritative even when the
        // body also inspects handles from a different owner.
        if result_dependency_proc(e, fn, index, u64(1) << uint(param), query, depth+1, args) {
            inputs |= u64(1) << uint(i)
        }
    }
    return
}

// Reuse the normal result walk for lexical aliases, branches and tuple
// slots. Unknown calls must not create a relationship merely because a
// handle occurred somewhere in an argument.
external_view_dependency :: proc(
    e: ^Emitter, form: CST_Form, names: []string, index: int, query: ^Result_Dependency_Query, depth: int,
) -> bool {
    inputs := external_view_inputs(e, form, index, query, depth)
    for arg, i in form.items[1:] {
        if inputs & (u64(1) << uint(i)) != 0 &&
           result_dependency_expr(e, arg, names, "", 0, 1, query, depth+1) { return true }
    }
    return false
}

external_view_origins :: proc(
    lowering: ^Ownership_IR_Lowering, call: CST_Form, index: int, origins: ^[dynamic]Borrow_Origin,
) -> bool {
    e := lowering.emitter
    if e == nil || call.kind != .List { return false }
    ensure_emitter_indexes(e)
    if len(e.external_views) == 0 { return false }
    query := Result_Dependency_Query{external_views = true, states = make(map[Result_Dependency_Key]Result_Dependency_State)}
    defer delete(query.states)
    inputs := external_view_inputs(e, call, index, &query, 0)
    if inputs == 0 { return false }
    external_input_origins(lowering, call, inputs, origins)
    return true
}

external_input_origins :: proc(
    lowering: ^Ownership_IR_Lowering, call: CST_Form, inputs: u64, origins: ^[dynamic]Borrow_Origin,
) {
    for arg, i in call.items[1:] {
        if inputs & (u64(1) << uint(i)) == 0 { continue }
        if owner, addressed := native_cleanup_address(arg); addressed {
            if place, found := ownership_ir_lookup_borrow_name(lowering, owner); found {
                lowering.result.places[place].external_owner = true
                append(origins, Borrow_Origin{place, true, true})
                continue
            }
        } else if arg.kind == .Symbol {
            if place, found := ownership_ir_lookup_borrow_name(lowering, arg.text); found {
                append(origins, Borrow_Origin{place, false, true})
                continue
            }
        } else if external_view_origins(lowering, arg, 0, origins) {
            continue
        }
        append(origins, Borrow_Origin{-1, false, true})
    }
}

// Resolve an unconditional forwarding call against its own parameter
// list. A conditional close inside a helper is not a definite close.
external_end_argument :: proc(e: ^Emitter, call: CST_Form, depth := 0) -> (CST_Form, bool) {
    if depth > 24 || call.kind != .List || len(call.items) < 2 || call.items[0].local_call { return {}, false }
    args := direct_arguments(e, call)
    fn := args.decl
    if fn == nil { return {}, false }
    effect := fn.external_lifetime
    if effect.result != 0 { return {}, false }
    record_view_dependency(e, fn.name)
    slot := effect.source-1
    if slot < 0 {
        if len(fn.body) != 1 || fn.returns.kind != .None { return {}, false }
        target, ends := external_end_argument(e, fn.body[0], depth+1)
        if !ends || target.kind != .Symbol { return {}, false }
        for param, i in fn.params {
            if strings.has_prefix(param.ty, "^") && result_symbol_maps_to_name(target, param.name) {
                slot = i
                break
            }
        }
        if slot < 0 { return {}, false }
    }
    for arg, i in args.actuals {
        if formal, ok := call_parameter_index(args, i); ok && formal == slot { return arg, true }
    }
    return {}, false
}

external_lower_end :: proc(lowering: ^Ownership_IR_Lowering, form: CST_Form, block: int) {
    e := lowering.emitter
    if e == nil { return }
    ensure_emitter_indexes(e)
    if !e.external_ends { return }
    arg, ends := external_end_argument(e, form)
    if !ends { return }
    owner, addressed := native_cleanup_address(arg)
    if !addressed { return }
    if place, found := ownership_ir_lookup_borrow_name(lowering, owner); found {
        lowering.result.places[place].external_owner = true
        _ = ownership_ir_add_event(&lowering.result.graph, block, {
            kind = .Refresh, place = place, span = arg.span,
        })
    }
}
