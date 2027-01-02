package kvist

import "core:fmt"
import "core:strings"

// An unchanged signature does not imply an unchanged borrowing contract.
// Revalidate exactly the callers whose proof read the edited body, using
// the package cache's existing implementation dependency list.
record_view_dependency :: proc(e: ^Emitter, name: string) {
    if e != nil && e.indexes != nil && e.checked_bodies != nil && !contains_text(e.checked_bodies^[:], name) {
        append(e.checked_bodies, strings.clone(name, e.checked_bodies.allocator))
    }
}

// Lifetime ownership alone does not prove input independence: a struct can
// retain Data while another field borrows a native input buffer. This query
// follows returned values and local aliases for each result separately.
Result_Dependency_Key :: struct {
    decl: ^Proc_Decl,
    result_index: int,
    parameters: u64,
    projected_parameters: u64,
    // A helper may inspect these arguments but may not return their storage.
    observed_parameters: u64,
    field: string,
    readers: ^Optional_Text_Reader,
}

Result_Dependency_State :: enum { Visiting, Independent, Dependent, Unknown }

Result_Dependency_Query :: struct {
    external_views: bool, // Only follow declared external views and their forwarders.
    states: map[Result_Dependency_Key]Result_Dependency_State,
    uncertain: bool,
    // Trace how a field gets its backing storage. A fresh container
    // or an unclassified sibling in a foreign tuple is insufficient
    // evidence on its own. Independence proofs remain conservative.
    trace_views: bool,
    // A retained Data descriptor keeps its children alive only as long
    // as its owner. Trace those children when locating a native text view.
    data_views: bool,
    // An iterator query can start from a single cursor field. In that
    // case the initial name is a path, while local aliases are names.
    projected: bool,
    // A caller auditing a scalar wrapper can request evidence that an
    // optional result actually participated in the returned expression.
    optional_view: ^bool,
    // One field per optional view query. A record passed on intact
    // carries the projection, a string copied out of it does not.
    optional_field: string,
    readers: ^Optional_Text_Reader,
    reduced: bool, // transduce reducers can return an item through (reduced value).
}

result_dependency_type :: proc(decl: ^Proc_Decl, index: int) -> string {
    if decl.returns.kind == .Single && index == 0 { return decl.returns.single_ty }
    if decl.returns.kind == .Named && index < len(decl.returns.named) { return decl.returns.named[index].ty }
    return ""
}

result_dependency_count :: proc(decl: ^Proc_Decl) -> int {
    if decl.returns.kind == .Single { return 1 }
    if decl.returns.kind == .Named { return len(decl.returns.named) }
    return 0
}

// Native len and cap read a descriptor but return only a number. This
// also covers the odin-call emitted by count. A user procedure with the
// same spelling can return a view, so only trust the resolved builtin.
native_result_is_measurement :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if e == nil || form.kind != .List || len(form.items) < 2 { return false }
    head := form.items[0]
    if head.kind != .Symbol { return false }
    if is_symbol(head, "odin-call") && len(form.items) == 3 && form.items[1].kind == .String {
        head.text = strings.trim(form.items[1].text, "\"")
    } else if len(form.items) != 2 {
        return false
    }
    if head.text != "len" && head.text != "cap" { return false }
    return native_call_is_unshadowed(e, head, check_raw_decls = true)
}

result_dependency_name :: proc(form: CST_Form, names: []string, projected := false, field := "") -> bool {
    if form.kind == .Symbol {
        text := form.text
        for ch, i in text {
            if projected && ch == '.' {
                path := map_value_path(text)
                defer delete(path)
                if binding_names_contain(names, path) { return true }
            }
            if ch == '.' || ch == '[' || ch == '^' { text = text[:i]; break }
        }
        mapped := map_name(text)
        defer delete(mapped)
        if binding_names_contain(names, mapped) { return true }
        // Passing the record itself can forward a selected descriptor.
        return field != "" && text == form.text && projected_record_name(names, mapped, field)
    }
    for item in form.items {
        if result_dependency_name(item, names, projected, field) { return true }
    }
    return false
}

projected_record_name :: proc(names: []string, root, field: string) -> bool {
    for path in names {
        if len(path) == len(root)+1+len(field) && path[len(root)] == '.' &&
           path[:len(root)] == root && path[len(root)+1:] == field { return true }
    }
    return false
}

projected_record_alias :: proc(form: CST_Form, names: []string, field: string) -> bool {
    if field == "" || form.kind != .Symbol { return false }
    root := map_name(form.text)
    defer delete(root)
    return projected_record_name(names, root, field)
}

// A local shadow hides projections of the old binding as well.
result_dependency_forget :: proc(names: ^[dynamic]string, name: string, query: ^Result_Dependency_Query) {
    binding_names_remove(names, name)
    if !query.projected { return }
    for i := len(names)-1; i >= 0; i -= 1 {
        path := names[i]
        if len(path) > len(name) && path[len(name)] == '.' && strings.has_prefix(path, name) {
            ordered_remove(names, i)
        }
    }
}

result_dependency_native_mutation :: proc(e: ^Emitter, form: CST_Form, names: []string, query: ^Result_Dependency_Query, depth: int) -> bool {
    if form.kind != .List || len(form.items) == 0 { return false }
    if is_symbol(form.items[0], "quote") || is_symbol(form.items[0], "fn") { return false }
    if is_symbol(form.items[0], "set!") && len(form.items) == 3 {
        ty, known := obvious_form_type(e, form.items[1])
        return known && !type_text_is_plain_value(e, ty) && !type_text_is_managed_value(e, ty) &&
               result_dependency_expr(e, form.items[2], names, ty, 0, 1, query, depth+1)
    }
    for item in form.items[1:] {
        if result_dependency_native_mutation(e, item, names, query, depth+1) { return true }
    }
    return false
}

result_dependency_proc :: proc(e: ^Emitter, decl: ^Proc_Decl, index: int, mask: u64, query: ^Result_Dependency_Query, depth: int, args: []CST_Form = nil, projections: u64 = 0) -> bool {
    ty := result_dependency_type(decl, index)
    when EXTERNAL_OWNERS {
        if query.external_views {
            if mask == 0 || ty not_in e.external_views { return false }
            record_view_dependency(e, decl.name)
            effect := decl.external_lifetime
            if effect.result == index+1 {
                return mask & (u64(1) << uint(effect.source-1)) != 0
            }
        }
    }
    if mask == 0 || dependency_stops_at_value(e, ty, query) { return false }
    if element, array := dynamic_array_element_type(ty); array && !query.trace_views && !type_text_is_plain_value(e, element) && !type_text_is_managed_value(e, element) {
        // Native element containers need element-level borrow provenance;
        // owning their buffer alone does not make their elements independent.
        query.uncertain = true
        return true
    }
    if depth > 48 || len(decl.body) == 0 || len(decl.params) > 64 {
        query.uncertain = true; return true
    }
    // Two calls can have the same parameter mask and different static
    // readers. Resolve each selection before entering the callee scope.
    outer := query.readers
    if query.optional_view != nil { query.readers = optional_text_readers(e, decl, args, outer) }
    defer { query.readers = outer }
    key := Result_Dependency_Key{decl = decl, result_index = index, parameters = mask, projected_parameters = projections,
                                 field = query.optional_field, readers = query.readers}
    if query.readers != nil {
        for prior in query.states {
            if prior.decl == decl && prior.result_index == index && prior.parameters == mask &&
               prior.projected_parameters == projections && prior.field == query.optional_field &&
               same_optional_text_readers(prior.readers, query.readers) { key = prior; break }
        }
    }
    if state, found := query.states[key]; found {
        // Recursive calls are independent if every concrete return/constructor
        // on the cycle is independent. Visiting is a coinductive assumption;
        // a borrowing base case still marks its caller dependent.
        return state == .Dependent
    }
    record_view_dependency(e, decl.name)
    query.states[key] = .Visiting
    names: [dynamic]string
    defer delete(names)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for param, i in decl.params {
        if query.optional_view != nil && static_proc_param(param) {
            bind_local_type(e, param.name[1:], param.ty, static_callback = true)
            continue
        }
        bind_local_type(e, param.name, param.ty)
        if mask & (u64(1) << uint(i)) != 0 {
            if type_text_is_plain_value(e, param.ty) { continue }
            // Data extraction can borrow its backing even when a local alias
            // retains that backing only until the callee returns.
            if type_text_has_data_lifecycle(e, param.ty) && !query.data_views {
                query.uncertain = true
                query.states[key] = .Dependent
                return true
            }
            if projections & (u64(1) << uint(i)) != 0 {
                append(&names, fmt.tprintf("%s.%s", param.name, query.optional_field))
            } else {
                append(&names, param.name)
            }
        }
    }
    dependent := result_dependency_body(e, decl.body[:], names[:], ty, index, result_dependency_count(decl), query, depth+1)
    query.states[key] = .Dependent if dependent else .Independent
    return dependent
}

result_dependency_body :: proc(e: ^Emitter, forms: []CST_Form, names: []string, ty: string, index, count: int, query: ^Result_Dependency_Query, depth: int) -> bool {
    scoped := make([dynamic]string, len(names))
    defer delete(scoped)
    owned_names: [dynamic]string
    defer {
        for name in owned_names { delete(name) }
        delete(owned_names)
    }
    copy(scoped[:], names)
    for form, i in forms {
        if result_dependency_expr(e, form, scoped[:], ty, index, count, query, depth+1, i == len(forms)-1) { return true }
        if assigned, ok := set_bang_assigned_name(form); ok {
            target_ty, _ := obvious_form_type(e, form.items[1])
            dependent := result_dependency_expr(e, form.items[2], scoped[:], target_ty, 0, 1, query, depth+1)
            root := assigned
            for ch, pos in assigned { if ch == '.' || ch == '[' || ch == '^' { root = assigned[:pos]; break } }
            // Writing an alias into one field does not establish that the
            // other fields of this value depend on the same storage.
            if query.projected && root != assigned && dependent {
                query.uncertain = true
                return true
            }
            if root == assigned { result_dependency_forget(&scoped, assigned, query) }
            if dependent { binding_names_append_unique(&scoped, root) }
        }
        if form.kind == .List && len(form.items) > 2 && form.items[0].kind == .Symbol {
            head := form.items[0].text
            if form_is_native_append(e, form) || head == "arr.push!" || head == "arr.append!" {
                for item in form.items[2:] {
                    if result_dependency_expr(e, item, scoped[:], "", 0, 1, query, depth+1) {
                        target := form.items[1]
                        if target.kind == .List && len(target.items) == 2 && is_symbol(target.items[0], "addr") { target = target.items[1] }
                        if target.kind == .Symbol {
                            mapped := map_name(target.text)
                            if binding_names_contain(scoped[:], mapped) { delete(mapped) }
                            else { append(&scoped, mapped); append(&owned_names, mapped) }
                        }
                    }
                }
            }
        }
    }
    return false
}

dependency_stops_at_value :: proc(e: ^Emitter, ty: string, query: ^Result_Dependency_Query) -> bool {
    if query.data_views && ty == "Data" { return false }
    return type_text_is_managed_value(e, ty) || type_text_is_plain_value(e, ty)
}

// Destructuring and or-else select the same string slot. Substitute a
// projected field at its actual argument before walking the wrapper.
text_reader_dependency :: proc(
    e: ^Emitter, selected: ^Proc_Decl, call: CST_Form, names: []string,
    query: ^Result_Dependency_Query, depth: int,
) -> (bool, bool) {
    origin := named_result_origin(e, selected, 0)
    if origin.inputs == 0 && !origin.literal && !origin.empty { return false, false }
    query.optional_view^ = true
    positions, scratch := direct_call_arguments(e, selected, call.items[1:])
    defer delete(scratch)
    for slot, i in positions {
        if slot == 0 || origin.inputs & (u64(1) << uint(i)) == 0 { continue }
        arg := call.items[slot]
        if origin.field != "" {
            if origin.field != query.optional_field && projected_record_alias(arg, names, query.optional_field) { continue }
            if member, ok := projected_constructor_arg(e, arg, origin.field); ok { arg = member }
        }
        if result_dependency_expr(e, arg, names, "", 0, 1, query, depth+1) { return true, true }
    }
    return false, true
}

result_dependency_expr :: proc(e: ^Emitter, form: CST_Form, names: []string, ty: string, index, count: int, query: ^Result_Dependency_Query, depth: int, value := true) -> bool {
    if depth > 96 { query.uncertain = true; return true }
    if value && dependency_stops_at_value(e, ty, query) { return false }
    if !result_dependency_name(form, names, query.projected, query.optional_field) { return false }
    if value && ty == "" {
        if inferred, known := obvious_form_type(e, form); known && type_text_is_plain_value(e, inferred) { return false }
    }
    if form.kind == .Symbol { return value }
    if form.kind == .Vector || form.kind == .Brace || form.kind == .Set {
        for item in form.items {
            if result_dependency_expr(e, item, names, "", 0, 1, query, depth+1, value) { return true }
        }
        return false
    }
    if form.kind != .List || len(form.items) == 0 { return false }
    if form.items[0].kind != .Symbol { return value }
    if value && native_result_is_measurement(e, form) { return false }
    head := form.items[0].text
    native_head := map_name(head)
    defer delete(native_head)
    if query.data_views && value && known_odin_call_lifetime(form) == .Borrowed && len(form.items) == 3 {
        return result_dependency_expr(e, form.items[2], names, "", 0, 1, query, depth+1)
    }
    if (head == "__kvist_index" || head == "odin-get") && len(form.items) >= 2 {
        target_type, known := obvious_form_type(e, form.items[1])
        if known {
            if query.data_views && value && target_type == "Data" {
                // The lookup key is observed. Only the collection and a
                // possible fallback can provide the returned child.
                return result_dependency_expr(e, form.items[1], names, "Data", 0, 1, query, depth+1) ||
                       (len(form.items) == 4 && result_dependency_expr(e, form.items[3], names, "Data", 0, 1, query, depth+1))
            }
            if target_type == "string" { return false }
            if element, collection := collection_element_type(target_type); collection && type_text_is_plain_value(e, element) { return false }
            if type_text_is_managed_value(e, target_type) { return false }
        }
    }
    if imported_interop_call_matches(e, native_head, "core:strconv", "parse_int") ||
       imported_interop_call_matches(e, native_head, "core:strconv", "parse_f64") { return false }
    switch head {
    case "make": return false
    case "quote", "quasiquote": return false
    case "return":
        if len(form.items) == count+1 {
            return result_dependency_expr(e, form.items[index+1], names, ty, 0, 1, query, depth+1)
        }
        if len(form.items) == 2 { return result_dependency_expr(e, form.items[1], names, ty, index, count, query, depth+1) }
        return true
    case "let":
        if len(form.items) < 3 { return true }
        bindings, _, parsed := parse_let_bindings(form.items[1])
        if !parsed { return true }
        defer delete(bindings)
        scoped := make([dynamic]string, len(names))
        defer delete(scoped)
        copy(scoped[:], names)
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for binding in bindings {
            if result_dependency_expr(e, binding.value, scoped[:], ty, index, count, query, depth+1, false) { return true }
            if binding.is_destructure {
                for name, result_index in binding.pattern {
                    if name == "" || name == "_" { continue }
                    dependent := result_dependency_expr(e, binding.value, scoped[:], "", result_index, len(binding.pattern), query, depth+1)
                    result_dependency_forget(&scoped, name, query)
                    if dependent { binding_names_append_unique(&scoped, name) }
                    if query.readers != nil { bind_local_type(e, name, "") }
                }
            } else {
                binding_ty := binding.ty
                if !binding.is_typed { binding_ty, _ = obvious_form_type(e, binding.value) }
                dependent := result_dependency_expr(e, binding.value, scoped[:], binding_ty, 0, 1, query, depth+1)
                field := projected_record_alias(binding.value, scoped[:], query.optional_field)
                result_dependency_forget(&scoped, binding.name, query)
                if dependent {
                    name := binding.name
                    if field { name = fmt.tprintf("%s.%s", name, query.optional_field) }
                    binding_names_append_unique(&scoped, name)
                }
                if binding_ty != "" || query.readers != nil { bind_local_type(e, binding.name, binding_ty) }
            }
        }
        if value { return result_dependency_body(e, form.items[2:], scoped[:], ty, index, count, query, depth+1) }
        for item in form.items[2:] {
            if result_dependency_expr(e, item, scoped[:], ty, index, count, query, depth+1, false) { return true }
        }
        return false
    case "do", "block":
        if value { return result_dependency_body(e, form.items[1:], names, ty, index, count, query, depth+1) }
    case "type-case":
        if len(form.items) < 5 || len(form.items)%2 == 0 { return false }
        // The subject is evaluated once. Only the selected arm binds its
        // payload, and the final default has no such binding.
        subject := result_dependency_expr(e, form.items[1], names, "", 0, 1, query, depth+1)
        for i := 2; i < len(form.items)-1; i += 2 {
            payload, name, ignored, _, parsed := case_type_payload_pattern(form.items[i])
            if !parsed { continue }
            defer delete(payload)
            defer delete(name)
            scoped := make([dynamic]string, len(names))
            defer delete(scoped)
            copy(scoped[:], names)
            push_local_type_scope(e)
            defer pop_local_type_scope(e)
            if !ignored {
                result_dependency_forget(&scoped, name, query)
                if subject && !type_text_is_plain_value(e, payload) { append(&scoped, name) }
                bind_local_type(e, name, payload)
            }
            if result_dependency_expr(e, form.items[i+1], scoped[:], ty, index, count, query, depth+1, value) { return true }
        }
        return result_dependency_expr(e, form.items[len(form.items)-1], names, ty, index, count, query, depth+1, value)
    case "if", "when", "while", "for", "case", "match", "cond":
        if !value && result_dependency_native_mutation(e, form, names, query, depth+1) {
            query.uncertain = true
        }
        for item, i in form.items[1:] {
            // Conditions do not carry result storage. Branch expressions and
            // all explicit returns are still inspected.
            branch_value := value && head != "when" && head != "while" && head != "for" && i > 0
            if result_dependency_expr(e, item, names, ty, index, count, query, depth+1, branch_value) { return true }
        }
        return false
    }
    if !value {
        for item in form.items[1:] {
            if result_dependency_expr(e, item, names, ty, index, count, query, depth+1, false) { return true }
        }
        return false
    }
    when EXTERNAL_OWNERS {
        if query.external_views {
            return external_view_dependency(e, form, names, index, query, depth)
        }
    }
    if query.optional_view != nil && count == 2 {
        if reader, known := named_result_call_decl(e, form); known && len(reader.returns.named) == 2 &&
           reader.returns.named[0].ty == "string" && reader.returns.named[1].ty == "bool" {
            if index != 0 { return false }
            if dependent, proven := text_reader_dependency(e, reader, form, names, query, depth); proven { return dependent }
        }
    }
    if query.optional_view != nil && head == "odin-infix" {
        if call := optional_value_call(form); call != nil {
            // Only the first result supplies storage. A static parameter
            // resolves to its selected body, never to a namesake helper.
            selected := optional_text_selected(e, query.readers, call.items[0])
            if selected == nil {
                direct := optional_value_reader(e, form)
                if direct == nil { return false }
                if direct.returns.named[0].ty == "string" && !result_symbol_maps_to_name(call.items[0], direct.name) { selected = direct }
            }
            query.optional_view^ = true
            if selected != nil {
                if depends, _ := text_reader_dependency(e, selected, call^, names, query, depth); depends { return true }
            } else if result_dependency_expr(e, call^, names, ty, 0, 2, query, depth+1) { return true }
            return result_dependency_expr(e, form.items[3], names, ty, 0, 1, query, depth+1)
        }
    }
    if (query.projected || query.trace_views) && len(form.items) == 2 && form.items[1].kind == .Vector {
        // A typed native array literal copies its slots. Each descriptor
        // in those slots may still point into a callback's argument.
        if element, array := collection_element_type(head); array {
            for slot in form.items[1].items {
                if result_dependency_expr(e, slot, names, element, 0, 1, query, depth+1) { return true }
            }
            return false
        }
    }
    if query.projected && native_plain_slice_clone(e, form, ty) { return false }
    if query.projected && native_string_split_call(e, form) {
        return result_dependency_expr(e, form.items[1], names, "string", 0, 1, query, depth+1)
    }
    if query.reduced && head == "reduced" && len(form.items) == 2 {
        return result_dependency_expr(e, form.items[1], names, ty, index, count, query, depth+1)
    }
    if query.projected && (head == "slice" || head == "odin-slice" || head == "__kvist_slice") && len(form.items) >= 2 {
        // Bounds can read a different cursor field from the backing buffer.
        return result_dependency_expr(e, form.items[1], names, "", 0, 1, query, depth+1)
    }
    if lifecycle, known := known_foreign_result_lifecycle(e, form, index, count); known {
        defer result_lifecycle_delete(&lifecycle)
        if query.trace_views && lifecycle.kind == .Borrowed { return true }
        if lifecycle.condition == .Always && lifecycle.kind == .Owned_Delete &&
           strings.trim_space(lifecycle.result_type) == "string" { return false }
    }
    // Exact known text construction contracts, without calling back into the
    // general result-dependency query.
    if (form_is_owned_alloc_call(form, .String, e) && !imported_interop_call_matches(e, head, "core:strings", "replace")) ||
       imported_interop_call_matches(e, head, "core:strings", "concatenate") ||
       head == "fmt.tprintf" || head == "fmt/tprintf" || imported_interop_call_matches(e, head, "core:fmt", "tprintf") { return false }
    if query.trace_views && len(form.items) == 3 && form.items[1].kind == .Keyword {
        if _, found := find_union_decl(e, native_head); found {
            return result_dependency_expr(e, form.items[2], names, "", 0, 1, query, depth+1)
        }
    }
    if decl, found := find_struct_decl(e, native_head); found {
        named := len(form.items) > 1 && form.items[1].kind == .Keyword
        for field, field_index in decl.fields {
            arg := field_index+1
            if named {
                arg = -1
                for i := 1; i+1 < len(form.items); i += 2 {
                    mapped := map_name(strings.trim_prefix(form.items[i].text, ":"))
                    matches := mapped == field.name
                    delete(mapped)
                    if matches { arg = i+1; break }
                }
            }
            if arg > 0 && arg < len(form.items) && result_dependency_expr(e, form.items[arg], names, field.ty, 0, 1, query, depth+1) { return true }
        }
        return false
    }
    if _, called, found := resolve_proc_call_decl(e, head); found && called != nil {
        mask, projections: u64
        if len(called.params) > 64 { return true }
        args := form.items[1:]
        if query.optional_view != nil { called = selected_text_wrapper(e, called, args) }
        params := selected_arguments(called, args, e)
        for arg, arg_index in args {
            parameter_index, found := call_parameter_index(params, arg_index)
            if !found { continue }
            bit := u64(1) << uint(parameter_index)
            // A wrapper can rebuild the key with its fields reordered.
            // Substitute each dependent initializer into the corresponding
            // field of the callee instead of tainting the entire record.
            if query.optional_view != nil && arg.kind == .List && len(arg.items) > 1 {
                if _, record := ownership_ir_struct_field_for_call_arg(e, arg, len(arg.items)-1); record {
                    for member, i in arg.items[1:] {
                        field, ok := ownership_ir_struct_field_for_call_arg(e, arg, i+1)
                        if !ok || !result_dependency_expr(e, member, names, field.ty, 0, 1, query, depth+1) { continue }
                        outer := query.optional_field
                        query.optional_field = field.name
                        dependent := result_dependency_proc(e, called, index, bit, query, depth+1, args, bit)
                        query.optional_field = outer
                        if dependent { return true }
                    }
                    continue
                }
            }
            if !result_dependency_expr(e, arg, names, "", 0, 1, query, depth+1) { continue }
            mask |= bit
            if projected_record_alias(arg, names, query.optional_field) { projections |= bit }
        }
        return result_dependency_proc(e, called, index, mask, query, depth+1, args, projections)
    }
    if head != "string" && head != "odin-slice" && head != "slice" &&
       head != "__kvist_slice" && head != "addr" && head != "deref" && head != "transmute" {
        query.uncertain = true
        // An unclassified handle from a foreign (handle, ok, error)
        // call does not establish a view of the path argument. Known
        // borrowed contracts above and single results still propagate.
        if query.trace_views && count > 1 && !form_is_borrowed_interop_view_result(e, form) { return false }
    }
    return result_dependency_name(form, names, query.projected, query.optional_field)
}

call_results_dependency :: proc(e: ^Emitter, form: CST_Form, decl: ^Proc_Decl, names: []string) -> Result_Dependency_State {
    if len(decl.params) > 64 { return .Unknown }
    query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State)}
    defer delete(query.states)
    mask: u64
    args := form.items[1:]
    params := selected_arguments(decl, args, e)
    for arg, argument_index in args {
        index, found := call_parameter_index(params, argument_index)
        if found && result_dependency_name(arg, names) { mask |= u64(1) << uint(index) }
    }
    for _, index in decl.returns.named {
        if result_dependency_proc(e, decl, index, mask, &query, 0) {
            return .Unknown if query.uncertain else .Dependent
        }
    }
    return .Independent if len(decl.returns.named) > 0 && !query.uncertain else .Unknown
}

// A record can store the borrowed descriptor itself. Do not infer that an
// element read from a slice borrows the slice buffer, or that a new array
// produced by a higher-order function aliases its input.
record_result_borrows_input :: proc(e: ^Emitter, fn: ^Proc_Decl, index: int, mask: u64, query: ^Result_Dependency_Query) -> bool {
    if fn == nil || mask == 0 { return false }
    ty := result_dependency_type(fn, index)
    if _, found := find_struct_decl(e, ty); !found {
        if _, variant := find_union_decl(e, ty); !variant { return false }
    }
    return result_dependency_proc(e, fn, index, mask, query, 0)
}

// Returning a view and consuming its input are separate contracts.
// Map the actual arguments before asking which result depends on them.
borrowed_call_inputs :: proc(
    e: ^Emitter, form: CST_Form, names: []string, query: ^Result_Dependency_Query, include_temporaries := false,
) -> (^Proc_Decl, u64) {
    if e == nil || form.kind != .List || len(form.items) < 2 ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return nil, 0 }
    _, fn, found := resolve_proc_call_decl(e, form.items[0].text)
    if !found || fn == nil || len(fn.params) > 64 { return nil, 0 }
    args := form.items[1:]
    params := selected_arguments(fn, args, e)
    mask: u64
    for arg, i in args {
        slot, known := call_parameter_index(params, i)
        if !known || !parameter_returns_view(fn.params[slot]) { continue }
        if (len(names) > 0 && result_dependency_expr(e, arg, names, fn.params[slot].ty, 0, 1, query, 0)) ||
           (include_temporaries && form_produces_owned_value(arg, e) &&
            fresh_string_constructor_field(e, form, fn, i+1) == nil) {
            mask |= u64(1) << uint(slot)
        }
    }
    return fn, mask
}

// A borrowed parameter can be stored in one returned field while another
// result is independent. Keep cleanup on the caller's allocation and reject
// letting the dependent result outlive it. This includes anonymous inputs
// materialized by the nested temporary emitter.
local_view_result_escape :: proc(e: ^Emitter, bindings: []Binding, body: []CST_Form, returns: Return_Spec) -> (Compile_Error, bool) {
    if len(body) == 0 || return_spec_is_non_owned_value(e, returns) { return {}, false }
    owners, views: [dynamic]string
    defer delete(owners)
    defer delete(views)
    query: Result_Dependency_Query
    views_query := Result_Dependency_Query{trace_views = true}
    defer delete(views_query.states)
    defer delete(query.states)
    for binding in bindings {
        value := binding.value
        tuple := binding.is_destructure || binding.is_result_binding
        results := binding.pattern[:] if tuple else []string{binding.name}
        callee, mask := borrowed_call_inputs(e, value, owners[:], &query, include_temporaries = true)
        if callee == nil || len(results) != result_dependency_count(callee) { mask = 0 }
        for name, i in results {
            if name == "" || name == "_" { continue }
            borrowed := record_result_borrows_input(e, callee, i, mask, &views_query)
            // A known text view such as trim_space can point into a temporary
            // string. A string read from []string has a different lifetime
            // from the array of descriptors, so only follow string inputs.
            if mask != 0 && callee.returns.kind == .Single && type_text_is_string(callee.returns.single_ty) &&
               (callee.borrows_result || proc_decl_infers_borrowed_tail_call(e, callee, 0)) {
                text_inputs := mask
                for param, slot in callee.params {
                    if !type_text_is_string(param.ty) { text_inputs &~= u64(1) << uint(slot) }
                }
                borrowed = result_dependency_proc(e, callee, i, text_inputs, &query, 0)
            }
            if !borrowed && len(views) != 0 {
                borrowed = result_dependency_expr(e, value, views[:], binding.ty, i, len(results), &query, 0)
            }
            if borrowed { binding_names_append_unique(&views, name) }
        }
        if !tuple && binding.name != "" &&
           (binding.deferred_delete || binding.defer_with_cleanup ||
            (value.kind == .Symbol && result_dependency_name(value, owners[:])) ||
            form_produces_owned_value(value, e)) {
            binding_names_append_unique(&owners, binding.name)
        }
    }
    if len(views) == 0 { return {}, false }
    fn := Proc_Decl{returns = returns}
    count := result_dependency_count(&fn)
    for i in 0..<count {
        if result_dependency_body(e, body, views[:], result_dependency_type(&fn, i), i, count, &query, 0) {
            return {message = "returned value borrows a call argument cleaned up in this scope. Return an owned copy or keep the value local", span = body[len(body)-1].span}, true
        }
    }
    return {}, false
}
