package kvist

import "core:strings"

// Eligible signatures only. Each result still needs a proof over every
// return path. Generic specializations use the ordinary lifecycle rules.
direct_named_return :: proc(fn: ^Proc_Decl) -> bool {
    if fn == nil || fn.returns.kind != .Named || len(fn.returns.named) < 2 ||
       len(fn.body) == 0 || len(fn.params) > 64 { return false }
    for param in fn.params {
        if param.has_default || strings.contains(param.ty, "$") { return false }
    }
    for ret in fn.returns.named {
        if type_text_is_slice(ret.ty) || type_text_is_string(ret.ty) { return true }
    }
    return false
}

// One-based value positions in form.items, indexed by formal parameter.
// Restrict the fast path to unambiguous complete calls. In particular a
// keyword used as a value needs the normal viability and diagnostic rules.
direct_named_arguments :: proc(fn: ^Proc_Decl, args: []CST_Form) -> []int {
    count := len(fn.params)
    if count == 0 || len(args) < count || len(args) > 2*count { return nil }
    named := first_keyword_arg_tail_start(args)
    if named >= 0 && (len(args)-named)%2 != 0 { return nil }
    if (named < 0 && len(args) != count) || (named >= 0 && named+(len(args)-named)/2 != count) { return nil }
    positions := make([]int, count)
    for arg, i in args {
        if named >= 0 && i >= named && (i-named)%2 == 0 { continue }
        param, found := ownership_ir_call_parameter_index(fn, args, named, i)
        if !found || positions[param] != 0 || arg.kind == .Keyword {
            delete(positions)
            return nil
        }
        positions[param] = i+1
    }
    return positions
}

// A result can borrow from several possible inputs without ever owning
// storage. Combining a borrow with an allocation is a different conflict:
// the caller cannot choose a destructor from the signature alone.
Named_Result_Origin :: struct {
    allocated: bool,
    inputs: u64, // Formal parameters, before substitution at a call.
}

Named_Result_Paths :: struct {
    origin: Named_Result_Origin,
    memo: ^map[Result_Dependency_Key]Named_Result_Origin,
}

named_result_origin :: proc(e: ^Emitter, fn: ^Proc_Decl, index: int) -> Named_Result_Origin {
    memo: map[Result_Dependency_Key]Named_Result_Origin
    defer delete(memo)
    return named_result_paths(e, fn, index, &memo, 0)
}

named_result_paths :: proc(
    e: ^Emitter, fn: ^Proc_Decl, index: int,
    memo: ^map[Result_Dependency_Key]Named_Result_Origin, depth: int,
) -> Named_Result_Origin {
    if e == nil || !direct_named_return(fn) || index < 0 || index >= len(fn.returns.named) || depth > 64 { return {} }
    result := fn.returns.named[index]
    if result.ownership != .Default || (!type_text_is_slice(result.ty) && result.ty != "string") { return {} }
    key := Result_Dependency_Key{decl = fn, result_index = index}
    if prior, ok := memo^[key]; ok { return prior }
    // A cycle may permute the actual arguments. Leave its origin unknown.
    memo^[key] = {}
    record_view_dependency(e, fn.name)
    paths := Named_Result_Paths{memo = memo}
    proof := Result_Path_Proof{e = e, named = &paths}
    frame := Result_Path_Frame{proof = &proof, key = key, depth = depth}
    if !result_path_body(frame, fn.body[:], true) { return {} }
    memo^[key] = paths.origin
    return paths.origin
}

// A destructure followed by returning every slot in order is a relay.
// Avoid inferring two independent cleanups from a repeated local, or
// overlooking a scope exit that already destroys a returned value.
named_tuple_relay :: proc(binding: Binding, tail: CST_Form, count: int) -> bool {
    if !binding.is_destructure || binding.or_modifier != "" || binding.deferred_delete ||
       binding.err_deferred_delete || binding.defer_with_cleanup || len(binding.pattern) != count ||
       decl_head_name(tail) != "return" || len(tail.items) != count+1 { return false }
    for name, i in binding.pattern {
        if name == "" || is_discard_binding_name(name) || contains_text(binding.pattern[:i], name) ||
           !result_symbol_maps_to_name(tail.items[i+1], name) { return false }
    }
    return true
}

// Follow only unchanged descriptors and slices of them. In particular,
// borrowing an expression that creates a temporary never proves that the
// borrow survives the forwarding call.
named_view_inputs :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string) -> u64 {
    if frame.depth > 64 { return 0 }
    next := frame
    next.depth += 1
    if decl_head_name(form) == "__kvist_slice" && len(form.items) == 4 {
        return named_view_inputs(next, form.items[1], ty)
    }
    if form.kind != .Symbol { return 0 }
    name := map_name(form.text)
    defer delete(name)
    fn := frame.key.decl
    if !result_path_stable(frame, name, ty, fn.body[:]) { return 0 }
    if local, found := result_path_lookup(frame, name); found {
        if local.cleanup || local.count != 1 || (local.ty != "" && local.ty != ty) { return 0 }
        next.locals = frame.locals[:local.scope]
        return named_view_inputs(next, local.value, ty)
    }
    for param, i in fn.params {
        if param.name == name && param.ty == ty && param.ownership != .Owned { return u64(1) << uint(i) }
    }
    return 0
}

named_result_value :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string, index, count: int) -> bool {
    paths := frame.proof.named
    e := frame.proof.e
    head := decl_head_name(form)
    if count == 1 {
        if head == "if" && len(form.items) == 4 {
            next := frame
            next.depth += 1
            return result_path_value(next, form.items[2], ty) && result_path_value(next, form.items[3], ty)
        }
        if form.kind == .List && len(form.items) > 0 && !form.items[0].local_call {
            if ty == "string" && direct_string_clone(e, form) {
                paths.origin.allocated = true
                return true
            }
            if head == "make" && len(form.items) == 3 && type_text_is_slice(ty) {
                elem, array := collection_element_type(ty)
                made, _, parsed := parse_type_text(form.items[1])
                defer delete(made)
                if !parsed || made != ty || !array || !type_text_is_plain_value(e, elem) { return false }
                paths.origin.allocated = true
                return true
            }
        }
        inputs := named_view_inputs(frame, form, ty)
        paths.origin.inputs |= inputs
        return inputs != 0
    }

    // Resolve in the defining procedure. A local at the outer call site
    // cannot shadow a helper inside a different procedure.
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol || form.items[0].local_call { return false }
    name := map_name(head)
    defer delete(name)
    if _, local := result_path_lookup(frame, name); local { return false }
    for param in frame.key.decl.params { if param.name == name { return false } }
    called, found := find_proc_decl(e, name)
    if !found || !direct_named_return(called) || len(called.returns.named) != count || called.returns.named[index].ty != ty { return false }
    args := form.items[1:]
    positions := direct_named_arguments(called, args)
    defer delete(positions)
    if len(positions) != len(called.params) || (len(positions) == 0 && len(args) != 0) { return false }
    origin := named_result_paths(e, called, index, paths.memo, frame.depth+1)
    if !origin.allocated && origin.inputs == 0 { return false }
    if origin.allocated { paths.origin.allocated = true }
    for slot, i in positions {
        if origin.inputs & (u64(1) << uint(i)) == 0 { continue }
        inputs := named_view_inputs(frame, form.items[slot], ty)
        if inputs == 0 { return false }
        paths.origin.inputs |= inputs
    }
    return true
}

Direct_Result :: struct {
    kind: Result_Lifecycle_Kind,
    slot: int, // One precise source, or zero for alternatives.
    sources: u128, // Actual argument positions, including intervening keywords.
    mixed: bool,
}

direct_named_result :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form, index: int) -> Direct_Result {
    if e == nil || fn == nil { return {} }
    if _, local := lookup_local_type(e, fn.name); local { return {} }
    origin := named_result_origin(e, fn, index)
    if origin.inputs == 0 {
        if origin.allocated { return {kind = .Owned_Delete} }
        return {}
    }
    if len(args) == 0 { return {} }
    positions, fallback: []int
    defer delete(fallback)
    if call, indexed := e.direct_returns[&args[0]]; indexed && len(call.arguments) == len(fn.params) &&
       call.arity == len(args) && fn == &e.decls[call.target].proc_decl {
        positions = call.arguments
    } else {
        fallback = direct_named_arguments(fn, args)
        positions = fallback
    }
    if len(positions) == 0 { return {} }
    result := Direct_Result{kind = .Borrowed, mixed = origin.allocated}
    if result.mixed { result.kind = .Unknown }
    for slot, i in positions {
        if origin.inputs & (u64(1) << uint(i)) == 0 { continue }
        result.slot = slot if result.sources == 0 else 0
        result.sources |= u128(1) << uint(slot-1)
    }
    return result
}
