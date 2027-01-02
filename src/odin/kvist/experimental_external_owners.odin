package kvist

// The caller owns the list and borrows its declarations. A helper body
// can use the same spelling as an unrelated local at the call site.
external_call_candidates :: proc(
    e: ^Emitter, form: CST_Form, infer_arguments: bool, frame: ^Result_Path_Frame = nil,
) -> (members: [dynamic]^Proc_Decl) {
    if form.kind != .List || len(form.items) < 2 ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return }
    name: string
    fn: ^Proc_Decl
    defer delete(name)
    if frame != nil {
        name = map_name(form.items[0].text)
        if result_path_shadowed(frame^, name) { return }
        fn, _ = find_proc_decl(e, name)
    } else {
        name, fn, _ = resolve_proc_call_decl(e, form.items[0].text)
        if fn == nil && infer_arguments {
            // Use the same selected member as emission, including static
            // methods. An inference-only match still belongs to Odin.
            if member, selected := resolve_overload_member(e, name, form.items[1:]); selected {
                fn = member
            }
        }
    }
    if fn != nil {
        // Keep separate dependency keys for different concrete receivers.
        // This analysis-only lookup does not enqueue a call for emission.
        if infer_arguments && frame == nil && len(fn.mapping_requirements) > 0 {
            record_view_dependency(e, fn.name)
            if concrete, ok := managed_proc_specialization_for_args(e, fn, form.items[1:]); ok {
                fn = concrete
            }
        }
        append(&members, fn)
        return
    }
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
    if depth > 48 || len(form.items) > 65 { return 0 }
    candidates := external_call_candidates(e, form, true)
    defer delete(candidates)
    inputs, _ := external_view_sources(e, candidates[:], form, index, query, depth)
    return inputs
}

// A shared set of possible inputs is enough for the audit. Only an
// explicit contract on every viable member promises that relationship.
external_view_sources :: proc(
    e: ^Emitter, candidates: []^Proc_Decl, form: CST_Form, index: int,
    query: ^Result_Dependency_Query, depth: int,
) -> (common: u64, declared: bool) {
    if len(candidates) == 0 || len(form.items) > 65 { return 0, false }
    args := form.items[1:]
    declared = true
    for member, i in candidates {
        inputs := external_member_inputs(e, member, args, index, query, depth)
        if inputs == 0 || (i > 0 && inputs != common) { return 0, false }
        common = inputs
        if member.external_lifetime.result != index+1 { declared = false }
    }
    return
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
