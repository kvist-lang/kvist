package kvist

import "core:strings"

// Eligible signatures only. Each result still needs a proof over every
// return path. A slice descriptor can be tracked before Odin substitutes
// the element type. A bare type variable has no such representation.
direct_named_return :: proc(fn: ^Proc_Decl) -> bool {
    if fn == nil || fn.returns.kind != .Named || len(fn.returns.named) < 2 ||
       len(fn.body) == 0 || len(fn.params) > 64 { return false }
    for param in fn.params {
        if param.has_default { return false }
    }
    for ret in fn.returns.named {
        if type_text_is_slice(ret.ty) || type_text_is_string(ret.ty) || type_text_is_map(ret.ty) { return true }
    }
    return false
}

// A result can borrow from several possible inputs without ever owning
// storage. Combining a borrow with an allocation is a different conflict:
// the caller cannot choose a destructor from the signature alone.
Named_Result_Origin :: struct {
    allocated: bool,
    indirect: bool, // Input storage reached through a pointer or collection.
    literal, empty: bool, // Only the zero string is safe to delete alongside a clone.
    field: string, // A common direct field, or empty for unprojected/alternative sources.
    inputs: u64, // Formal parameters, before substitution at a call.
    operation: bool, // Retain the stricter protocol slice cleanup rules.
    changed: string, // Source spelling of a descriptor that lost its proof.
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

// An associated value carries no destructor. A text reader must identify
// existing storage on every exit, including a miss. The input mask can
// describe alternatives only when one field projection applies to all.
associated_text_origin_error :: proc(e: ^Emitter, fn: ^Proc_Decl) -> string {
    origin := named_result_origin(e, fn, 0)
    if origin.changed != "" || origin.allocated || (origin.inputs == 0 && !origin.literal && !origin.empty) {
        return "associated text needs a proven borrow or literal on every path"
    }
    for p, i in fn.params {
        if origin.inputs & (u64(1) << uint(i)) == 0 || p.ty == "string" { continue }
        record, known := find_struct_decl(e, p.ty)
        if !known || origin.field == "" { return "associated text needs a single projected field" }
        field, found := find_struct_field(record, origin.field)
        if !found || field.ty != "string" || field.owns_string {
            return "associated text needs a borrowed string field"
        }
    }
    return ""
}

named_result_paths :: proc(
    e: ^Emitter, fn: ^Proc_Decl, index: int,
    memo: ^map[Result_Dependency_Key]Named_Result_Origin, depth: int,
) -> Named_Result_Origin {
    if e == nil || !direct_named_return(fn) || index < 0 || index >= len(fn.returns.named) || depth > 64 { return {} }
    result := fn.returns.named[index]
    if result.ownership != .Default { return {} }
    if type_text_is_map(result.ty) {
        if !plain_storage_elements(result.ty) { return {} }
        for sibling, i in fn.returns.named {
            if i != index && !type_text_is_plain_value_scalar(sibling.ty) { return {} }
        }
    } else if !type_text_is_slice(result.ty) && result.ty != "string" { return {} }
    key := Result_Dependency_Key{decl = fn, result_index = index}
    if prior, ok := memo^[key]; ok { return prior }
    // A cycle may permute the actual arguments. Leave its origin unknown.
    memo^[key] = {}
    record_view_dependency(e, fn.name)
    if fn.operation_slice != .Unknown && type_text_is_slice(result.ty) {
        origin := Named_Result_Origin{allocated = fn.operation_slice == .Owned_Delete, inputs = fn.operation_slice_inputs, operation = true}
        memo^[key] = origin
        return origin
    }
    paths := Named_Result_Paths{memo = memo}
    proof := Result_Path_Proof{e = e, named = &paths}
    frame := Result_Path_Frame{proof = &proof, key = key, depth = depth}
    if !result_path_body(frame, fn.body[:], true) {
        if paths.origin.changed == "" {
            // An editor may be looking at the implementation alone, before
            // any extension is linked. Apply the same storage check to a
            // single slice with scalar siblings, never to two potential
            // owners of the same allocation.
            if !type_text_is_slice(result.ty) { return {} }
            for sibling, i in fn.returns.named {
                if index != i && !type_text_is_plain_value_scalar(sibling.ty) { return {} }
            }
            inputs: u64
            kind := try_storage_slot(e, fn, index, .Adapter, inputs = &inputs)
            if kind == .Unknown { return {} }
            origin := Named_Result_Origin{allocated = kind == .Owned_Delete, inputs = inputs}
            memo^[key] = origin
            return origin
        }
        // A reassignment can introduce a new source or a fresh allocation.
        // Keep compatible inputs for the audit, never infer a destructor.
        paths.origin = {changed = paths.origin.changed}
        for p, i in fn.params {
            if borrow_source_type(e, result.ty, p.ty) || named_slice_types(result.ty, p.ty) {
                paths.origin.inputs |= u64(1) << uint(i)
            }
        }
    }
    // A zero-only descriptor establishes neither an allocation nor a
    // static borrow. It can be joined with a proven owner on another exit.
    if type_text_is_map(result.ty) && !paths.origin.allocated { return {} }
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

// Forwarding []$T through a wrapper taking []$U preserves the descriptor.
// Odin still checks the actual element types of the call and the return.
named_slice_types :: proc(a, b: string) -> bool {
    return type_text_is_slice(a) && type_text_is_slice(b)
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
        if param.name == name && param.ownership != .Owned && (param.ty == ty || named_slice_types(param.ty, ty)) {
            return u64(1) << uint(i)
        }
    }
    return 0
}

// Project the descriptor, never the address of the enclosing record. Keep
// the field name from the declaration so it survives temporary name mapping.
named_text_source :: proc(frame: Result_Path_Frame, value: CST_Form, field := "") -> bool {
    if frame.depth > 64 { return false }
    origin := &frame.proof.named.origin
    if field == "" && value.kind == .String {
        if form_is_owned_result_zero_value(value, .String) { origin.empty = true }
        else { origin.literal = true }
        return true
    }
    if value.kind != .Symbol { return false }
    path := map_value_path(value.text)
    defer delete(path)
    name, projection := path, field
    if dot := strings.index_byte(path, '.'); dot > 0 {
        if field != "" || strings.contains(path[dot+1:], ".") || path[dot-1] == '^' {
            return projected_text_source(frame, value, field)
        }
        name, projection = path[:dot], path[dot+1:]
    }
    fn := frame.key.decl
    if local, found := result_path_lookup(frame, name); found {
        if projection != "" && (local.count != 1 || local.value.kind != .Symbol) {
            return projected_text_source(frame, value, field)
        }
        if local.cleanup || local.count != 1 || !result_path_stable(frame, name, local.ty, fn.body[:]) { return false }
        next := frame
        next.depth += 1
        next.locals = frame.locals[:local.scope]
        return named_text_source(next, local.value, projection)
    }
    for param, i in fn.params {
        if param.name != name || param.ownership == .Owned { continue }
        if projection != "" {
            record, found := find_struct_decl(frame.proof.e, param.ty)
            if !found { return false }
            member, exists := find_struct_field(record, projection)
            if !exists || member.ty != "string" { return false }
            projection = member.name
        } else if param.ty != "string" { return false }
        if !result_path_stable(frame, name, param.ty, fn.body[:]) { return false }
        if origin.inputs == 0 { origin.field = projection }
        else if origin.field != projection { origin.field = "" }
        origin.inputs |= u64(1) << uint(i)
        return true
    }
    return false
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
        if ty == "string" && head != "__kvist_slice" { return named_text_source(frame, form) }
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
    // Only a concrete receiver selects a method. A bare generic
    // declaration must not inherit one of its callers' adapters.
    reader := STATIC_PROTOCOLS && ty == "string" && index == 0 && count == 2
    if (reader || (EXPERIMENTAL_EXTENSIONS && type_text_is_slice(ty))) && e.captured_proc_specializations != nil &&
       ((!found && operation_contract(e, name) != nil) || (found && len(called.mapping_requirements) > 0)) {
        called, found = storage_forwarded_callee(frame, form, called)
    }
    if !found || !direct_named_return(called) || len(called.returns.named) != count { return false }
    returned := called.returns.named[index].ty
    if returned != ty && !named_slice_types(returned, ty) { return false }
    args := form.items[1:]
    positions, fallback := direct_call_arguments(e, called, args)
    defer delete(fallback)
    if len(positions) != len(called.params) || (len(positions) == 0 && len(args) != 0) { return false }
    origin := named_result_paths(e, called, index, paths.memo, frame.depth+1)
    if origin.changed != "" {
        paths.origin.changed = origin.changed
        return false
    }
    if !origin.allocated && origin.inputs == 0 && !origin.literal && !origin.empty { return false }
    paths.origin.literal = paths.origin.literal || origin.literal
    paths.origin.empty = paths.origin.empty || origin.empty
    paths.origin.operation = paths.origin.operation || origin.operation
    if origin.allocated { paths.origin.allocated = true }
    for slot, i in positions {
        if origin.inputs & (u64(1) << uint(i)) == 0 { continue }
        if ty == "string" && decl_head_name(form.items[slot]) != "__kvist_slice" {
            if origin.indirect {
                if !projected_text_source(frame, form.items[slot], "", root_only = true) { return false }
            } else if !named_text_source(frame, form.items[slot], origin.field) { return false }
            continue
        }
        inputs := named_view_inputs(frame, form.items[slot], called.params[i].ty)
        if inputs == 0 { return false }
        paths.origin.inputs |= inputs
    }
    return true
}

Direct_Result :: struct {
    kind: Result_Lifecycle_Kind,
    slot: int, // One precise source, or zero for alternatives.
    sources: u128, // Actual argument positions, including intervening keywords.
    mixed, operation, alternative: bool,
    field: string,
    changed: string,
}

direct_named_result :: proc(e: ^Emitter, declared: ^Proc_Decl, args: []CST_Form, index: int) -> Direct_Result {
    fn := declared
    if e == nil || fn == nil { return {} }
    if _, local := lookup_local_type(e, fn.name); local { return {} }
    if len(fn.mapping_requirements) > 0 {
        record_view_dependency(e, fn.name)
        if concrete, ok := managed_proc_specialization_for_args(e, fn, args); ok { fn = concrete }
    }
    origin := named_result_origin(e, fn, index)
    if origin.inputs == 0 {
        if origin.allocated && origin.literal { return {mixed = true} }
        if origin.allocated { return {kind = .Owned_Delete, operation = origin.operation} }
        if origin.literal || origin.empty { return {kind = .Borrowed} }
        return {changed = origin.changed}
    }
    if len(args) == 0 { return {} }
    positions, fallback := direct_call_arguments(e, fn, args)
    defer delete(fallback)
    if len(positions) == 0 { return {} }
    result := Direct_Result{kind = .Borrowed, mixed = origin.allocated, operation = origin.operation,
                            changed = origin.changed, field = origin.field, alternative = origin.literal || origin.empty}
    if result.mixed || origin.changed != "" { result.kind = .Unknown }
    for slot, i in positions {
        if origin.inputs & (u64(1) << uint(i)) == 0 { continue }
        result.slot = slot if result.sources == 0 else 0
        result.sources |= u128(1) << uint(slot-1)
    }
    return result
}

// A scalar status says nothing about who owns the accompanying buffer.
// Require every nonzero exit to produce an independent allocation. Check
// sibling expressions too: a call there could invalidate a returned local.
named_storage_exit :: proc(frame: Result_Path_Frame, exit: CST_Form, ty: string) -> bool {
    slot := frame.key.result_index
    for sibling, i in exit.items[1:] {
        if i != slot && sibling.kind != .Bool && sibling.kind != .Number && sibling.kind != .Symbol { return false }
    }
    value := exit.items[slot+1]
    if value.kind == .Nil { return true }
    if value.kind == .Symbol {
        name := map_name(value.text)
        defer delete(name)
        local, found := result_path_lookup(frame, name)
        if !found || local.cleanup || local.count != 1 || !result_local_intact(frame, exit, local) { return false }
        value = local.value
    }
    if decl_head_name(value) != "make" || len(value.items) < 2 || value.items[0].local_call { return false }
    made, _, ok := parse_type_text(value.items[1])
    defer delete(made)
    if !ok || made != ty || result_form_contains_return(value) { return false }
    frame.proof.named.origin.allocated = true
    return true
}
