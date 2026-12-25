package kvist

import "core:fmt"
import "core:strings"

// The collection selects a procedure before its callback is resolved. The
// procedure signature supplies the item type even for opaque collections.
Mapping_Callback :: struct {
    input, output: string,
    field: bool,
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
    callback := args[0]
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
        collection, known := obvious_form_type(e, args[1])
        if !known { return {}, {} }
        elem, ok := collection_element_type(collection)
        if !ok || strings.has_prefix(elem, "$") { return {}, {} }
        input = elem
    }

    if field {
        fields, ok := field_path_from_selector(callback)
        defer delete(fields)
        if !ok { return {}, {} }
        ty, err, found := struct_field_type_for_update_path(e, input, fields[:], "mapping callback", callback.span)
        if !found { return {}, err }
        return {input, ty, true}, {}
    }

    selected := ""
    for member in group.overload_members {
        candidate, known := find_proc_decl(e, member)
        if !known { return {}, Compile_Error{message = "cannot inspect mapping callback overload", span = callback.span} }
        if len(candidate.params) != 1 || candidate.returns.kind != .Single { continue }
        if !callback_type_texts_equivalent(e, candidate.params[0].ty, input) { continue }
        if selected != "" {
            return {}, Compile_Error{message = fmt.tprintf("ambiguous callback %s for %s", callback.text, extension_display_name(input)), span = callback.span}
        }
        selected = candidate.returns.single_ty
    }
    if selected == "" {
        return {}, Compile_Error{message = fmt.tprintf("no overload of %s accepts %s", callback.text, extension_display_name(input)), span = callback.span}
    }
    if !strings.has_prefix(result, "$") && !callback_type_texts_equivalent(e, result, selected) {
        return {}, Compile_Error{message = fmt.tprintf("callback %s must return %s, got %s", callback.text, result, selected), span = callback.span}
    }
    return {input, selected, false}, {}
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
