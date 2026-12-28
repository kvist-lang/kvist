package kvist

import "core:fmt"
import "core:strings"

// A single unconstrained type variable binds directly to the incoming
// item. No callback body or library name is privileged by this rule.
transform_same_type_parameter :: proc(fn: ^Proc_Decl) -> (string, bool) {
    if len(fn.params) != 1 || fn.returns.kind != .Single ||
       len(fn.where_constraints) != 0 || len(fn.extension_requirements) != 0 ||
       len(fn.mapping_requirements) != 0 || len(fn.protocol_items) != 0 {
        return "", false
    }
    param := fn.params[0].ty
    if len(param) < 2 || !strings.has_prefix(param, "$") || param[1:] != fn.returns.single_ty {
        return "", false
    }
    return param[1:], true
}

same_type_transform_call :: proc(
    e: ^Emitter, callback: CST_Form, fn: ^Proc_Decl, generic, input_text, input_ty: string,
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
            return emit_call_text(name, []string{input_text}), input_ty, {}, true
        }
        signature := fn^
        signature.params = nil
        defer delete(signature.params)
        append(&signature.params, Param{name = fn.params[0].name, ty = input_ty})
        signature.returns.single_ty = input_ty
        name = transform_callee(e, callback, name, &signature)
    }
    return emit_call_text(name, []string{input_text}), input_ty, {}, true
}
