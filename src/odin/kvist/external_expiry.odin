package kvist

import "core:strings"

// Follow only the same pointer parameter, resolved in the forwarding
// procedure's own scope. Each starting argument gets a separate query.
// A recursive edge supplies no independent evidence of a close.
external_parameter_end :: proc(
    e: ^Emitter, key: Buffer_Parameter, seen: ^map[Buffer_Parameter]Parameter_Effect,
) -> Parameter_Effect {
    fn := key.decl
    param := fn.params[key.slot]
    if !strings.has_prefix(param.ty, "^") { return .None }
    if prior, found := seen^[key]; found { return prior }
    seen^[key] = .None
    record_view_dependency(e, fn.name)
    effect := fn.external_lifetime
    if effect.source != 0 {
        if effect.result == 0 && effect.source == key.slot+1 { seen^[key] = .Definite }
        return seen^[key]
    }
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = fn}}
    sites: Parameter_Effect_Sites
    defer delete(sites)
    for site in parameter_cleanup_sites(e, fn, key.slot) {
        form := site.form
        candidates := external_call_candidates(e, form, false, &frame)
        defer delete(candidates)
        for arg, i in form.items[1:] {
            if !result_symbol_maps_to_name(arg, param.name) { continue }
            end := external_argument_end(e, candidates[:], form.items[1:], i, seen)
            if end != .None { sites[&form.items[0]] = end }
            if end == .Definite { break }
        }
    }
    if len(sites) == 0 { return .None }
    paths := parameter_effect_sequence(fn.body[:], sites, 0)
    if .Applied not_in paths { return .None }
    result := Parameter_Effect.Possible
    if paths == {.Applied} {
        result = .Definite
        for form in fn.body {
            if form_assigns_name(form, param.name) { result = .Possible; break }
        }
    }
    seen^[key] = result
    return result
}

// A possible close in one viable member is enough for a warning.
// All members must close this actual argument for a definite warning.
external_argument_end :: proc(
    e: ^Emitter, candidates: []^Proc_Decl, args: []CST_Form, index: int,
    seen: ^map[Buffer_Parameter]Parameter_Effect = nil,
) -> Parameter_Effect {
    local: map[Buffer_Parameter]Parameter_Effect
    defer delete(local)
    query := seen if seen != nil else &local
    result: Parameter_Effect
    for fn, i in candidates {
        call := selected_arguments(fn, args, e)
        slot, known := call_parameter_index(call, index)
        member: Parameter_Effect
        if known { member = external_parameter_end(e, {fn, slot}, query) }
        if i == 0 { result = member }
        else if member != result { result = .Possible }
    }
    return result
}

external_call_ends_owner :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if !e.external_ends { return false }
    candidates := external_call_candidates(e, form, false)
    defer delete(candidates)
    if len(candidates) == 0 { return false }
    for _, i in form.items[1:] {
        if external_argument_end(e, candidates[:], form.items[1:], i) != .None { return true }
    }
    return false
}

external_lower_end :: proc(lowering: ^Ownership_IR_Lowering, form: CST_Form, block: int) {
    e := lowering.emitter
    if e == nil { return }
    ensure_emitter_indexes(e)
    if !e.external_ends { return }
    candidates: [dynamic]^Proc_Decl
    defer delete(candidates)
    for arg, i in form.items[1:] {
        owner, addressed := native_cleanup_address(arg)
        if !addressed { continue }
        place, found := ownership_ir_lookup_borrow_name(lowering, owner)
        if !found { continue }
        if candidates == nil {
            candidates = external_call_candidates(e, form, true)
            if len(candidates) == 0 { return }
        }
        end := external_argument_end(e, candidates[:], form.items[1:], i)
        if end == .None { continue }
        lowering.result.places[place].external_owner = true
        _ = ownership_ir_add_event(&lowering.result.graph, block, {
            kind = .Refresh, place = place, conditional = end == .Possible, span = arg.span,
        })
    }
}
