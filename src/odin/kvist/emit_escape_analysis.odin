package kvist

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

returned_binding_name :: proc(form: CST_Form) -> (string, bool) {
    if form.kind == .Symbol {
        return map_name(form.text), true
    }
    if form.kind == .List && len(form.items) == 2 &&
       form.items[0].kind == .Symbol && form.items[0].text == "return" &&
       form.items[1].kind == .Symbol {
        return map_name(form.items[1].text), true
    }
    return "", false
}

borrowed_view_owner_has_nested_owned_value :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if native_split_projection(e, form) && form_produces_owned_value(form.items[1].items[1], e) {
        return true
    }
    owners := form_borrow_owner_args(form, e)
    if len(owners) > 0 {
        for owner in owners { if form_has_nested_owned_value(owner, e) { return true } }
        return false
    }
    return form_has_nested_owned_value(form, e)
}

let_return_error :: proc(e: ^Emitter, bindings: []Binding, body: []CST_Form) -> (Compile_Error, bool) {
    if len(body) == 0 {
        return {}, false
    }
    #partial switch local_slice_result(e, bindings, body) {
    case .Loses_Allocation_Info:
        return Compile_Error{
            message = "cannot return this local dynamic array as a slice because its capacity or allocator may be lost. Return the dynamic array or an owned copy",
            span = body[0].span,
        }, true
    case .Partial:
        return Compile_Error{
            message = "cannot return a partial slice of a local allocation that will be released. Return the owner or an owned copy",
            span = body[0].span,
        }, true
    }
    returned_name, ok_name := returned_binding_name(body[len(body)-1])
    if !ok_name {
        return {}, false
    }
    for binding in bindings {
        if binding.name != returned_name {
            continue
        }
        if form_is_borrowed_view_result(binding.value, e) &&
           borrowed_view_owner_has_nested_owned_value(e, binding.value) {
            return Compile_Error{
                message = "cannot return a borrowed view that depends on an owned intermediate; return an owned result or keep the pipeline local",
                span = binding.value.span,
            }, true
        }
    }
    return {}, false
}

form_mentions_binding_name :: proc(form: CST_Form, name: string) -> bool {
    #partial switch form.kind {
    case .Symbol:
        return map_name(form.text) == name
    case .List, .Vector, .Brace, .Set:
        for item in form.items {
            if form_mentions_binding_name(item, name) {
                return true
            }
        }
    }
    return false
}

form_mentions_any_binding_name :: proc(form: CST_Form, names: []string) -> bool {
    for name in names {
        if form_mentions_binding_name(form, name) {
            return true
        }
    }
    return false
}

binding_names_contain :: proc(names: []string, name: string) -> bool {
    for existing in names {
        if existing == name {
            return true
        }
    }
    return false
}

binding_names_append_unique :: proc(names: ^[dynamic]string, name: string) {
    if name == "" || binding_names_contain(names[:], name) {
        return
    }
    append(names, name)
}

set_bang_assigned_name :: proc(form: CST_Form) -> (string, bool) {
    if form.kind != .List || len(form.items) != 3 || form.items[0].kind != .Symbol || form.items[0].text != "set!" {
        return "", false
    }
    if form.items[1].kind != .Symbol {
        return "", false
    }
    return map_name(form.items[1].text), true
}

type_text_is_non_owned_scalar :: proc(text: string) -> bool {
    switch strings.trim_space(text) {
    case "bool", "int", "i64", "f64", "float", "rune", "byte", "typeid", "rawptr":
        return true
    }
    return false
}

type_text_is_plain_value_scalar :: proc(text: string) -> bool {
    switch strings.trim_space(text) {
    case "bool", "int", "i8", "i16", "i32", "i64", "i128",
         "uint", "u8", "u16", "u32", "u64", "u128", "uintptr",
         "f16", "f32", "f64", "float",
         "complex32", "complex64", "complex128",
         "rune", "byte", "typeid":
        return true
    }
    return false
}

type_text_is_plain_value :: proc(e: ^Emitter, text: string, depth: int = 0) -> bool {
    if depth > 16 {
        return false
    }
    trimmed := strings.trim_space(text)
    if type_text_is_plain_value_scalar(trimmed) {
        return true
    }
    if type_text_is_fixed_array(trimmed) && !strings.has_prefix(trimmed, "[^]") {
        close := strings.index(trimmed, "]")
        return close > 1 && close+1 < len(trimmed) &&
               type_text_is_plain_value(e, trimmed[close+1:], depth+1)
    }
    if struct_decl, ok_struct := find_struct_decl(e, trimmed); ok_struct {
        for field in struct_decl.fields {
            if field.owns_string ||
               field.owns_dynamic_array ||
               !type_text_is_plain_value(e, field.ty, depth+1) {
                return false
            }
        }
        return true
    }
    if union_decl, ok_union := find_union_decl(e, trimmed); ok_union {
        for variant in union_decl.variants {
            if !type_text_is_plain_value(e, variant.ty, depth+1) {
                return false
            }
        }
        return true
    }
    return type_name_is_plain_scalar(e, trimmed, depth)
}

type_name_is_plain_scalar :: proc(e: ^Emitter, name: string, depth: int) -> bool {
    ensure_emitter_indexes(e)
    if name not_in e.enum_indices && name not_in e.const_indices { return false }
    // A generic type can hide an enum or alias of the same name.
    for local in e.local_types {
        if local.ty == "typeid" && strings.trim_prefix(local.name, "$") == name { return false }
        if !strings.contains(local.ty, "$") { continue }
        params := generic_type_params_in_text(local.ty)
        defer delete(params)
        if generic_param_in_slice(params[:], name) { return false }
    }
    // A package alias of a scalar or enum has the same storage as its
    // target. Only follow whole declared names. A pointer or view carrying
    // an enum still depends on the storage that contains it.
    current := name
    for level in depth..=16 {
        if current in e.enum_indices || type_text_is_plain_value_scalar(current) { return true }
        idx, found := e.const_indices[current]
        if !found || !e.decls[idx].const_decl.is_type_alias { return false }
        // Distinct changes nominal identity, not the storage of the scalar.
        // Continue proving the underlying name. Pointer, slice and aggregate
        // spellings still fail the whole-name lookup.
        current = strings.trim_prefix(e.decls[idx].const_decl.type_alias, "distinct ")
    }
    return false
}

return_spec_is_non_owned_value :: proc(e: ^Emitter, returns: Return_Spec) -> bool {
    if returns.kind != .Single {
        return false
    }
    // Keep the established direct-scalar behavior. Aggregates use the stricter
    // plain-value classification so strings, pointers, slices, and owned
    // collections nested in them still participate in escape analysis.
    return type_text_is_non_owned_scalar(returns.single_ty) ||
           type_text_is_plain_value(e, returns.single_ty)
}

// Escape checking precedes ordinary let emission. Preserve the lexical
// scope here too, including locals whose type is not known yet.
bind_deferred_local :: proc(e: ^Emitter, binding: Binding) {
    if binding.is_destructure || binding.is_result_binding {
        for name in binding.pattern { bind_local_type(e, name, "") }
    } else if binding.name != "" {
        ty, _ := obvious_binding_type(e, binding)
        bind_local_type(e, binding.name, ty)
    }
}

// A fresh array can still carry a view stored into one of its elements.
// Follow direct writes to a local, independently of its allocation size.
track_deferred_view_stores :: proc(e: ^Emitter, form: CST_Form, names: ^[dynamic]string) {
    if form.kind != .List || len(form.items) < 2 { return }
    target := form.items[1]
    switch decl_head_name(form) {
    case "do", "block", "if", "when":
        for item in form.items[1:] { track_deferred_view_stores(e, item, names) }
        return
    case "set!":
        if len(target.items) != 3 || !(is_symbol(target.items[0], "__kvist_index") ||
           is_symbol(target.items[0], "odin-get")) { return }
        target = target.items[1]
    case:
        if !form_is_native_append(e, form) { return }
        if len(target.items) == 2 && (is_symbol(target.items[0], "addr") || is_symbol(target.items[0], "mut")) {
            target = target.items[1]
        }
    }
    if target.kind != .Symbol { return }
    name := map_name(strings.trim_prefix(target.text, "&"))
    for value in form.items[2:] {
        if form_is_inferred_borrowed_view_of_tracked_name(e, value, names[:]) {
            binding_names_append_unique(names, name)
            return
        }
        if value.kind == .Symbol && form_mentions_any_binding_name(value, names[:]) {
            ty, _ := lookup_local_type(e, name)
            if item, array := collection_element_type(ty); array && type_text_is_slice(item) {
                binding_names_append_unique(names, name)
                return
            }
        }
    }
    delete(name)
}

body_escape_deferred_binding_span_names :: proc(e: ^Emitter, forms: []CST_Form, names: []string, returns: Return_Spec) -> (Span, bool) {
    scoped_names := make([dynamic]string, len(names))
    defer delete(scoped_names)
    copy(scoped_names[:], names)

    for form in forms {
        if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol && form.items[0].text == "return" {
            if span, ok := form_escape_deferred_binding_span_names(e, form, scoped_names[:], returns); ok {
                return span, true
            }
        }
        track_deferred_view_stores(e, form, &scoped_names)
        if assigned_name, ok_assigned := set_bang_assigned_name(form); ok_assigned &&
           form_may_escape_deferred_binding_names(e, form.items[2], scoped_names[:], returns) {
            binding_names_append_unique(&scoped_names, assigned_name)
        }
    }
    if returns.kind != .None && len(forms) > 0 {
        return form_escape_deferred_binding_span_names(e, forms[len(forms)-1], scoped_names[:], returns)
    }
    return {}, false
}

body_may_escape_deferred_binding_names :: proc(e: ^Emitter, forms: []CST_Form, names: []string, returns: Return_Spec) -> bool {
    _, ok := body_escape_deferred_binding_span_names(e, forms, names, returns)
    return ok
}

body_may_escape_deferred_binding :: proc(e: ^Emitter, forms: []CST_Form, name: string, returns: Return_Spec) -> bool {
    names: [dynamic]string
    defer delete(names)
    append(&names, name)
    return body_may_escape_deferred_binding_names(e, forms, names[:], returns)
}

switch_escape_deferred_binding_span_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> (Span, bool) {
    if len(form.items) < 5 || len(form.items)%2 == 0 { return {}, false }
    query: Result_Dependency_Query
    defer delete(query.states)
    fn := Proc_Decl{returns = returns}
    count := result_dependency_count(&fn)
    for i in 0..<count {
        if result_dependency_expr(e, form, names, result_dependency_type(&fn, i), i, count, &query, 0) {
            return form.span, true
        }
    }
    return {}, false
}

switch_may_escape_deferred_binding_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> bool {
    _, ok := switch_escape_deferred_binding_span_names(e, form, names, returns)
    return ok
}

switch_may_escape_deferred_binding :: proc(e: ^Emitter, form: CST_Form, name: string, returns: Return_Spec) -> bool {
    names: [dynamic]string
    defer delete(names)
    append(&names, name)
    return switch_may_escape_deferred_binding_names(e, form, names[:], returns)
}

form_returns_independent_call_result :: proc(e: ^Emitter, form: CST_Form, names: []string = nil) -> bool {
    if e == nil || form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return false
    }
    if native_result_is_measurement(e, form) { return true }
    // strings.replace can return the original input with was_allocation=false.
    // The other known native text allocators provide independent storage.
    // tprintf uses the caller's temp allocator, independently of its inputs.
    if (form_is_owned_alloc_call(form, .String, e) &&
        !imported_interop_call_matches(e, form.items[0].text, "core:strings", "replace")) ||
       imported_interop_call_matches(e, form.items[0].text, "core:strings", "concatenate") ||
       form.items[0].text == "fmt.tprintf" || form.items[0].text == "fmt/tprintf" ||
       imported_interop_call_matches(e, form.items[0].text, "core:fmt", "tprintf") {
        return true
    }
    _, proc_decl, _ := resolve_direct_source_call(e, form.items[0].text, form.items[1:])
    if proc_decl == nil {
        return false
    }
    if proc_decl.returns.kind == .Named {
        return false
    }
    contract := procedure_result_ownership_contract(proc_decl, e)
    defer procedure_ownership_contract_delete(&contract)
    if proc_decl.returns.kind != .Single { return false }
    if contract.result_flow != .Owned {
        if proc_decl.returns.single_ty != "string" { return false }
        // A helper may return a fresh copy on success and a string
        // literal on failure. Neither branch borrows the deferred input.
        proof := Result_Path_Proof{e = e, seen = make(map[Result_Dependency_Key]bool), allow_copies = true}
        defer delete(proof.seen)
        return result_path_proc(&proof, {decl = proc_decl})
    }
    // A new table owns its buckets. Plain entries need no other
    // storage. For string keys we must also prove which argument
    // supplies the bytes. Use the concrete call type for generic code.
    if type_text_is_map(proc_decl.returns.single_ty) && !contract.result_uncertain {
        for param in proc_decl.params { if param.ownership == .Owned { return false } }
        if ty, known := obvious_form_type(e, form); known {
            key, value, table := map_type_parts(ty)
            if !table || !type_text_is_plain_value(e, value) { return false }
            if type_text_is_plain_value(e, key) { return true }
            if key == "string" && len(names) > 0 {
                source, _, proven := map_key_call_source(e, form, selected = proc_decl)
                return proven && !result_dependency_name(source, names)
            }
        }
    }
    return strings.trim_space(proc_decl.returns.single_ty) == "string" ||
           type_text_has_managed_lifecycle(e, proc_decl.returns.single_ty)
}

// An indexed scalar is a copy, even when a closure captures the map to
// compute it. Only use the original owner's type. Other tracked names may
// be aliases, enclosing aggregates, or values with unrelated types.
deferred_scalar_map_lookup :: proc(e: ^Emitter, form: CST_Form, names: []string) -> bool {
    if len(names) == 0 || form.kind != .List || len(form.items) < 3 ||
       !(is_symbol(form.items[0], "__kvist_index") || is_symbol(form.items[0], "odin-get")) ||
       form.items[1].kind != .Symbol {
        return false
    }
    target := map_name(form.items[1].text)
    defer delete(target)
    if target != names[0] { return false }
    ty, known := lookup_local_type(e, target)
    if !known { return false }
    _, value, is_map := map_type_parts(ty)
    return is_map && type_text_is_plain_value_scalar(value)
}

form_escape_deferred_binding_span_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> (Span, bool) {
    if !form_mentions_any_binding_name(form, names) {
        return {}, false
    }
    if return_spec_is_non_owned_value(e, returns) {
        return {}, false
    }
    if form_is_borrowed_view_of_tracked_name(form, names) {
        return {}, false
    }
    // The selected text can depend on the input, never on the delimiter,
    // limit or index used to locate it.
    if native_split_projection(e, form) && !form_mentions_any_binding_name(form.items[1].items[1], names) {
        return {}, false
    }
    if deferred_scalar_map_lookup(e, form, names) { return {}, false }
    // Taking the address of a slot retains a dependency on the map itself.
    if form.kind == .List && len(form.items) == 2 && is_symbol(form.items[0], "addr") &&
       deferred_scalar_map_lookup(e, form.items[1], names) {
        return form.items[1].items[1].span, true
    }
    // Independently constructed text does not borrow its inputs; managed
    // results retain or clone their children. Cleaning up an input resource
    // therefore does not invalidate these results.
    if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
        if _, called, found := resolve_proc_call_decl(e, form.items[0].text);
           found && called != nil && called.returns.kind == .Named {
            // Diagnose the call result, including native views passed as
            // arguments; those views can be used locally but cannot escape
            // through a borrowing multi-result call after deferred cleanup.
            dependency := call_results_dependency(e, form, called, names)
            if dependency == .Independent { return {}, false }
            if dependency == .Dependent { return form.span, true }
        }
    }
    if form_returns_independent_call_result(e, form, names) { return {}, false }

    #partial switch form.kind {
    case .Symbol:
        return form.span, true
    case .Vector, .Brace, .Set:
        // A contextual Data literal copies native text and retains Data
        // children. Its backing storage does not borrow these bindings.
        // Native aggregate literals still need the recursive check below.
        if returns.kind == .Single && type_text_is_managed_value(e, returns.single_ty) {
            return {}, false
        }
        for item in form.items {
            if span, ok := form_escape_deferred_binding_span_names(e, item, names, returns); ok {
                return span, true
            }
        }
        return {}, false
    case .List:
        if len(form.items) == 0 || form.items[0].kind != .Symbol {
            for item in form.items {
                if span, ok := form_escape_deferred_binding_span_names(e, item, names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        }
        switch form.items[0].text {
        case "return":
            // Only pair explicit values with declared slots when arity
            // matches. A single forwarded call can supply several results.
            separate := returns.kind == .Named && len(returns.named) == len(form.items)-1
            for returned, index in form.items[1:] {
                if separate && type_text_is_plain_value(e, returns.named[index].ty) { continue }
                if span, ok := form_escape_deferred_binding_span_names(e, returned, names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        case "let":
            bindings, _, ok_bind := parse_let_bindings(form.items[1])
            if !ok_bind {
                if len(form.items) >= 3 {
                    return body_escape_deferred_binding_span_names(e, form.items[2:], names, returns)
                }
                return {}, false
            }
            push_local_type_scope(e)
            defer pop_local_type_scope(e)
            scoped_names := make([dynamic]string, len(names))
            defer delete(scoped_names)
            copy(scoped_names[:], names)
            for binding in bindings {
                if binding.name != "" && form_may_escape_deferred_binding_names(e, binding.value, scoped_names[:], returns) {
                    binding_names_append_unique(&scoped_names, binding.name)
                }
                bind_deferred_local(e, binding)
            }
            if len(form.items) >= 3 {
                return body_escape_deferred_binding_span_names(e, form.items[2:], scoped_names[:], returns)
            }
            return {}, false
        case "do":
            if len(form.items) >= 2 {
                return body_escape_deferred_binding_span_names(e, form.items[1:], names, returns)
            }
            return {}, false
        case "if":
            if len(form.items) >= 3 {
                if span, ok := form_escape_deferred_binding_span_names(e, form.items[2], names, returns); ok {
                    return span, true
                }
            }
            if len(form.items) >= 4 {
                if span, ok := form_escape_deferred_binding_span_names(e, form.items[3], names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        case "type-case":
            return switch_escape_deferred_binding_span_names(e, form, names, returns)
        case "match":
            for i := 3; i < len(form.items); i += 2 {
                if span, ok := form_escape_deferred_binding_span_names(e, form.items[i], names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        case "with-allocator", "with-temp-allocator":
            if len(form.items) >= 3 {
                return body_escape_deferred_binding_span_names(e, form.items[2:], names, returns)
            }
            return {}, false
        case:
            for item in form.items[1:] {
                if span, ok := form_escape_deferred_binding_span_names(e, item, names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        }
    }
    return {}, false
}

form_may_escape_deferred_binding_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> bool {
    _, ok := form_escape_deferred_binding_span_names(e, form, names, returns)
    return ok
}

form_may_escape_deferred_binding :: proc(e: ^Emitter, form: CST_Form, name: string, returns: Return_Spec) -> bool {
    names: [dynamic]string
    defer delete(names)
    append(&names, name)
    return form_may_escape_deferred_binding_names(e, form, names[:], returns)
}

binding_names_remove :: proc(names: ^[dynamic]string, name: string) {
    for i := len(names[:]) - 1; i >= 0; i -= 1 {
        if names[i] == name {
            ordered_remove(names, i)
        }
    }
}

form_value_carries_deferred_binding_names :: proc(e: ^Emitter, form: CST_Form, names: []string) -> bool {
    if !form_mentions_any_binding_name(form, names) {
        return false
    }
    #partial switch form.kind {
    case .Symbol:
        name := map_name(form.text)
        defer delete(name)
        return binding_names_contain(names, name)
    case .Vector, .Brace, .Set:
        for item in form.items {
            if form_value_carries_deferred_binding_names(e, item, names) {
                return true
            }
        }
        return false
    case .List:
        if len(form.items) == 0 || form.items[0].kind != .Symbol {
            return false
        }
        // A view carries a lifetime dependency, not ownership of its backing
        // value. Borrow escape diagnostics handle that relation separately.
        if form_is_inferred_borrowed_view_of_tracked_name(e, form, names) {
            return false
        }
        head := form.items[0].text
        switch head {
        case "let":
            if len(form.items) < 3 {
                return false
            }
            bindings, _, ok_bind := parse_let_bindings(form.items[1])
            if !ok_bind {
                return false
            }
            defer delete(bindings)
            scoped_names := make([dynamic]string, len(names))
            defer delete(scoped_names)
            copy(scoped_names[:], names)
            for binding in bindings {
                carries := form_value_carries_deferred_binding_names(e, binding.value, scoped_names[:])
                if binding.name != "" {
                    binding_names_remove(&scoped_names, binding.name)
                    if carries {
                        binding_names_append_unique(&scoped_names, binding.name)
                    }
                }
            }
            return len(form.items) > 2 &&
                   form_value_carries_deferred_binding_names(e, form.items[len(form.items)-1], scoped_names[:])
        case "do":
            return len(form.items) > 1 &&
                   form_value_carries_deferred_binding_names(e, form.items[len(form.items)-1], names)
        case "if":
            if len(form.items) >= 3 && form_value_carries_deferred_binding_names(e, form.items[2], names) {
                return true
            }
            return len(form.items) >= 4 && form_value_carries_deferred_binding_names(e, form.items[3], names)
        case "return":
            for item in form.items[1:] {
                if form_value_carries_deferred_binding_names(e, item, names) {
                    return true
                }
            }
            return false
        case "quote", "quasiquote", "fn":
            return false
        }
        if form_is_struct_or_union_constructor(e, form) {
            for item in form.items[1:] {
                if form_value_carries_deferred_binding_names(e, item, names) {
                    return true
                }
            }
            return false
        }
        // A returned record can carry a borrowed field into a consuming
        // store without the constructor itself consuming that field.
        query := Result_Dependency_Query{trace_views = true}
        defer delete(query.states)
        called, mask := borrowed_call_inputs(e, form, names, &query)
        if called != nil && called.returns.kind == .Single &&
           record_result_borrows_input(e, called, 0, mask, &query) { return true }
        for item, item_index in form.items[1:] {
            if call_arg_transfers_owned_result(e, form, item_index+1) &&
               form_value_carries_deferred_binding_names(e, item, names) {
                return true
            }
        }
    }
    return false
}

// A deferred delete observes its variable at scope exit. An exchange of
// two owned slices in the same let preserves both cleanup duties. Two
// direct aliases of separate owners can also trade views with each other,
// but exchanging an owner with an alias would invalidate that guarantee.
deferred_slice_owner :: proc(e: ^Emitter, scope: []Binding, name: string) -> (owner, ty: string) {
    target := name
    alias: string
    defer delete(alias)
    for i := len(scope)-1; i >= 0; i -= 1 {
        binding := scope[i]
        if binding.name != target { continue }
        value := binding.value
        if !binding.deferred_delete {
            if target != name || binding.is_typed || binding.defer_with_cleanup || value.kind != .Symbol { return }
            alias = map_name(value.text)
            if alias == name { return }
            target = alias
            continue
        }
        if binding.is_destructure || value.kind != .List || len(value.items) < 2 { return }
        slice := ""
        if is_symbol(value.items[0], "make") && len(value.items) == 3 && value.items[1].kind == .Symbol {
            slice = value.items[1].text
        } else {
            // For two borrowed aliases the owners themselves never move.
            // Require the declared native slice type of their initializers.
            if target == name { return }
            _, decl, known := resolve_proc_call_decl(e, decl_head_name(value))
            if !known || decl == nil || decl.returns.kind != .Single { return }
            slice = decl.returns.single_ty
        }
        if !type_text_is_slice(slice) || !type_text_is_plain_value_scalar(slice[2:]) ||
           (binding.is_typed && binding.ty != slice) { return }
        return binding.name, slice
    }
    return
}

// The temporary must have exactly one use and there can be no exit,
// call or intervening statement between the two assignments.
deferred_slice_exchange :: proc(
    e: ^Emitter, form: CST_Form, bindings, scope: []Binding, tracked := "",
) -> bool {
    if len(scope) < 2 || len(form.items) != 4 || len(form.items[1].items) != 2 ||
       len(bindings) != 1 || bindings[0].is_destructure || bindings[0].name == "" { return false }
    temporary := bindings[0].name
    left, first := set_bang_assigned_name(form.items[2])
    defer delete(left)
    right, second := set_bang_assigned_name(form.items[3])
    defer delete(right)
    if !first || !second || left == right || left == temporary || right == temporary ||
       !result_symbol_maps_to_name(bindings[0].value, left) ||
       !result_symbol_maps_to_name(form.items[2].items[2], right) ||
       !result_symbol_maps_to_name(form.items[3].items[2], temporary) { return false }
    a, x := deferred_slice_owner(e, scope, left)
    b, y := deferred_slice_owner(e, scope, right)
    return a != "" && b != "" && a != b && x == y && (tracked == "" || a == tracked || b == tracked) &&
           (a == left) == (b == right)
}

// Reuse a proof across a nested let only when none of the original
// binding names are hidden. This includes destructuring and alias names.
visible_deferred_slice_scope :: proc(outer, bindings: []Binding) -> []Binding {
    if len(outer) < 2 { return nil }
    shadows: [dynamic]string
    defer delete(shadows)
    for binding in bindings { binding_declared_names_append(binding, &shadows) }
    for binding in outer {
        if binding_names_contain(shadows[:], binding.name) { return nil }
    }
    return outer
}

form_deferred_transfer_span_names :: proc(
    e: ^Emitter, form: CST_Form, names: []string, scope: []Binding = nil,
) -> (Span, bool) {
    if !form_mentions_any_binding_name(form, names) {
        return {}, false
    }
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        #partial switch form.kind {
        case .List, .Vector, .Brace, .Set:
            for item in form.items {
                if span, ok := form_deferred_transfer_span_names(e, item, names); ok {
                    return span, true
                }
            }
        }
        return {}, false
    }

    head := form.items[0].text
    switch head {
    case "quote", "quasiquote", "fn":
        return {}, false
    case "delete":
        for item in form.items[1:] {
            if form_value_carries_deferred_binding_names(e, item, names) {
                return item.span, true
            }
        }
        return {}, false
    case "return":
        for item in form.items[1:] {
            if form_value_carries_deferred_binding_names(e, item, names) {
                return item.span, true
            }
            if span, ok := form_deferred_transfer_span_names(e, item, names); ok {
                return span, true
            }
        }
        return {}, false
    case "set!":
        if len(form.items) == 3 {
            if span, ok := form_deferred_transfer_span_names(e, form.items[2], names); ok {
                return span, true
            }
            if form_value_carries_deferred_binding_names(e, form.items[2], names) {
                return form.items[2].span, true
            }
        }
        return {}, false
    case "let":
        if len(form.items) < 3 {
            return {}, false
        }
        bindings, _, ok_bind := parse_let_bindings(form.items[1])
        if !ok_bind {
            return {}, false
        }
        defer delete(bindings)
        if deferred_slice_exchange(e, form, bindings[:], scope, names[0]) { return {}, false }
        inner := visible_deferred_slice_scope(scope, bindings[:])
        scoped_names := make([dynamic]string, len(names))
        defer delete(scoped_names)
        copy(scoped_names[:], names)
        for binding in bindings {
            if span, ok := form_deferred_transfer_span_names(e, binding.value, scoped_names[:]); ok {
                return span, true
            }
            carries := form_value_carries_deferred_binding_names(e, binding.value, scoped_names[:])
            if binding.name != "" {
                binding_names_remove(&scoped_names, binding.name)
                if carries {
                    binding_names_append_unique(&scoped_names, binding.name)
                }
            }
        }
        for item in form.items[2:] {
            if span, ok := form_deferred_transfer_span_names(e, item, scoped_names[:], inner); ok {
                return span, true
            }
        }
        return {}, false
    }

    // Only propagate the proof through non-binding control forms.
    inner: []Binding
    switch head {
    case "do", "block", "if", "when", "while": inner = scope
    }
    for item, item_index in form.items[1:] {
        consumes_arg := (form_is_native_append(e, form) && item_index+1 >= 2) ||
                        call_arg_targets_owned_param(e, form, item_index+1)
        if consumes_arg && form_value_carries_deferred_binding_names(e, item, names) {
            return item.span, true
        }
        if span, ok := form_deferred_transfer_span_names(e, item, names, inner); ok {
            return span, true
        }
    }
    return {}, false
}

let_defer_transfer_error :: proc(e: ^Emitter, bindings: []Binding, body: []CST_Form) -> (Compile_Error, bool) {
    for binding, binding_index in bindings {
        if !binding.deferred_delete && !binding.defer_with_cleanup {
            continue
        }
        delete_name, ok_delete_name := binding_delete_target_name(binding)
        if !ok_delete_name {
            continue
        }
        names: [dynamic]string
        defer delete(names)
        append(&names, delete_name)
        conflict_span := Span{}
        conflict := false
        for alias_binding in bindings[binding_index+1:] {
            if span, ok := form_deferred_transfer_span_names(e, alias_binding.value, names[:]); ok {
                conflict_span = span
                conflict = true
                break
            }
            carries := form_value_carries_deferred_binding_names(e, alias_binding.value, names[:])
            if alias_binding.name != "" {
                binding_names_remove(&names, alias_binding.name)
                if carries {
                    binding_names_append_unique(&names, alias_binding.name)
                }
            }
        }
        if !conflict {
            for item in body {
                if span, ok := form_deferred_transfer_span_names(e, item, names[:], bindings); ok {
                    conflict_span = span
                    conflict = true
                    break
                }
            }
        }
        if !conflict {
            continue
        }
        marker := ":defer"
        if binding.defer_with_cleanup {
            marker = ":defer-with"
            if binding.cleanup.kind == .Symbol {
                marker = fmt.tprintf(":defer-with %s", binding.cleanup.text)
            }
        }
        return Compile_Error{
            message = fmt.tprintf(
                "`%s` has `%s` cleanup, but ownership is transferred before scope exit; remove `%s` to transfer ownership, or pass an owned copy",
                delete_name,
                marker,
                marker,
            ),
            span = conflict_span,
        }, true
    }
    return {}, false
}

body_escape_owned_temp_result_span_names :: proc(e: ^Emitter, forms: []CST_Form, names: []string, returns: Return_Spec) -> (Span, bool) {
    scoped_names := make([dynamic]string, len(names))
    defer delete(scoped_names)
    copy(scoped_names[:], names)

    for form in forms {
        if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol && form.items[0].text == "return" {
            if span, ok := form_escape_owned_temp_result_span_names(e, form, scoped_names[:], returns); ok {
                return span, true
            }
        }
        track_owned_temp_result_assignments(e, form, &scoped_names, returns)
    }
    if returns.kind != .None && len(forms) > 0 {
        return form_escape_owned_temp_result_span_names(e, forms[len(forms)-1], scoped_names[:], returns)
    }
    return {}, false
}

body_may_escape_owned_temp_result_names :: proc(e: ^Emitter, forms: []CST_Form, names: []string, returns: Return_Spec) -> bool {
    _, ok := body_escape_owned_temp_result_span_names(e, forms, names, returns)
    return ok
}

body_may_escape_owned_temp_result :: proc(e: ^Emitter, forms: []CST_Form, returns: Return_Spec) -> bool {
    return body_may_escape_owned_temp_result_names(e, forms, nil, returns)
}

switch_escape_owned_temp_result_span_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> (Span, bool) {
    if len(form.items) < 4 {
        return {}, false
    }
    i := 2
    for i < len(form.items) {
        if i+1 >= len(form.items) {
            return {}, false
        }
        if span, ok := form_escape_owned_temp_result_span_names(e, form.items[i+1], names, returns); ok {
            return span, true
        }
        i += 2
    }
    return {}, false
}

switch_may_escape_owned_temp_result_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> bool {
    _, ok := switch_escape_owned_temp_result_span_names(e, form, names, returns)
    return ok
}

switch_may_escape_owned_temp_result :: proc(e: ^Emitter, form: CST_Form, returns: Return_Spec) -> bool {
    return switch_may_escape_owned_temp_result_names(e, form, nil, returns)
}

form_is_borrowed_view_of_tracked_name :: proc(
    form: CST_Form,
    names: []string,
) -> bool {
    if form.kind != .List || len(form.items) < 2 ||
       form.items[0].kind != .Symbol ||
       form.items[0].text != "odin-slice" {
        return false
    }
    source := form.items[1]
    if source.kind != .Symbol {
        return false
    }
    source_name := map_name(source.text)
    defer delete(source_name)
    return binding_names_contain(names, source_name)
}

form_is_inferred_borrowed_view_of_tracked_name :: proc(
    e: ^Emitter,
    form: CST_Form,
    names: []string,
) -> bool {
    for owner in form_borrow_owner_args(form, e) {
        if owner.kind != .Symbol { continue }
        name := map_name(owner.text)
        defer delete(name)
        if binding_names_contain(names, name) { return true }
    }
    return false
}

binding_declared_names_append :: proc(binding: Binding, names: ^[dynamic]string) {
    if binding.target.kind == .Vector || binding.target.kind == .Brace {
        pattern_names: [dynamic]string
        if _, ok_pattern := validate_data_pattern_names(binding.target, &pattern_names, true); ok_pattern {
            for name in pattern_names {
                binding_names_append_unique(names, name)
            }
        }
        delete(pattern_names)
        if binding.is_data_destructure || binding.target.kind == .Brace {
            return
        }
    }
    if binding.is_destructure || binding.is_result_binding {
        for name in binding.pattern {
            binding_names_append_unique(names, name)
        }
        return
    }
    binding_names_append_unique(names, binding.name)
}

track_owned_temp_result_assignments :: proc(e: ^Emitter, form: CST_Form, names: ^[dynamic]string, returns: Return_Spec) {
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return
    }
    head := form.items[0].text
    if head == "set!" && len(form.items) == 3 {
        if assigned_name, ok_assigned := set_bang_assigned_name(form); ok_assigned &&
           form_may_escape_owned_temp_result_names(e, form.items[2], names[:], returns) {
            binding_names_append_unique(names, assigned_name)
        }
        return
    }
    switch head {
    case "let":
        bindings, _, ok_bind := parse_let_bindings(form.items[1])
        if !ok_bind {
            if len(form.items) >= 3 {
                for body_form in form.items[2:] {
                    track_owned_temp_result_assignments(e, body_form, names, returns)
                }
            }
            return
        }
        defer delete(bindings)

        scoped_names := make([dynamic]string, len(names[:]))
        defer delete(scoped_names)
        copy(scoped_names[:], names[:])

        local_names: [dynamic]string
        defer delete(local_names)
        for binding in bindings {
            binding_declared_names_append(binding, &local_names)
            if binding.is_destructure &&
               len(binding.pattern) > 0 &&
               binding.pattern[0] != "" &&
               form_may_escape_owned_temp_result_names(e, binding.value, scoped_names[:], returns) {
                binding_names_append_unique(&scoped_names, binding.pattern[0])
            } else if !binding.is_destructure &&
                      binding.name != "" &&
                      form_may_escape_owned_temp_result_names(e, binding.value, scoped_names[:], returns) {
                binding_names_append_unique(&scoped_names, binding.name)
            }
        }
        if len(form.items) >= 3 {
            for body_form in form.items[2:] {
                track_owned_temp_result_assignments(e, body_form, &scoped_names, returns)
            }
        }
        for name in scoped_names {
            if !binding_names_contain(names[:], name) && !binding_names_contain(local_names[:], name) {
                binding_names_append_unique(names, name)
            }
        }
    case "do":
        for item in form.items[1:] {
            track_owned_temp_result_assignments(e, item, names, returns)
        }
    case "if":
        if len(form.items) >= 3 {
            track_owned_temp_result_assignments(e, form.items[2], names, returns)
        }
        if len(form.items) >= 4 {
            track_owned_temp_result_assignments(e, form.items[3], names, returns)
        }
    case "type-case":
        i := 2
        for i < len(form.items) {
            if i+1 >= len(form.items) {
                return
            }
            track_owned_temp_result_assignments(e, form.items[i+1], names, returns)
            i += 2
        }
    case "match":
        for i := 3; i < len(form.items); i += 2 {
            track_owned_temp_result_assignments(e, form.items[i], names, returns)
        }
    case "with-allocator", "with-temp-allocator":
        if len(form.items) >= 3 {
            for item in form.items[2:] {
                track_owned_temp_result_assignments(e, item, names, returns)
            }
        }
    case:
        for item in form.items[1:] {
            track_owned_temp_result_assignments(e, item, names, returns)
        }
    }
}

form_escape_owned_temp_result_span_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> (Span, bool) {
    if len(names) == 0 && form_is_owned_temp_escape_result(form, e) {
        return form.span, true
    }
    if len(names) > 0 && return_spec_is_non_owned_value(e, returns) {
        return {}, false
    }

    #partial switch form.kind {
    case .Symbol:
        if binding_names_contain(names, map_name(form.text)) {
            return form.span, true
        }
        return {}, false
    case .Vector, .Brace, .Set:
        for item in form.items {
            if span, ok := form_escape_owned_temp_result_span_names(e, item, names, returns); ok {
                return span, true
            }
        }
        return {}, false
    case .List:
        if form_is_borrowed_view_of_tracked_name(form, names) {
            return {}, false
        }
        if len(form.items) == 0 || form.items[0].kind != .Symbol {
            if len(names) > 0 {
                for item in form.items {
                    if span, ok := form_escape_owned_temp_result_span_names(e, item, names, returns); ok {
                        return span, true
                    }
                }
                return {}, false
            }
            if !return_spec_is_non_owned_value(e, returns) {
                return form.span, true
            }
            return {}, false
        }
        switch form.items[0].text {
        case "return":
            for returned in form.items[1:] {
                if span, ok := form_escape_owned_temp_result_span_names(e, returned, names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        case "let":
            bindings, _, ok_bind := parse_let_bindings(form.items[1])
            if !ok_bind {
                if len(form.items) >= 3 {
                    return body_escape_owned_temp_result_span_names(e, form.items[2:], names, returns)
                }
                return {}, false
            }
            scoped_names := make([dynamic]string, len(names))
            defer delete(scoped_names)
            copy(scoped_names[:], names)
            for binding in bindings {
                if binding.is_destructure &&
                   len(binding.pattern) > 0 &&
                   binding.pattern[0] != "" &&
                   form_may_escape_owned_temp_result_names(e, binding.value, scoped_names[:], returns) {
                    binding_names_append_unique(&scoped_names, binding.pattern[0])
                } else if !binding.is_destructure &&
                          binding.name != "" &&
                          form_may_escape_owned_temp_result_names(e, binding.value, scoped_names[:], returns) {
                    binding_names_append_unique(&scoped_names, binding.name)
                }
            }
            if len(form.items) >= 3 {
                return body_escape_owned_temp_result_span_names(e, form.items[2:], scoped_names[:], returns)
            }
            return {}, false
        case "do":
            if len(form.items) >= 2 {
                return body_escape_owned_temp_result_span_names(e, form.items[1:], names, returns)
            }
            return {}, false
        case "if":
            if len(form.items) >= 3 {
                if span, ok := form_escape_owned_temp_result_span_names(e, form.items[2], names, returns); ok {
                    return span, true
                }
            }
            if len(form.items) >= 4 {
                if span, ok := form_escape_owned_temp_result_span_names(e, form.items[3], names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        case "type-case":
            return switch_escape_owned_temp_result_span_names(e, form, names, returns)
        case "match":
            for i := 3; i < len(form.items); i += 2 {
                if span, ok := form_escape_owned_temp_result_span_names(e, form.items[i], names, returns); ok {
                    return span, true
                }
            }
            return {}, false
        case "with-allocator", "with-temp-allocator":
            if len(form.items) >= 3 {
                return body_escape_owned_temp_result_span_names(e, form.items[2:], names, returns)
            }
            return {}, false
        case:
            if len(names) > 0 {
                for item in form.items[1:] {
                    if span, ok := form_escape_owned_temp_result_span_names(e, item, names, returns); ok {
                        return span, true
                    }
                }
                return {}, false
            }
            if !return_spec_is_non_owned_value(e, returns) {
                return form.span, true
            }
            return {}, false
        }
    }
    return {}, false
}

form_may_escape_owned_temp_result_names :: proc(e: ^Emitter, form: CST_Form, names: []string, returns: Return_Spec) -> bool {
    _, ok := form_escape_owned_temp_result_span_names(e, form, names, returns)
    return ok
}

form_may_escape_owned_temp_result :: proc(e: ^Emitter, form: CST_Form, returns: Return_Spec) -> bool {
    return form_may_escape_owned_temp_result_names(e, form, nil, returns)
}

// A transformed into copies the seed's entries into fresh storage. An
// ordinary array cleanup releases the slots, not the backing of borrowed
// text. Keep checking that backing separately, and never exempt aliases,
// captured seed references or a user-provided destructor.
deferred_array_only_copies_entries :: proc(e: ^Emitter, bindings: []Binding, index: int, body: []CST_Form) -> bool {
    seed := bindings[index]
    if !seed.deferred_delete || seed.defer_with_cleanup || seed.is_destructure || seed.name == "" { return false }
    ty, known := lookup_local_type(e, seed.name)
    elem, array := dynamic_array_element_type(native_array_type(e, ty))
    if !known || !array || (elem != "string" && elem != "Data" &&
       !type_text_is_plain_value(e, elem) && !shallow_copy_record_type(e, elem)) { return false }
    only_seed := proc(form: CST_Form, name: string) -> bool {
        if !result_dependency_name(form, {name}) { return true }
        call := form
        if decl_head_name(call) == "return" && len(call.items) == 2 { call = call.items[1] }
        layout := transform_call_layout(call)
        if !transform_copies_argument(call, layout.target) ||
           !result_symbol_maps_to_name(call.items[layout.target], name) { return false }
        for part, slot in call.items {
            if slot != layout.target && result_dependency_name(part, {name}) { return false }
        }
        return true
    }
    for later in bindings[index+1:] {
        if binding_declares_mapped_name(later, seed.name) || !only_seed(later.value, seed.name) { return false }
    }
    for form in body {
        if !only_seed(form, seed.name) { return false }
    }
    return true
}

let_defer_return_error :: proc(
    e: ^Emitter,
    bindings: []Binding,
    body: []CST_Form,
    last_in_proc: bool,
    returns: Return_Spec,
) -> (Compile_Error, bool) {
    // The REPL inserts this internal wrapper only when retained storage has a
    // real clone operation. It snapshots the tail before this let's deferred
    // cleanup runs. Keep the exception at the exact generated REPL boundary;
    // ordinary function returns still use the normal escape analysis.
    if e.repl_debug_enabled &&
       len(body) > 0 &&
       form_is_repl_snapshot_call(body[len(body)-1]) {
        return {}, false
    }
    for binding, binding_index in bindings {
        if !binding.deferred_delete && !binding.defer_with_cleanup {
            continue
        }
        delete_name, ok_delete_name := binding_delete_target_name(binding)
        if !ok_delete_name {
            continue
        }
        names: [dynamic]string
        defer delete(names)
        append(&names, delete_name)
        // This check runs before emitting the let, so its locals are not
        // in scope yet. An unknown type must also hide any outer namesake.
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for alias_binding, i in bindings {
            if i > binding_index && alias_binding.name != "" && form_may_escape_deferred_binding_names(e, alias_binding.value, names[:], returns) {
                binding_names_append_unique(&names, alias_binding.name)
            }
            bind_deferred_local(e, alias_binding)
        }
        if err_span, ok := body_escape_deferred_binding_span_names(e, body, names[:], returns); ok {
            if deferred_record_inputs_independent(e, bindings, binding_index, body) { continue }
            if deferred_array_only_copies_entries(e, bindings, binding_index, body) { continue }
            when CORE_COLLECTIONS {
                if deferred_buffer_only_yields_items(e, bindings, binding_index, body) { continue }
            }
            marker := ":defer"
            if binding.defer_with_cleanup {
                marker = ":defer-with"
                if binding.cleanup.kind == .Symbol {
                    marker = fmt.tprintf(":defer-with %s", binding.cleanup.text)
                }
            }
            return Compile_Error{
                message = fmt.tprintf(
                    "returned value depends on `%s`, but `%s` cleans up `%s` when this scope exits, leaving the returned value invalid; return an owned copy, keep the dependent value inside this scope, or remove `%s` to transfer ownership",
                    delete_name,
                    marker,
                    delete_name,
                    marker,
                ),
                span    = err_span,
            }, true
        }
    }
    return {}, false
}

let_errdefer_tail_error :: proc(bindings: []Binding, last_in_proc: bool) -> (Compile_Error, bool) {
    if last_in_proc {
        return {}, false
    }
    for binding in bindings {
        if binding.err_deferred_delete {
            return Compile_Error{
                message = ":errdefer is only supported in tail-position let forms",
                span    = binding.target_span,
            }, true
        }
    }
    return {}, false
}

// An item from a temporary native array can be retained as Data or copied
// as a scalar. A native view of it cannot outlive the array's cleanup.
// Check explicit exits inside loops separately from the tail of a let.
temporary_item_escape :: proc(
    e: ^Emitter, forms: []CST_Form, names: []string, tail := false, owner := "",
) -> (Compile_Error, bool) {
    for form, i in forms {
        head := decl_head_name(form)
        if head == "quote" || head == "quasiquote" || head == "fn" { continue }
        at_tail := tail && i == len(forms)-1
        if head == "let" && len(form.items) >= 3 {
            bindings, _, parsed := parse_let_bindings(form.items[1])
            defer delete(bindings)
            if parsed {
                inner: [dynamic]string
                defer delete(inner)
                append(&inner, ..names)
                for binding in bindings {
                    if err, bad := temporary_item_escape(e, []CST_Form{binding.value}, inner[:], owner = owner); bad { return err, true }
                    if owner != "" && (binding.deferred_delete || binding.defer_with_cleanup || binding.err_deferred_delete) &&
                       temporary_item_dependency(binding.value, inner[:]) {
                        return {message = "cannot separately clean up storage borrowed from an owned group", span = binding.target_span}, true
                    }
                    track_temporary_item_binding(e, binding, &inner, owner != "")
                }
                if err, bad := temporary_item_escape(e, form.items[2:], inner[:], at_tail, owner); bad { return err, true }
                continue
            }
        }
        if head == "for" && len(form.items) >= 3 && form.items[1].kind == .Vector {
            binding := form.items[1]
            inner, bound: [dynamic]string
            defer delete(inner)
            defer delete(bound)
            append(&inner, ..names)
            append_for_shadow_names(binding, &bound)
            for name in bound { binding_names_remove(&inner, name) }
            // Inner bindings only carry the outer item's lifetime if
            // the iterable or transform actually uses that item.
            for part in binding.items[for_source_index(binding):] {
                if temporary_item_dependency(part, names) {
                    append(&inner, ..bound[:])
                    break
                }
            }
            if err, bad := temporary_item_escape(e, form.items[2:], inner[:], owner = owner); bad { return err, true }
            continue
        }
        if EXPERIMENTAL_EXTENSIONS && head == "delete" && len(form.items) == 2 &&
           (form.items[1].kind == .Symbol || decl_head_name(form.items[1]) == "__kvist_index") &&
           temporary_item_dependency(form.items[1], names) {
            return {message = "cannot delete storage borrowed from a temporary or owned group", span = form.items[1].span}, true
        }
        if owner != "" && nested_storage_mutation(e, form, head, names) {
            return {message = "cannot replace or resize storage managed by a nested result destructor", span = form.span}, true
        }
        returned := head == "return" || at_tail
        stores := head == "set!" || form_is_native_append(e, form)
        if returned || stores {
            values := []CST_Form{form}
            if head == "return" { values = form.items[1:] }
            if stores && len(form.items) >= 2 { values = form.items[2:] }
            for value, idx in values {
                if !temporary_item_dependency(value, names) { continue }
                ty := ""
                if stores {
                    ty, _ = obvious_form_type(e, value)
                    if head == "set!" {
                        if target, known := obvious_form_type(e, form.items[1]); known {
                            // Managed assignment retains or moves the value.
                            if type_text_is_managed_value(e, target) { continue }
                            ty = target
                        }
                    } else if type_text_is_managed_value(e, ty) && form_produces_owned_managed_type(e, value, ty) {
                        // append requires an owned reference of its own.
                        continue
                    }
                } else if e.current_proc_returns.kind == .Single {
                    ty = e.current_proc_returns.single_ty
                } else if idx < len(e.current_proc_returns.named) {
                    ty = e.current_proc_returns.named[idx].ty
                }
                // A loop or let can shadow the owner's name with a row.
                // Only a whole nested result can transfer its destructor.
                if returned && owner != "" && nested_array_type(ty) && result_symbol_maps_to_name(value, owner) { continue }
                if returned && owner != "" && nested_independent_array(e, value) { continue }
                if type_text_is_plain_value(e, ty) ||
                   (!stores && type_text_is_managed_value(e, ty)) ||
                   (type_text_is_string(ty) && form_returns_independent_call_result(e, value)) { continue }
                if owner != "" {
                    return {message = "value may borrow from an owned group. Copy the item or return the complete result", span = value.span}, true
                }
                return Compile_Error{
                    message = "value may borrow from a temporary array element. Copy the value or bind the array and keep it alive",
                    span = value.span,
                }, true
            }
        }
        if len(form.items) > 0 {
            if err, bad := temporary_item_escape(e, form.items[:], names, owner = owner); bad { return err, true }
        }
    }
    return {}, false
}

temporary_item_dependency :: proc(form: CST_Form, names: []string) -> bool {
    if form.kind == .Symbol {
        text := form.text
        if dot := strings.index(text, "."); dot > 0 { text = text[:dot] }
        name := map_name(text)
        defer delete(name)
        return contains_text(names, name)
    }
    if head := decl_head_name(form); head == "quote" || head == "quasiquote" { return false }
    for item in form.items {
        if temporary_item_dependency(item, names) { return true }
    }
    return false
}

track_temporary_item_binding :: proc(e: ^Emitter, binding: Binding, names: ^[dynamic]string, nested := false) {
    derived := temporary_item_dependency(binding.value, names[:])
    if nested && derived && nested_independent_array(e, binding.value) { derived = false }
    if derived && form_returns_independent_call_result(e, binding.value) {
        if ty, known := obvious_form_type(e, binding.value); known && type_text_is_string(ty) {
            derived = false
        }
    }
    declared: [dynamic]string
    defer delete(declared)
    binding_declared_names_append(binding, &declared)
    for name in declared {
        binding_names_remove(names, name)
        if derived { binding_names_append_unique(names, name) }
    }
}
