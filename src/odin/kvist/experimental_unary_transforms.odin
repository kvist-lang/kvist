package kvist

import "core:fmt"
import "core:strings"

// A single unconstrained type variable binds directly to the incoming
// item. No callback body or library name is privileged by this rule.
transform_unary_signature :: proc(fn: ^Proc_Decl, input_ty: string) -> (param_name, output_ty: string, ok: bool) {
    if len(fn.params) != 1 || fn.returns.kind != .Single ||
       len(fn.where_constraints) != 0 || len(fn.extension_requirements) != 0 ||
       len(fn.mapping_requirements) != 0 || len(fn.protocol_items) != 0 {
        return "", "", false
    }
    if fn.params[0].mutable || fn.params[0].ownership == .Owned ||
       strings.has_prefix(fn.params[0].name, "$") { return "", "", false }
    param := fn.params[0].ty
    if len(param) < 2 || !strings.has_prefix(param, "$") { return "", "", false }
    result := fn.returns.single_ty
    if result == param[1:] { return param[1:], input_ty, true }
    // A fixed scalar result cannot borrow storage from the generic input.
    if type_text_is_plain_value_scalar(result) { return param[1:], result, true }
    return "", "", false
}

generic_unary_transform_call :: proc(
    e: ^Emitter, callback: CST_Form, fn: ^Proc_Decl, generic, input_text, input_ty, output_ty: string,
) -> (string, string, Compile_Error, bool) {
    name := fn.name
    if input_ty == "Data" {
        concrete, ok := managed_proc_specialization_for_bindings(e, fn, []string{generic}, []string{input_ty}, true)
        if !ok {
            return "", "", {message = "cannot specialize managed transform callback", span = callback.span}, false
        }
        if err, valid := validate_callback_decl(e, concrete, callback.span); !valid {
            return "", "", err, false
        }
        name = concrete.name
    } else {
        if !type_text_is_plain_value(e, input_ty) {
            return "", "", {message = fmt.tprintf("generic transform callback needs a plain value or Data, got %s. Use a typed fn with explicit ownership", input_ty), span = callback.span}, false
        }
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

// A collection supplies the same item type to an eager callback and to
// a step. The eager call needs a concrete procedure value, including
// for Odin's static procedure parameters. Emit a closed typed wrapper.
generic_unary_callback_value :: proc(
    e: ^Emitter, callback: CST_Form, expected: string,
) -> (text: string, err: Compile_Error, handled: bool) {
    if callback.kind != .Symbol || !type_text_is_proc(expected) || strings.contains(expected, "$") { return }
    _, fn, found := resolve_proc_call_decl(e, callback.text)
    if !found || len(fn.params) != 1 || !strings.has_prefix(fn.params[0].ty, "$") { return }
    inputs, parsed := proc_type_param_types(expected)
    defer delete(inputs)
    if !parsed || len(inputs) != 1 { return }
    input := inputs[0]
    if input != "Data" && !type_text_is_plain_value(e, input) { return }
    param, output, inferred := transform_unary_signature(fn, input)
    result, single := proc_type_single_return_type(expected)
    if !inferred || !single || !callback_type_texts_equivalent(e, result, output) { return }
    arg := "kvist_arg" if fn.name != "kvist_arg" else "kvist_value"
    call, _, issue, ok := generic_unary_transform_call(e, callback, fn, param, arg, input, output)
    if !ok { return "", issue, true }
    return fmt.aprintf("proc(%s: %s) -> %s {{ return %s }}", arg, input, output, call), {}, true
}
