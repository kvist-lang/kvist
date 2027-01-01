package kvist

import "core:fmt"
import "core:strings"

// A foreign call can populate a struct whose fields have no inferred
// allocation places. A definite deferred field cleanup still bounds the
// lifetime of values a reduction may return from that field.
ownership_ir_check_reduction_escape :: proc(
    lowering: ^Ownership_IR_Lowering, bindings: []Binding, body: []CST_Form, tail: bool,
) {
    e := lowering.emitter
    if len(body) < 2 || len(e.source_indices) == 0 { return }
    result := body[len(body)-1]
    if decl_head_name(result) == "return" && len(result.items) == 2 {
        result = result.items[1]
    } else if !tail { return }
    if decl, ok := find_proc_decl(e, lowering.result.name); ok && return_spec_is_non_owned_value(e, decl.returns) { return }
    cleanups := body[:len(body)-1]
    deferred: [dynamic]CST_Form
    defer delete(deferred)
    for stmt in cleanups {
        if decl_head_name(stmt) == "defer" { append(&deferred, stmt) }
    }
    if len(deferred) == 0 { return }
    scope := Reduction_Scope{bindings = bindings, body = body}
    for _, source_index in e.source_indices {
        source := &e.decls[source_index].source_decl
        if len(source.params) != 1 || !reduction_contains_views(source.item_ty) { continue }
        search := Reduction_Search{emitter = e, source = source, remaining = 512}
        defer delete_string_slice(&search.owners)
        reduction_item_receivers(&search, &scope, result)
        for owner in search.owners {
            for stmt in deferred {
                field, known := iterator_borrowed_field(e, source, stmt, owner)
                if !known { continue }
                defer delete(field)
                subject := fmt.aprintf("%s.%s", owner, field)
                if body_assigns_name(body, subject) { delete(subject); continue }
                append(&lowering.result.diagnostic_candidates, Ownership_IR_Diagnostic_Fact{
                    kind = .Borrowed_Escape,
                    certainty = .Conservative,
                    subject = subject,
                    span = result.span,
                })
            }
        }
    }
}

// Look through explicit returns and a single immutable result binding.
// More complex bodies need control-flow and mutation information.
reduction_forwarded_result :: proc(form: CST_Form) -> CST_Form {
    value := form
    for {
        if decl_head_name(value) == "return" && len(value.items) == 2 {
            value = value.items[1]
            continue
        }
        if decl_head_name(value) != "let" || len(value.items) != 3 { break }
        bindings, _, valid := parse_let_bindings(value.items[1])
        defer delete(bindings)
        if !valid || len(bindings) != 1 || bindings[0].is_destructure ||
           bindings[0].deferred_delete || bindings[0].err_deferred_delete || bindings[0].defer_with_cleanup ||
           !result_symbol_maps_to_name(value.items[2], bindings[0].name) { break }
        value = bindings[0].value
    }
    return value
}

// Ask which collection supplied the returned storage. A buffer of views
// owns its slots, while each element can still point into the iterator.
Reduction_Projection :: enum { Result, Elements, First_Result, Receiver }

// Search every returned reference field. A record may contain values
// from several sources, and several fields can share one backing buffer.
Reduction_Search :: struct {
    emitter: ^Emitter,
    source: ^Source_Decl,
    owners: [dynamic]string,
    remaining: int,
}

// Resolve a name in the frame where it was bound. A nested let can see
// its parent, while a procedure can cross that boundary only by mapping
// a formal parameter to the corresponding actual argument.
Reduction_Scope :: struct {
    bindings: []Binding,
    body: []CST_Form,
    parent: ^Reduction_Scope,
    params: []Param,
    args: []CST_Form,
}

reduction_mutates_binding :: proc(form: CST_Form, name: string) -> bool {
    if form.kind == .List && len(form.items) >= 2 {
        switch decl_head_name(form) {
        case "fn", "quote", "quasiquote": return false
        case "set!", "mut!", "addr", "inc!", "dec!", "toggle!", "negate!":
            if result_dependency_name(form.items[1], []string{name}) { return true }
        }
    }
    for item in form.items {
        if reduction_mutates_binding(item, name) { return true }
    }
    return false
}

reduction_item_receivers :: proc(
    search: ^Reduction_Search, scope: ^Reduction_Scope, call: CST_Form,
    projection := Reduction_Projection.Result, fields: []string = nil, depth := 0,
) {
    // Bound branching as well as depth in recursive record constructors.
    if depth > 24 || search.remaining <= 0 { return }
    search.remaining -= 1
    e, source := search.emitter, search.source
    if call.kind == .Symbol || decl_head_name(call) == "__kvist_field" {
        base, path, _, selected := field_path_place_parts(call)
        defer delete_string_slice(&path)
        if selected {
            // Keep the caller's suffix when a helper returns a subrecord.
            n := len(path)
            append(&path, ..fields)
            reduction_item_receivers(search, scope, base, projection, path[:], depth+1)
            resize(&path, n)
            return
        }
    }
    if call.kind == .Symbol {
        name := map_name(call.text)
        defer delete(name)
        for stmt in scope.body {
            if reduction_mutates_binding(stmt, name) { return }
        }
        bindings := scope.bindings
        i := len(bindings)-1
        for ; i >= 0; i -= 1 {
            if binding_declares_mapped_name(bindings[i], name) { break }
        }
        for later in bindings[i+1:] {
            if reduction_mutates_binding(later.value, name) { return }
        }
        // Only registered iterators may open implicitly by receiver type.
        // An explicit iterator call chooses its own projection, even if
        // several iterators take the same receiver.
        receiver := projection == .Receiver || (projection == .Elements && source.protocol_operation != "")
        if scope.parent == nil && receiver && len(fields) == 0 {
            if ty, known := lookup_local_type(e, name); known && ty == source.params[0].ty {
                if !binding_names_contain(search.owners[:], name) {
                    append(&search.owners, strings.clone(name))
                }
                // A cleanup can name either this receiver or an
                // immutable alias earlier in the same scope.
                if i < 0 || bindings[i].value.kind != .Symbol { return }
            }
        }
        if i >= 0 {
            binding := bindings[i]
            prior := scope^
            prior.bindings = bindings[:i]
            if binding.is_destructure {
                if len(binding.pattern) != 2 || binding.pattern[0] != name { return }
                reduction_item_receivers(search, &prior, binding.value, .First_Result, fields, depth+1)
                return
            }
            reduction_item_receivers(search, &prior, binding.value, projection, fields, depth+1)
            return
        }
        if scope.parent != nil {
            if scope.params == nil {
                reduction_item_receivers(search, scope.parent, call, projection, fields, depth+1)
                return
            }
            for param, i in scope.params {
                if name == param.name {
                    reduction_item_receivers(search, scope.parent, scope.args[i], projection, fields, depth+1)
                    return
                }
            }
        }
        return
    }
    // A shallow copy of literal slots still aliases each element's views.
    if call.kind == .Vector || (call.kind == .List && len(call.items) == 2 &&
       call.items[1].kind == .Vector && form_is_owned_constructor_result(call, e)) {
        slots := call if call.kind == .Vector else call.items[1]
        for slot in slots.items {
            reduction_item_receivers(search, scope, slot, .Result, fields, depth+1)
        }
        return
    }
    if call.kind != .List || len(call.items) < 2 { return }
    head := decl_head_name(call)
    args := call.items[1:]
    if head == "let" && len(args) >= 2 {
        // Nested owner scopes may each install a cleanup. Check the
        // same returned expression against the visible outer cleanup.
        for stmt in args[1:len(args)-1] {
            if decl_head_name(stmt) != "defer" { return }
        }
        local, _, ok := parse_let_bindings(args[0])
        defer delete(local)
        if !ok { return }
        inner := Reduction_Scope{parent = scope, bindings = local[:], body = args[1:]}
        reduction_item_receivers(search, &inner, args[len(args)-1], projection, fields, depth+1)
        return
    }
    if head == "return" && len(args) == 1 {
        reduction_item_receivers(search, scope, args[0], projection, fields, depth+1)
        return
    }
    if projection != .First_Result {
        mapped := map_name(head)
        defer delete(mapped)
        if _, record := find_struct_decl(e, mapped); record {
            for arg, i in args {
                field, ok := ownership_ir_struct_field_for_call_arg(e, call, i+1)
                if !ok || type_text_is_plain_value(e, field.ty) { continue }
                suffix := fields
                if len(fields) > 0 {
                    if fields[0] != field.name { continue }
                    suffix = fields[1:]
                }
                reduction_item_receivers(search, scope, arg, projection, suffix, depth+1)
            }
            return
        }
        switch head {
        case "slice", "odin-slice", "__kvist_slice", "string":
            reduction_item_receivers(search, scope, args[0], projection, fields, depth+1)
            return
        case "__kvist_index", "odin-get":
            if len(args) == 2 { reduction_item_receivers(search, scope, args[0], .Elements, fields, depth+1) }
            return
        }
        layout := transform_call_layout(call)
        if layout.kind == .Collect || layout.kind == .Fold {
            // Existing entries bypass the pipeline even with (take 0).
            if transform_copies_argument(call, layout.target) {
                reduction_item_receivers(search, scope, call.items[layout.target], .Elements, fields, depth+1)
            }
            if layout.kind == .Fold && !reduction_callback_borrows(e, call.items[layout.reducer], 2, 1, true) { return }
            if transform_passes_borrow(e, call.items[layout.transform], source.item_ty) {
                reduction_item_receivers(search, scope, call.items[layout.source], .Elements, fields, depth+1)
            }
            return
        }
    }
    if projection == .Elements && len(args) == 1 && result_symbol_maps_to_name(call.items[0], source.name) {
        reduction_item_receivers(search, scope, args[0], .Receiver, fields, depth+1)
        return
    }
    if result_symbol_maps_to_name(call.items[0], source.protocol_operation) {
        if projection == .Result && len(args) == 3 && reduction_callback_borrows(e, args[0], 2, 2) {
            reduction_item_receivers(search, scope, args[2], .Elements, fields, depth+1)
        }
        return
    }
    if projection != .First_Result && !call.items[0].local_call {
        mapped := map_name(head)
        defer delete(mapped)
        if fn := protocol_item_buffer(e, mapped); fn != nil {
            positions, fallback := direct_call_arguments(e, fn, args)
            defer delete(fallback)
            if len(positions) > 0 {
                item := fn.protocol_items[0]
                for pos, i in positions {
                    ty := fn.params[i].ty
                    if i == item.index || ty == fn.returns.single_ty {
                        reduction_item_receivers(search, scope, call.items[pos], .Elements, fields, depth+1)
                    } else if ty == item.name {
                        reduction_item_receivers(search, scope, call.items[pos], .Result, fields, depth+1)
                    }
                }
                return
            }
        }
    }
    if collection := collection_borrow_input(e, source, call, projection); collection > 0 {
        reduction_item_receivers(search, scope, call.items[collection], .Elements, fields, depth+1)
        return
    }
    if projection == .First_Result { return }
    name, decl, found := resolve_proc_call_decl(e, head)
    defer delete(name)
    if !found || decl == nil || len(decl.body) != 1 || decl.owns_result ||
       len(args) != len(decl.params) || decl.returns.kind != .Single ||
       type_text_is_plain_value(e, decl.returns.single_ty) { return }
    inner := Reduction_Scope{parent = scope, params = decl.params[:], args = args}
    reduction_item_receivers(search, &inner, decl.body[0], projection, fields, depth+1)
}

reduction_view_type :: proc(ty: string) -> bool {
    return ty == "string" || type_text_is_slice(ty)
}

// Fixed arrays are copied by value. Only their descriptors can borrow.
reduction_contains_views :: proc(ty: string) -> bool {
    item := ty
    for type_text_is_fixed_array(item) {
        inner, valid := collection_element_type(item)
        if !valid { return false }
        item = inner
    }
    return reduction_view_type(item)
}

// The item is last for reducers as well as indexed callbacks. Only the
// first result of a keep callback carries storage. Its flag can freely
// inspect the input, as can a reducer's early-termination condition.
reduction_callback_borrows :: proc(
    e: ^Emitter, callback: CST_Form, arity, outputs: int, reduced := false, flatten := false,
    selected: ^Proc_Decl = nil, next_item: ^string = nil,
) -> bool {
    fn: Proc_Literal
    if selected != nil {
        fn = {params = selected.params, returns = selected.returns, body = selected.body}
    } else if callback.kind == .Symbol {
        name, decl, ok := resolve_proc_call_decl(e, callback.text)
        defer delete(name)
        if !ok || decl == nil { return false }
        fn = {params = decl.params, returns = decl.returns, body = decl.body}
    } else {
        ok: bool
        fn, _, ok = parse_proc_literal_form(callback)
        if !ok { return false }
    }
    if len(fn.params) != arity { return false }
    ty := fn.returns.single_ty
    if outputs == 2 {
        if len(fn.returns.named) != 2 || fn.returns.named[1].ty != "bool" { return false }
        ty = fn.returns.named[0].ty
    }
    if flatten { ty = resolved_zero_type_text(e, ty, preserve_distinct = true) }
    projected_ty := ty
    if flatten {
        // A slice of descriptors owns only its slots. Flattening it
        // copies the descriptors, so their backing is not proven to
        // depend on the slot allocation. Fixed arrays are values.
        input := fn.params[0].ty
        if inner, array := collection_element_type(input); type_text_is_slice(input) &&
           array && !type_text_is_plain_value(e, inner) && ty == input { return false }
        item, array := collection_element_type(ty)
        if array {
            if type_text_is_dynamic_array(ty) {
                // Owning the slots does not own a record's string fields.
                if type_text_is_plain_value(e, item) || !shallow_copy_record_type(e, item) { return false }
            } else if !reduction_contains_views(item) { return false }
            projected_ty = item
        } else {
            // The callback constructs the receiver. Its reduce-step
            // implementation supplies the downstream item, which may
            // itself wrap a view in a record.
            member := transform_reduction_member(e, ty)
            if member == nil || type_text_is_plain_value(e, member.item) { return false }
            projected_ty = member.item
        }
    } else if !reduction_contains_views(ty) {
        // A reducer can package its item directly in the accumulator.
        // The dependency query inspects non-scalar fields individually.
        if _, record := find_struct_decl(e, ty); !record { return false }
    }
    if next_item != nil { next_item^ = projected_ty }
    query := Result_Dependency_Query{
        states = make(map[Result_Dependency_Key]Result_Dependency_State),
        projected = true,
        reduced = reduced && callback.kind == .List,
    }
    defer delete(query.states)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in fn.params { bind_local_type(e, p.name, p.ty) }
    dependent := result_dependency_body(e, fn.body[:], []string{fn.params[arity-1].name},
                                        ty, 0, outputs, &query, 0)
    return dependent && !query.uncertain
}

transform_passes_borrow :: proc(e: ^Emitter, form: CST_Form, item: string) -> bool {
    // Reuse the transform parser without consuming code generation names.
    counter := e.temp_counter
    defer e.temp_counter = counter
    steps, _, valid := parse_transform_steps(e, form)
    defer delete(steps)
    if !valid { return false }
    passes, _ := transform_borrow_chain(e, steps[:], item)
    return passes
}

// Both scratch storage and a deferred owner follow the same chain of
// views. Select keep against the item reaching this step, including any
// type change made by an earlier projection.
transform_borrow_chain :: proc(
    e: ^Emitter, steps: []Transform_Step, item: string, check_stores := false,
) -> (bool, Compile_Error) {
    input := item
    for step in steps {
        if step.kind == .Library { return false, {} }
        if transform_count_step(step.kind) || step.kind == .Distinct { continue }
        keep := step.kind == .Keep || step.kind == .Keep_Indexed
        indexed := step.kind == .Map_Indexed || step.kind == .Keep_Indexed
        selected: ^Proc_Decl
        if keep && step.callback.kind == .Symbol {
            name := map_name(step.callback.text)
            defer delete(name)
            selected, _ = keep_callback_member(e, step.callback, name, input, indexed)
        }
        if check_stores {
            if err := scratch_callback(e, step.callback, selected = selected); err.message != "" { return false, err }
        }
        if !transform_changes_value(step.kind) { continue }
        if !reduction_callback_borrows(e, step.callback, 2 if indexed else 1, 2 if keep else 1,
                                        flatten = step.kind == .Mapcat, selected = selected, next_item = &input) {
            return false, {}
        }
    }
    return true, {}
}

// A protocol may use the same names as the installed library. Only
// operations resolved inside that library have the shallow item contract.
reduction_collection_operation :: proc(e: ^Emitter, name: string) -> string {
    if !strings.contains(name, "__") { return "" }
    if _, shadowed := lookup_local_type(e, name); shadowed { return "" }
    idx, ok := e.decl_indices[name]
    if !ok { return "" }
    path := e.decls[idx].source_path
    shipped, installed := resolve_kvist_source_package_from_installed(path, "coll")
    defer delete(shipped)
    dir, _, known := source_package_dir(path)
    defer delete(dir)
    if !installed || !known || !paths_refer_to_same_file(dir, shipped) { return "" }
    return extension_display_name(name)
}

// Within the installed collection library a [T, bool] query projects one
// shallow item from its sole protocol receiver. Only the item can carry a
// borrow. Consult the declared item variable even when the receiver is
// preceded by a predicate or an index.
collection_item_query_input :: proc(e: ^Emitter, name: string, arity: int) -> int {
    fn, known := find_proc_decl(e, name)
    if !known || len(fn.params) != arity || len(fn.protocol_items) != 1 ||
       len(fn.returns.named) != 2 || fn.returns.named[1].ty != "bool" { return 0 }
    item := fn.protocol_items[0]
    if item.name == "" || fn.returns.named[0].ty != item.name { return 0 }
    return item.index + 1
}

// A receiver with associated item T can supply views to a [dynamic]T
// result. So can any additional T or [dynamic]T argument. This describes
// possible backing only. It cannot establish fresh storage or allow cleanup.
protocol_item_buffer :: proc(e: ^Emitter, name: string) -> ^Proc_Decl {
    if _, shadowed := lookup_local_type(e, name); shadowed { return nil }
    target := name
    if group, found := find_overload_decl(e, name); found {
        if group.derived_overload == nil { return nil }
        target = group.derived_overload.generic
    }
    fn, found := find_proc_decl(e, target)
    if !found || len(fn.protocol_items) != 1 || fn.returns.kind != .Single { return nil }
    elem, array := dynamic_array_element_type(fn.returns.single_ty)
    if !array || elem == "" || elem != fn.protocol_items[0].name { return nil }
    return fn
}

// Queries, callback projections and folds have distinct return contracts.
collection_borrow_input :: proc(
    e: ^Emitter, source: ^Source_Decl, call: CST_Form, projection: Reduction_Projection,
) -> int {
    name := map_name(decl_head_name(call))
    defer delete(name)
    short := reduction_collection_operation(e, name)
    if short == "" { return 0 }
    n := len(call.items)-1
    prefix := strings.trim_suffix(source.protocol_operation, "reduce_step")
    if !strings.has_suffix(prefix, "__") || !strings.has_prefix(name, prefix) { return 0 }
    if projection == .First_Result { return collection_item_query_input(e, name, n) }
    switch short {
    case "reduce_full":
        if projection == .Result && n == 3 && reduction_callback_borrows(e, call.items[1], 2, 1) { return 3 }
    case "nth":
        if n == 2 && projection == .Result { return 1 }
    case "first_item":
        if n == 1 { return 1 }
    case "map", "collect", "keep", "map_indexed", "keep_indexed":
        indexed := short == "map_indexed" || short == "keep_indexed"
        keep := short == "keep" || short == "keep_indexed"
        if n == 2 && reduction_callback_borrows(e, call.items[1], 2 if indexed else 1, 2 if keep else 1) { return 2 }
    }
    return 0
}

// A source can use named helpers for opening or pulling its cursor.
// Follow only calls that pass the original parameter through unchanged.
iterator_forwarded_body :: proc(e: ^Emitter, param: Param, body: []CST_Form) -> (Param, []CST_Form) {
    current, forms := param, body
    for depth := 0; depth < 24 && len(forms) == 1; depth += 1 {
        call := reduction_forwarded_result(forms[0])
        if call.kind != .List || len(call.items) != 2 ||
           !result_symbol_maps_to_name(call.items[1], current.name) { break }
        name, decl, found := resolve_proc_call_decl(e, decl_head_name(call))
        defer delete(name)
        if !found || decl == nil || len(decl.params) != 1 || decl.params[0].ty != current.ty { break }
        current, forms = decl.params[0], decl.body[:]
    }
    return current, forms
}

// Project the yielded result onto each reference field separately. Match
// that field to its constructor argument and a definite cleanup of the
// original receiver field. The done flag and slice bounds carry no storage.
iterator_borrowed_field :: proc(
    e: ^Emitter, source: ^Source_Decl, cleanup: CST_Form, owner: string,
) -> (string, bool) {
    if len(source.params) != 1 || len(source.body) != 1 { return "", false }
    receiver, opening := iterator_forwarded_body(e, source.params[0], source.body[:])
    if len(opening) != 1 { return "", false }
    init := reduction_forwarded_result(opening[0])
    if init.kind != .List || len(init.items) < 2 ||
       !result_symbol_maps_to_name(init.items[0], source.state_ty) { return "", false }
    next, known := find_proc_decl(e, source.next_name)
    if !known || len(next.params) != 1 || result_dependency_count(next) != 2 { return "", false }
    param, pull := iterator_forwarded_body(e, next.params[0], next.body[:])
    named := struct_args_use_named_fields(init.items[1:])
    for arg, i in init.items[1:] {
        if named && i%2 == 0 { continue }
        field, valid := ownership_ir_struct_field_for_call_arg(e, init, i+1)
        if !valid || type_text_is_plain_value(e, field.ty) { continue }
        value := arg
        // A native slice or a conversion from bytes to string still
        // points into the same input field, regardless of the bounds.
        for len(value.items) >= 2 {
            head := decl_head_name(value)
            if head != "string" && head != "slice" && head != "odin-slice" && head != "__kvist_slice" { break }
            value = value.items[1]
        }
        root, fields, _, projected := field_path_place_parts(value)
        defer delete_string_slice(&fields)
        if !projected || len(fields) != 1 || !result_symbol_maps_to_name(root, receiver.name) ||
           !form_definitely_cleans_parameter_field(cleanup, owner, fields[0], e) { continue }
        path := fmt.tprintf("%s.%s", param.name, field.name)
        if body_may_mutate_name(pull, path) || body_assigns_name(pull, param.name) { continue }
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        bind_local_type(e, param.name, param.ty)
        query := Result_Dependency_Query{
            states = make(map[Result_Dependency_Key]Result_Dependency_State),
            projected = true,
        }
        defer delete(query.states)
        if result_dependency_body(e, pull, []string{path}, source.item_ty, 0, 2, &query, 0) &&
           !query.uncertain { return strings.clone(fields[0]), true }
    }
    return "", false
}

// A fresh dynamic array of string or slice descriptors owns its slots.
// Shallow delete leaves the referenced bytes alone. Require every use
// to pass only the item onward. Custom cleanup, aliasing, mutation, capture
// and taking a slot address still need the ordinary escape check.
deferred_buffer_only_yields_items :: proc(
    e: ^Emitter, bindings: []Binding, index: int, body: []CST_Form,
) -> bool {
    binding := bindings[index]
    if !binding.deferred_delete || binding.defer_with_cleanup || binding.is_destructure ||
       binding.name == "" || binding.value.kind != .List { return false }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for b in bindings[:index] { bind_obvious_binding_types(e, b) }
    if transform_call_layout(binding.value).kind != .Collect {
        head := map_name(decl_head_name(binding.value))
        defer delete(head)
        // Only the installed library has a known shallow element contract.
        // Establish ownership separately from the protocol's item type.
        if reduction_collection_operation(e, head) == "" || binding.value.items[0].local_call ||
           !form_is_owned_result(binding.value, e) { return false }
    }
    bind_obvious_binding_types(e, binding)
    ty, known := lookup_local_type(e, binding.name)
    item, array := dynamic_array_element_type(ty)
    if !known || !array || !reduction_view_type(item) { return false }
    for b in bindings[index+1:] {
        if !buffer_only_yields_items(e, b.value, binding.name) { return false }
        bind_obvious_binding_types(e, b)
    }
    for form in body {
        if !buffer_only_yields_items(e, form, binding.name) { return false }
    }
    return true
}

buffer_only_yields_items :: proc(e: ^Emitter, form: CST_Form, name: string, depth := 0) -> bool {
    if depth > 12 { return false }
    if !result_dependency_name(form, []string{name}) { return true }
    if form.kind != .List || len(form.items) < 2 { return false }
    head := decl_head_name(form)
    if head == "return" && len(form.items) == 2 {
        return buffer_only_yields_items(e, form.items[1], name, depth+1)
    }
    // A record constructor stores each field independently. Accept it
    // only when every mention of the array selects a value by copy.
    mapped := map_name(head)
    defer delete(mapped)
    if _, record := find_struct_decl(e, mapped); record {
        for arg, i in form.items[1:] {
            if !result_dependency_name(arg, []string{name}) { continue }
            if _, field := ownership_ir_struct_field_for_call_arg(e, form, i+1); !field ||
               !buffer_only_yields_items(e, arg, name, depth+1) { return false }
        }
        return true
    }
    selected := 0
    for arg, i in form.items[1:] {
        if !result_dependency_name(arg, []string{name}) { continue }
        if selected != 0 || !result_symbol_maps_to_name(arg, name) { return false }
        selected = i+1
    }
    if selected == 0 { return false }
    if (head == "__kvist_index" || head == "odin-get") && len(form.items) == 3 { return selected == 1 }
    operation := reduction_collection_operation(e, mapped)
    if operation != "" && collection_item_query_input(e, mapped, len(form.items)-1) == selected { return true }
    if operation != "" && !form.items[0].local_call {
        if fn := protocol_item_buffer(e, mapped); fn != nil {
            positions, fallback := direct_call_arguments(e, fn, form.items[1:])
            defer delete(fallback)
            return len(positions) > 0 && positions[fn.protocol_items[0].index] == selected
        }
    }
    switch operation {
    case "nth", "first_item": return selected == 1
    case "map", "collect", "keep", "keep_indexed", "map_indexed":
        return selected == 2
    case "reduce_step", "reduce_full": return selected == 3
    }
    // A unary helper may be a generic reduction over the input. Recheck
    // its entire body so a capture of the array cannot hide in the step.
    if len(form.items) != 2 { return false }
    proc_name, decl, found := resolve_proc_call_decl(e, head)
    defer delete(proc_name)
    if !found || decl == nil || len(decl.params) != 1 || len(decl.body) != 1 ||
       decl.returns.kind != .Single || !reduction_view_type(decl.returns.single_ty) { return false }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    bind_local_type(e, decl.params[0].name, decl.params[0].ty)
    return buffer_only_yields_items(e, decl.body[0], decl.params[0].name, depth+1)
}
