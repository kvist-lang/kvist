package kvist

import "core:fmt"
import "core:strings"

// Signature queries and call-site inference inspect declarations without
// evaluating their bodies. A mutable, consuming or optional input would
// need a different contract from the borrowed arguments used here.
callback_signature_available :: proc(fn: ^Proc_Decl) -> bool {
    if fn.returns.kind != .Single || len(fn.where_constraints) != 0 ||
       len(fn.extension_requirements) != 0 || len(fn.mapping_requirements) != 0 ||
       len(fn.protocol_items) != 0 { return false }
    for p in fn.params {
        if p.has_default || p.mutable || p.ownership == .Owned ||
           strings.has_prefix(p.name, "$") { return false }
    }
    return true
}

// Bind the callback's variable to the caller's item. A variable belonging
// to the callback must never become a type name in the caller.
Unary_Callback :: struct {
    variable, input, output: string,
}

generic_unary_signature :: proc(
    e: ^Emitter, fn: ^Proc_Decl, input: string, span: Span,
) -> (signature: Unary_Callback, err: Compile_Error, generic: bool) {
    if len(fn.params) != 1 { return }
    param := fn.params[0].ty
    if len(param) < 2 || param[0] != '$' || !valid_odin_decl_name(param[1:]) { return }
    result := fn.returns.single_ty
    if !callback_signature_available(fn) || (result != param[1:] && !type_text_is_plain_value_scalar(result)) {
        return {}, {message = "generic callback requires one borrowed input and the same type or a fixed scalar result. Use a typed fn for other signatures", span = span}, true
    }
    if result == param[1:] { result = input }
    if input != "Data" && !type_text_is_plain_value(e, input) {
        return {}, {message = fmt.tprintf("generic transform callback needs a plain value or Data, got %s. Use a typed fn with explicit ownership", input), span = span}, true
    }
    return {param[1:], input, result}, {}, true
}

generic_unary_transform_call :: proc(
    e: ^Emitter, callback: CST_Form, fn: ^Proc_Decl, sig: Unary_Callback, input_text: string,
) -> (string, string, Compile_Error, bool) {
    input_ty, output_ty := sig.input, sig.output
    name := fn.name
    if input_ty == "Data" {
        concrete, ok := managed_proc_specialization_for_bindings(e, fn, []string{sig.variable}, []string{input_ty}, true)
        if !ok {
            return "", "", {message = "cannot specialize managed transform callback", span = callback.span}, false
        }
        if err, valid := validate_callback_decl(e, concrete, callback.span); !valid {
            return "", "", err, false
        }
        name = concrete.name
    } else {
        // Odin specializes plain calls. Supply a concrete signature when
        // a consumer shadows the name bound in a saved transform.
        if !callback.bound_transform || lookup_local_binding(e, name) == nil {
            return emit_call_text(name, []string{input_text}), output_ty, {}, true
        }
        signature := fn^
        signature.params = nil
        defer delete(signature.params)
        append(&signature.params, Param{name = fn.params[0].name, ty = input_ty})
        signature.returns.single_ty = output_ty
        name = transform_callee(e, callback, name, &signature)
    }
    return emit_call_text(name, []string{input_text}), output_ty, {}, true
}

// Both types borrow from the signature. Named returns keep their own
// ownership and arity rules, including in source [name: Type] notation.
unary_callback_types :: proc(ty: string, allow_named := false) -> (input, output: string, ok: bool) {
    params, result, parsed := proc_type_parts(ty)
    if !parsed || result == "" { return }
    if !allow_named && (strings.has_prefix(result, "(") ||
       (strings.has_prefix(result, "[") && strings.has_suffix(result, "]") &&
        top_level_colon_index(result[1:len(result)-1]) >= 0)) { return }
    parts := split_top_level_commas(params)
    defer delete(parts)
    if len(parts) != 1 { return }
    colon := top_level_colon_index(parts[0])
    input = strings.trim_space(parts[0][colon+1:])
    return input, result, input != ""
}

callable_callback_input_error :: proc(e: ^Emitter, fn: ^Proc_Decl, callback: CST_Form, input: string) -> Compile_Error {
    label := mapping_call_label(callback)
    if input != "" && !strings.contains(input, "$") && !callback_type_texts_equivalent(e, input, fn.params[0].ty) {
        want, got := callback_input_names(fn.params[0].ty, input)
        return {message = fmt.tprintf("callback %s expects %s, got %s", label, want, got), span = callback.span}
    }
    return {}
}

callback_needs_one_result :: proc(callback: CST_Form) -> Compile_Error {
    return {message = fmt.tprintf("%s returns multiple values. This callback needs one result. Use a typed fn to handle the status", mapping_call_label(callback)),
            span = callback.span}
}

// A callable constant remains a value outside a callback position. Its
// generated procedure has all of the original results. A scalar consumer
// cannot decide what to do with a separate status.
check_callable_callback :: proc(
    e: ^Emitter, fn: ^Proc_Decl, callback: CST_Form, input, result: string,
) -> Compile_Error {
    if issue := callable_callback_input_error(e, fn, callback, input); issue.message != "" { return issue }
    label := mapping_call_label(callback)
    if fn.returns.kind == .Named {
        matches, named := named_callback_returns_match_expected(e, result, fn.returns.named[:])
        if !named {
            return callback_needs_one_result(callback)
        }
        if !matches || strings.contains(result, "$") {
            return {message = fmt.tprintf("callback %s needs matching concrete result types for all returned values", label), span = callback.span}
        }
    } else if result != "" && !strings.contains(result, "$") && !mapping_result_matches(e, result, fn.returns.single_ty) {
        return {message = fmt.tprintf("callback %s must return %s, got %s", label,
                  extension_display_name(result), extension_display_name(fn.returns.single_ty)), span = callback.span}
    }
    issue, _ := validate_callback_decl(e, fn, callback.span)
    return issue
}

// A collection supplies the same item type to an eager callback and to
// a step. The eager call needs a concrete procedure value, including
// for Odin's static procedure parameters. Emit a closed typed wrapper.
generic_unary_callback_value :: proc(
    e: ^Emitter, callback: CST_Form, expected: string,
) -> (text: string, err: Compile_Error, handled: bool) {
    if callback.kind != .Symbol || !type_text_is_proc(expected) { return }
    selected := callable_constant_proc(e, callback)
    input, result, unary := unary_callback_types(expected, allow_named = selected != nil)
    if selected != nil {
        if !unary { return "", {message = "a Callable constant needs a unary callback with a result", span = callback.span}, true }
        if issue := check_callable_callback(e, selected, callback, input, result); issue.message != "" {
            return "", issue, true
        }
        return selected.name, {}, true
    }
    if !unary || strings.contains(expected, "$") { return }
    name, fn, found := resolve_proc_call_decl(e, callback.text)
    if !found {
        when !EXPERIMENTAL_EXTENSIONS { return }
        if _, local := lookup_local_type(e, name); local { return }
        if _, group := find_overload_decl(e, name); !group { return }
        selected, issue := resolve_mapping_callback(e, callback, "", []string{input}, result, true)
        if issue.message != "" { return "", issue, true }
        if member, ok := find_proc_decl(e, selected.member); ok {
            if issue, valid := validate_callback_decl(e, member, callback.span); !valid { return "", issue, true }
            if _, shadowed := lookup_local_type(e, selected.member); !shadowed { return selected.member, {}, true }
        }
        return
    }
    sig, failure, inferred := generic_unary_signature(e, fn, input, callback.span)
    if !inferred { return }
    if failure.message != "" { return "", failure, true }
    if !callback_type_texts_equivalent(e, result, sig.output) { return }
    arg := "kvist_arg" if fn.name != "kvist_arg" else "kvist_value"
    call, _, issue, ok := generic_unary_transform_call(e, callback, fn, sig, arg)
    if !ok { return "", issue, true }
    return fmt.aprintf("proc(%s: %s) -> %s {{ return %s }}", arg, input, sig.output, call), {}, true
}

// Overloads need the item type from preceding steps. A saved transform
// retains the selected package member even when a consumer shadows it.
transform_unary_member :: proc(
    e: ^Emitter, callback: CST_Form, name, input: string,
) -> (selected: ^Proc_Decl, err: Compile_Error) {
    if fn, ok := find_proc_decl(e, name); ok { return fn, {} }
    if fn := callable_constant_proc(e, callback); fn != nil {
        if issue := check_callable_callback(e, fn, callback, input, ""); issue.message != "" { return nil, issue }
        return fn, {}
    }
    group, found := find_overload_decl(e, name)
    if !found || input == "" { return }
    when !EXPERIMENTAL_EXTENSIONS {
        if !scalar_method_callback(group) { return }
    }
    member, issue := resolve_mapping_callback(e, callback, "", []string{input}, "", false)
    if issue.message != "" { return nil, issue }
    selected, _ = find_proc_decl(e, member.member)
    return
}

// Inputs established by earlier value arguments are available to an
// ordinary static callback even outside collection and protocol calls.
contextual_unary_callback :: proc(
    e: ^Emitter, param: Param, callback: CST_Form, names, types: []string,
) -> (Mapping_Callback, Compile_Error) {
    if !static_proc_param(param) || (callback.kind != .Symbol && !callback.captured_constant) { return {}, {} }
    when !EXPERIMENTAL_EXTENSIONS {
        if callback.kind != .Symbol { return {}, {} }
        group, found := find_overload_decl(e, map_name(callback.text))
        if !found || !scalar_method_callback(group) { return {}, {} }
    }
    item, result, unary := unary_callback_types(param.ty)
    if !unary { return {}, {} }
    input := substitute_type_names(item, names, types)
    if strings.contains(input, "$") { return {}, {} }
    output := substitute_type_names(result, names, types)
    defer delete(output)
    return resolve_mapping_callback(e, callback, "", []string{input}, output, false)
}

// Odin cannot pass a partially polymorphic static procedure through a
// second static parameter. Bind item and result types at the caller,
// leaving captures and callback identity to normal forwarding.
needs_concrete_unary_forwarding :: proc(
    e: ^Emitter, original: ^Proc_Decl, types: []string,
) -> bool {
    for ty in types {
        if !type_text_is_plain_value(e, ty) { return false }
    }
    for param in original.params {
        if !static_proc_param(param) || !strings.contains(param.ty, "$") { continue }
        if _, _, unary := unary_callback_types(param.ty); !unary { continue }
        for form in original.body {
            if callback_used_as_argument(param.name[1:], form) { return true }
        }
    }
    return false
}
