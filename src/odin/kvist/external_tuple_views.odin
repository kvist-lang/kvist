package kvist

// Forwarders may publish through a declared view, but cannot replace a
// local, take its address, or end an owner while computing the result.
external_forwarding_body :: proc(e: ^Emitter, forms: []CST_Form) -> bool {
    for form in forms {
        if _, addressed := native_cleanup_address(form); addressed { return false }
        if len(form.items) == 0 { continue }
        if form.kind == .List {
            if form.items[0].local_call { return false }
            switch decl_head_name(form) {
            case "set!", "addr", "mut", "delete", "defer", "errdefer", "odin", "raw-odin", "free": return false
            case:
                if external_call_ends_owner(e, form) { return false }
            }
        }
        if !external_forwarding_body(e, form.items[:]) { return false }
    }
    return true
}

// Unlike the may-borrow query, every return must have a source. Map its
// parameter indices back to actuals before comparing overload candidates.
external_projection_call :: proc(
    e: ^Emitter, form: CST_Form, index, count: int, query: ^Projection_Query, depth: int,
) -> Projection_Source {
    if depth > 64 || len(form.items) > 65 { return {} }
    // IR lowering and emission must agree before local type inference.
    // Keep every arity-compatible overload for this proof.
    candidates := external_call_candidates(e, form, false)
    defer delete(candidates)
    if len(candidates) == 0 { return {} }
    args := form.items[1:]
    common: Projection_Source
    for fn, i in candidates {
        if result_dependency_count(fn) != count { return {} }
        source := projection_result(e, fn, index, query, depth)
        if source.inputs == 0 { return {} }
        positions, fallback := direct_call_arguments(e, fn, args)
        defer delete(fallback)
        if len(positions) != len(fn.params) { return {} }
        mask := source.inputs
        source.inputs = 0
        for position, j in positions {
            if mask & (u64(1) << uint(j)) == 0 { continue }
            if position <= 0 || position > len(args) { return {} }
            source.inputs |= u64(1) << uint(position-1)
        }
        if i > 0 && common != source { return {} }
        common = source
    }
    return common
}

// Keep the source in the enclosing lexical scope. A temporary or a
// branch-local pool cannot justify a view used after the branch.
external_tuple_view :: proc(e: ^Emitter, form: CST_Form, ty: string, index, count: int) -> bool {
    when !EXTERNAL_OWNERS { return false }
    if ty not_in e.external_views || decl_head_name(form) != "if" || len(form.items) != 4 { return false }
    if !external_forwarding_body(e, form.items[1:2]) { return false }
    for arm in form.items[2:] {
        if decl_head_name(arm) == "if" {
            if !external_tuple_view(e, arm, ty, index, count) { return false }
            continue
        }
        query := Projection_Query{external = true}
        defer delete(query.results)
        source := external_projection_call(e, arm, index, count, &query, 0)
        if source.ty != ty || !source.view { return false }
        for arg, i in arm.items[1:] {
            if source.inputs & (u64(1) << uint(i)) == 0 {
                if !external_forwarding_body(e, arm.items[1+i:2+i]) { return false }
                continue
            }
            raw, addressed := native_cleanup_address(arg)
            if !addressed {
                if arg.kind != .Symbol { return false }
                raw = arg.text
            }
            name := map_name(raw)
            defer delete(name)
            local := lookup_local_binding(e, name)
            if local == nil || (!addressed && local.ty != ty) { return false }
        }
    }
    return true
}

// Assign within the actual control-flow arm. A second assignment at the
// join would overwrite the provenance of the first alternative.
external_lower_tuple_arm :: proc(
    lowering: ^Ownership_IR_Lowering, binding: Binding, call: CST_Form, views: []int, entry: int,
) -> int {
    block := entry
    query := Projection_Query{external = true}
    defer delete(query.results)
    for name, i in binding.pattern {
        if is_discard_binding_name(name) { continue }
        source := external_projection_call(lowering.emitter, call, i, len(views), &query, 0)
        if source.inputs == 0 { continue }
        origins: [dynamic]Borrow_Origin
        defer delete(origins)
        external_input_origins(lowering, call, source.inputs, &origins)
        if views[i] < 0 { views[i] = ownership_ir_add_borrow_place(lowering, name, binding.target_span) }
        block = ownership_ir_assign_origins(lowering, views[i], call, block, origins[:])
    }
    return block
}
