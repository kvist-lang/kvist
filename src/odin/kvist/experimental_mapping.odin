package kvist

import "core:fmt"
import "core:strings"

// The selected operation determines the result type and cleanup.
// Resolve the whole body once the collection type is known.
Mapping_Requirement :: struct {
    operation, receiver: string,
    callback_index: int, // -1 when the algorithm supplies its own callback
}

require_mapping :: proc(caller: ^Proc_Decl, generics: []string, operation, ty: string, callback: CST_Form) {
    receiver := extension_type_name(ty)
    if !generic_param_in_slice(generics, receiver) { return }
    idx := -1
    if callback.kind == .Symbol {
        name := map_name(callback.text)
        for p, i in caller.params {
            if type_text_is_proc(p.ty) && extension_type_name(p.name) == name { idx = i }
        }
    }
    req := Mapping_Requirement{operation, receiver, idx}
    for r in caller.mapping_requirements {
        if r == req { return }
    }
    append(&caller.mapping_requirements, req)
}

forwarded_mapping :: proc(e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form, req: Mapping_Requirement, span: Span) -> (Mapping_Callback, Compile_Error) {
    ty, known := extension_actual_type(e, callee, args, req.receiver)
    op := extension_display_name(req.operation)
    if !known || strings.contains(ty, "$") {
        return {}, Compile_Error{message = fmt.tprintf("cannot infer collection type for %s", op), span = span}
    }
    impl, err := mapping_implementation(e, req.operation, ty, span)
    if impl == nil { return {}, err }
    if req.callback_index < 0 || req.callback_index >= len(args) { return {}, {} }
    callback := args[req.callback_index]
    accumulator := ""
    if len(impl.params) == 3 {
        // Resolve the wrapper's accumulator by type. The wrapper may
        // reorder its arguments or rename the type parameter.
        inputs, parsed := proc_type_param_types(callee.params[req.callback_index].ty)
        defer delete(inputs)
        if !parsed || len(inputs) != 2 {
            return {}, Compile_Error{message = "expected a binary reducer", span = callback.span}
        }
        accumulator = extension_type_name(inputs[0])
        if actual, found := extension_actual_type(e, callee, args, accumulator); found {
            accumulator = actual
        } else if strings.has_prefix(inputs[0], "$") {
            return {}, Compile_Error{message = "cannot infer reducer accumulator type", span = callback.span}
        }
    }
    return resolve_mapping_callback(e, impl, callback, ty, accumulator)
}

resolve_mapping_callback :: proc(
    e: ^Emitter, impl: ^Proc_Decl, callback: CST_Form, ty, accumulator: string,
) -> (Mapping_Callback, Compile_Error) {
    mapping, err_mapping := mapping_callback_for_type(e, impl, callback, ty, accumulator)
    if err_mapping.message != "" || mapping.output != "" { return mapping, err_mapping }
    // A single named function or a literal needs the same result check
    // as an overload when the implementation fixes the element type.
    expected, single := proc_type_single_return_type(impl.params[0].ty)
    if len(impl.params) == 3 { expected = accumulator }
    if single && expected != "" && !strings.has_prefix(expected, "$") {
        actual, known := source_callback_return_item_type(e, callback)
        if callback.kind == .Symbol {
            if local, bound := lookup_local_type(e, map_name(callback.text)); bound {
                actual, known = proc_type_single_return_type(local)
            }
        }
        if known && !strings.contains(actual, "$") && !callback_type_texts_equivalent(e, expected, actual) {
            return {}, Compile_Error{
                message = fmt.tprintf("callback must return %s for %s, got %s", expected, extension_display_name(ty), actual),
                span = callback.span,
            }
        }
    }
    return {}, {}
}

mapping_implementation :: proc(e: ^Emitter, operation, ty: string, span: Span) -> (^Proc_Decl, Compile_Error) {
    op := extension_display_name(operation)
    group, found := find_overload_decl(e, operation)
    if !found { return nil, Compile_Error{message = "expected a mapping overload", span = span} }
    kind := mapping_group_kind(e, operation)
    if kind == .Unknown { return nil, Compile_Error{message = "expected a collection overload", span = span} }
    arity := 3 if kind == .Reduce else 2
    impl := extension_for_type(e, group, ty, arity)
    if impl == nil {
        shape := collection_shape(e, ty)
        for member in group.overload_members {
            candidate, ok := find_proc_decl(e, member)
            if !ok || len(candidate.params) != arity || collection_shape(e, candidate.params[arity-1].ty) != shape { continue }
            if impl != nil { return nil, Compile_Error{message = fmt.tprintf("ambiguous implementation of %s for %s", op, ty), span = span} }
            impl = candidate
        }
    }
    if impl == nil {
        return nil, Compile_Error{
            message = fmt.tprintf("no implementation of %s for %s", op, extension_display_name(ty)),
            span = span,
        }
    }
    if mapping_kind(impl) != kind {
        return nil, Compile_Error{message = fmt.tprintf("incompatible implementation of %s for %s", op, extension_display_name(ty)), span = span}
    }
    return impl, {}
}

// A qualified Odin overload is not a constant argument for $f. Supply
// the selected procedure, retaining the group if a local hides its name.
prepare_mapping_call :: proc(e: ^Emitter, callee: ^Proc_Decl, form: CST_Form) -> (CST_Form, Compile_Error) {
    args := form.items[1:]
    if len(args) != len(callee.params) || first_keyword_arg_tail_start(args) >= 0 {
        return {}, Compile_Error{message = "experimental mapping requires all arguments in positional order", span = form.span}
    }
    call := form
    call.items = nil
    append(&call.items, ..form.items[:])
    for req in callee.mapping_requirements {
        mapping, err := forwarded_mapping(e, callee, args, req, form.span)
        if err.message != "" { return {}, err }
        if mapping.member == "" { continue }
        if _, local := lookup_local_type(e, mapping.member); local { continue }
        call.items[req.callback_index+1].text = mapping.member
    }
    return call, {}
}

Mapping_Ownership_Query :: struct {
    decl: ^Proc_Decl,
    parent: ^Mapping_Ownership_Query,
}

// Lifetime analysis runs before emission and can visit a caller in a
// different package. Bind the callee's parameters here, without registering
// an emitted specialization for a speculative ownership query.
mapping_result_owned :: proc(e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form) -> bool {
    if decl.returns.kind != .Single { return false }
    // Bound recursion by the active declarations. Each concrete body
    // gets the normal expression depth budget of a top-level procedure.
    for q := e.mapping_ownership_query; q != nil; q = q.parent {
        if q.decl == decl { return false }
    }
    query := Mapping_Ownership_Query{decl, e.mapping_ownership_query}
    e.mapping_ownership_query = &query
    defer e.mapping_ownership_query = query.parent
    names, types, known := proc_decl_call_type_bindings(e, decl, args)
    defer delete(names)
    defer delete(types)
    if !known { return false }
    concrete := decl^
    concrete.returns = specialize_return_spec(e, decl.returns, names[:], types[:])
    if concrete.returns.kind != .Single { return false }
    defer delete(concrete.returns.single_ty)
    if type_text_is_managed_value(e, concrete.returns.single_ty) { return false }
    concrete.params = specialize_params(decl.params[:], names[:], types[:])
    defer {
        for p in concrete.params { delete(p.ty) }
        delete(concrete.params)
    }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in concrete.params { bind_local_type(e, extension_type_name(p.name), p.ty, p.ownership) }
    return proc_decl_infers_owned_result(e, &concrete)
}

// The collection selects a procedure before its callback is resolved. The
// procedure signature supplies the item type even for opaque collections.
Mapping_Callback :: struct {
    inputs, output: string,
    field: bool,
    member: string,
}

// Recognize the contract of the declared procedures, independent of the
// spelling of the group. A map returning bool still maps to its output type.
Mapping_Kind :: enum { Unknown, Map, Filter, Reduce }

mapping_kind :: proc(decl: ^Proc_Decl) -> Mapping_Kind {
    n := len(decl.params)
    if (n != 2 && n != 3) || decl.returns.kind != .Single { return .Unknown }
    callback := decl.params[0].ty
    result, single := proc_type_single_return_type(callback)
    if !single { return .Unknown }
    inputs, parsed := proc_type_param_types(callback)
    defer delete(inputs)
    if !parsed || len(inputs) != n-1 { return .Unknown }
    ret := decl.returns.single_ty
    if n == 3 {
        if extension_type_name(inputs[0]) == result && decl.params[1].ty == result && ret == result {
            return .Reduce
        }
        return .Unknown
    }
    elem, is_dynamic := dynamic_array_element_type(ret)
    if result == "bool" && ((is_dynamic && elem == extension_type_name(inputs[0])) || ret == "Data") { return .Filter }
    if (is_dynamic && elem == extension_type_name(result)) || (result == "Data" && ret == "Data") { return .Map }
    return .Unknown
}

mapping_callback :: proc(
    e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form, validate_result := false,
) -> (Mapping_Callback, Compile_Error) {
    if len(args) != len(decl.params) || mapping_kind(decl) == .Unknown { return {}, {} }
    if !validate_result && args[0].kind != .Symbol { return {}, {} }
    ty, _ := obvious_form_type(e, args[len(args)-1])
    accumulator := ""
    if len(args) == 3 { accumulator, _ = obvious_form_type(e, args[1]) }
    if validate_result { return resolve_mapping_callback(e, decl, args[0], ty, accumulator) }
    return mapping_callback_for_type(e, decl, args[0], ty, accumulator)
}

mapping_callback_for_type :: proc(
    e: ^Emitter, decl: ^Proc_Decl, callback: CST_Form, collection: string, accumulator: string = "",
) -> (Mapping_Callback, Compile_Error) {
    if callback.kind != .Symbol { return {}, {} }
    name := map_name(callback.text)
    _, field := field_from_selector(callback)
    group, overloaded := find_overload_decl(e, name)
    if !field && !overloaded { return {}, {} }
    if _, local := lookup_local_type(e, name); local { return {}, {} }

    callback_ty := decl.params[0].ty
    result, _ := proc_type_single_return_type(callback_ty)
    inputs, parsed := proc_type_param_types(callback_ty)
    defer delete(inputs)
    if !parsed || len(inputs) != len(decl.params)-1 || len(inputs) == 0 { return {}, {} }
    last := len(inputs)-1
    input := inputs[last]
    if strings.has_prefix(input, "$") {
        if decl.params[last+1].ty != fmt.tprintf("[]%s", input[1:]) { return {}, {} }
        elem, ok := collection_element_type(collection)
        if !ok || strings.has_prefix(elem, "$") { return {}, {} }
        input = elem
    }

    signature := input
    display := extension_display_name(input)
    if last == 1 {
        if field { return {}, Compile_Error{message = "a reducer needs an accumulator and an item", span = callback.span} }
        if accumulator == "" || strings.contains(accumulator, "$") {
            return {}, Compile_Error{message = "cannot infer reducer accumulator type", span = callback.span}
        }
        result = accumulator
        signature = fmt.tprintf("%s, %s", accumulator, input)
        display = fmt.tprintf("(%s, %s)", extension_display_name(accumulator), display)
    }
    if field {
        fields, ok := field_path_from_selector(callback)
        defer delete(fields)
        if !ok { return {}, {} }
        ty, err, found := struct_field_type_for_update_path(e, input, fields[:], "mapping callback", callback.span)
        if !found { return {}, err }
        if !strings.has_prefix(result, "$") && !callback_type_texts_equivalent(e, result, ty) {
            return {}, Compile_Error{message = fmt.tprintf("callback %s must return %s, got %s", callback.text, result, ty), span = callback.span}
        }
        return {inputs = signature, output = ty, field = true}, {}
    }

    selected := ""
    selected_member := ""
    for member in group.overload_members {
        candidate, known := find_proc_decl(e, member)
        if !known { return {}, Compile_Error{message = "cannot inspect mapping callback overload", span = callback.span} }
        if len(candidate.params) != len(inputs) || candidate.returns.kind != .Single { continue }
        if last == 1 && !callback_type_texts_equivalent(e, candidate.params[0].ty, accumulator) { continue }
        if !callback_type_texts_equivalent(e, candidate.params[last].ty, input) { continue }
        if selected != "" {
            return {}, Compile_Error{message = fmt.tprintf("ambiguous callback %s for %s", callback.text, display), span = callback.span}
        }
        selected = candidate.returns.single_ty
        selected_member = member
    }
    if selected == "" {
        return {}, Compile_Error{message = fmt.tprintf("no overload of %s accepts %s", callback.text, display), span = callback.span}
    }
    if !strings.has_prefix(result, "$") && !callback_type_texts_equivalent(e, result, selected) {
        return {}, Compile_Error{message = fmt.tprintf("callback %s must return %s, got %s", callback.text, result, selected), span = callback.span}
    }
    return {inputs = signature, output = selected, member = selected_member}, {}
}

// Restrict conversion to synchronous eager mapping. Captured and field
// callbacks bypass the normal dynamic-array-to-slice coercion.
mapping_slice_argument :: proc(e: ^Emitter, decl: ^Proc_Decl, arg: CST_Form, text: string, specialized: bool) -> string {
    if mapping_kind(decl) == .Unknown || !type_text_is_slice(decl.params[len(decl.params)-1].ty) { return text }
    ty, known := obvious_form_type(e, arg)
    if !known { return text }
    if specialized && type_text_is_dynamic_array(ty) { return slice_all_expr_text(text) }
    if !type_text_is_fixed_array(ty) { return text }
    // Odin cannot slice a fixed array returned by a function, a literal
    // or a by-value parameter. A local compound literal gives the value
    // addressable storage for this call without re-evaluating it.
    return fmt.tprintf("(&[1]%s{{%s}})^[0][:]", ty, text)
}

mapping_group_kind :: proc(e: ^Emitter, name: string) -> Mapping_Kind {
    group, found := find_overload_decl(e, name)
    if !found { return .Unknown }
    if _, local := lookup_local_type(e, name); local { return .Unknown }
    native, data := false, false
    kind: Mapping_Kind
    for member in group.overload_members {
        decl, known := find_proc_decl(e, member)
        if !known { return .Unknown }
        current := mapping_kind(decl)
        if current == .Unknown || (kind != .Unknown && current != kind) { return .Unknown }
        kind = current
        switch collection_shape(e, decl.params[len(decl.params)-1].ty) {
        case .Array: native = true
        case .Data:  data = true
        case .Unknown: return .Unknown
        }
    }
    return kind if native && data else .Unknown
}

mapping_group :: proc(e: ^Emitter, name: string, arity: int) -> bool {
    if arity != 2 && arity != 3 { return false }
    kind := mapping_group_kind(e, name)
    return kind != .Unknown && arity == (3 if kind == .Reduce else 2)
}

missing_mapping_receiver :: proc(e: ^Emitter, name: string, args: []CST_Form) -> (Compile_Error, bool) {
    if !mapping_group(e, name, len(args)) { return {}, false }
    receiver := args[len(args)-1]
    ty, known := obvious_form_type(e, receiver)
    if !known || collection_shape(e, ty) != .Unknown || strings.contains(ty, "$") { return {}, false }
    return Compile_Error{
        message = fmt.tprintf("no implementation of %s for %s", extension_display_name(name), extension_display_name(ty)),
        span = receiver.span,
    }, true
}
