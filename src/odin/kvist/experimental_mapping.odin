package kvist

import "core:fmt"
import "core:strings"

// The selected map can change both the result type and how a local is
// released. Resolve the whole body once the collection type is known.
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
    mapping, err_mapping := mapping_callback_for_type(e, impl, callback, ty)
    if err_mapping.message != "" || mapping.output != "" { return mapping, err_mapping }
    // A single named function or a literal needs the same result check
    // as an overload when the implementation fixes the element type.
    if expected, single := proc_type_single_return_type(impl.params[0].ty); single && !strings.has_prefix(expected, "$") {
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
    impl := extension_for_type(e, group, ty, 2)
    if impl == nil {
        shape := collection_shape(e, ty)
        for member in group.overload_members {
            candidate, ok := find_proc_decl(e, member)
            if !ok || collection_shape(e, candidate.params[1].ty) != shape { continue }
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
    input, output: string,
    field: bool,
    member: string,
}

mapping_signature :: proc(decl: ^Proc_Decl) -> bool {
    if len(decl.params) != 2 || decl.returns.kind != .Single { return false }
    result, single := proc_type_single_return_type(decl.params[0].ty)
    if !single { return false }
    elem, is_dynamic := dynamic_array_element_type(decl.returns.single_ty)
    return (is_dynamic && elem == extension_type_name(result)) ||
           (result == "Data" && decl.returns.single_ty == "Data")
}

mapping_callback :: proc(e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form) -> (Mapping_Callback, Compile_Error) {
    if len(args) != 2 || args[0].kind != .Symbol || !mapping_signature(decl) { return {}, {} }
    return mapping_callback_for_type(e, decl, args[0], "", args[1])
}

mapping_callback_for_type :: proc(
    e: ^Emitter, decl: ^Proc_Decl, callback: CST_Form, collection: string, source: CST_Form = {},
) -> (Mapping_Callback, Compile_Error) {
    if callback.kind != .Symbol || !mapping_signature(decl) { return {}, {} }
    name := map_name(callback.text)
    _, field := field_from_selector(callback)
    group, overloaded := find_overload_decl(e, name)
    if !field && !overloaded { return {}, {} }
    if _, local := lookup_local_type(e, name); local { return {}, {} }

    callback_ty := decl.params[0].ty
    result, _ := proc_type_single_return_type(callback_ty)
    inputs, parsed := proc_type_param_types(callback_ty)
    defer delete(inputs)
    if !parsed || len(inputs) != 1 { return {}, {} }
    input := inputs[0]
    if strings.has_prefix(input, "$") {
        if decl.params[1].ty != fmt.tprintf("[]%s", input[1:]) { return {}, {} }
        ty := collection
        if ty == "" { ty, _ = obvious_form_type(e, source) }
        elem, ok := collection_element_type(ty)
        if !ok || strings.has_prefix(elem, "$") { return {}, {} }
        input = elem
    }

    if field {
        fields, ok := field_path_from_selector(callback)
        defer delete(fields)
        if !ok { return {}, {} }
        ty, err, found := struct_field_type_for_update_path(e, input, fields[:], "mapping callback", callback.span)
        if !found { return {}, err }
        return {input = input, output = ty, field = true}, {}
    }

    selected := ""
    selected_member := ""
    for member in group.overload_members {
        candidate, known := find_proc_decl(e, member)
        if !known { return {}, Compile_Error{message = "cannot inspect mapping callback overload", span = callback.span} }
        if len(candidate.params) != 1 || candidate.returns.kind != .Single { continue }
        if !callback_type_texts_equivalent(e, candidate.params[0].ty, input) { continue }
        if selected != "" {
            return {}, Compile_Error{message = fmt.tprintf("ambiguous callback %s for %s", callback.text, extension_display_name(input)), span = callback.span}
        }
        selected = candidate.returns.single_ty
        selected_member = member
    }
    if selected == "" {
        return {}, Compile_Error{message = fmt.tprintf("no overload of %s accepts %s", callback.text, extension_display_name(input)), span = callback.span}
    }
    if !strings.has_prefix(result, "$") && !callback_type_texts_equivalent(e, result, selected) {
        return {}, Compile_Error{message = fmt.tprintf("callback %s must return %s, got %s", callback.text, result, selected), span = callback.span}
    }
    return {input = input, output = selected, member = selected_member}, {}
}

// Restrict conversion to synchronous eager mapping. Captured and field
// callbacks bypass the normal dynamic-array-to-slice coercion.
mapping_slice_argument :: proc(e: ^Emitter, decl: ^Proc_Decl, arg: CST_Form, text: string, specialized: bool) -> string {
    if !mapping_signature(decl) || !type_text_is_slice(decl.params[1].ty) { return text }
    ty, known := obvious_form_type(e, arg)
    if !known { return text }
    if specialized && type_text_is_dynamic_array(ty) { return slice_all_expr_text(text) }
    if !type_text_is_fixed_array(ty) { return text }
    // Odin cannot slice a fixed array returned by a function, a literal
    // or a by-value parameter. A local compound literal gives the value
    // addressable storage for this call without re-evaluating it.
    return fmt.tprintf("(&[1]%s{{%s}})^[0][:]", ty, text)
}

// Only recognize groups where every candidate is a collection mapping.
mapping_group :: proc(e: ^Emitter, name: string) -> bool {
    group, found := find_overload_decl(e, name)
    if !found { return false }
    if _, local := lookup_local_type(e, name); local { return false }
    native, data := false, false
    for member in group.overload_members {
        decl, known := find_proc_decl(e, member)
        if !known || !mapping_signature(decl) { return false }
        switch collection_shape(e, decl.params[1].ty) {
        case .Array: native = true
        case .Data:  data = true
        case .Unknown: return false
        }
    }
    return native && data
}

missing_mapping_receiver :: proc(e: ^Emitter, name: string, args: []CST_Form) -> (Compile_Error, bool) {
    if len(args) != 2 || !mapping_group(e, name) { return {}, false }
    ty, known := obvious_form_type(e, args[1])
    if !known || collection_shape(e, ty) != .Unknown || strings.contains(ty, "$") { return {}, false }
    return Compile_Error{
        message = fmt.tprintf("no implementation of %s for %s", extension_display_name(name), extension_display_name(ty)),
        span = args[1].span,
    }, true
}
