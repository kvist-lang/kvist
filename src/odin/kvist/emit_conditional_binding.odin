package kvist

import "core:fmt"
import "core:strings"

// Native sequence and Data destructuring take precedence at the call sites.
binding_is_conditional_tuple :: proc(binding: Binding) -> bool {
    return (binding.is_destructure || binding.is_result_binding) &&
           len(binding.pattern) > 1 && decl_head_name(binding.value) == "if"
}

conditional_tuple_types :: proc(e: ^Emitter, form: CST_Form, count: int) -> ([dynamic]string, Compile_Error) {
    if decl_head_name(form) != "if" {
        types := try_call_result_types(e, form)
        if len(types) != count {
            message := "conditional destructuring requires calls with known result signatures"
            if len(types) != 0 {
                message = fmt.tprintf("conditional destructuring expects %d results, got %d", count, len(types))
            }
            delete(types)
            return nil, {message = message, span = form.span}
        }
        return types, {}
    }
    if len(form.items) != 4 {
        return nil, {message = "conditional destructuring requires a test and both branches", span = form.span}
    }
    left, left_issue := conditional_tuple_types(e, form.items[2], count)
    if left_issue.message != "" { return nil, left_issue }
    right, right_issue := conditional_tuple_types(e, form.items[3], count)
    defer delete(right)
    if right_issue.message != "" { delete(left); return nil, right_issue }
    for ty, i in left {
        // Aliases can name the same type. Distinct types cannot share a slot.
        if resolved_zero_type_text(e, ty, preserve_distinct = true) !=
           resolved_zero_type_text(e, right[i], preserve_distinct = true) {
            delete(left)
            return nil, {
                message = fmt.tprintf("conditional destructuring result %d has different types %s and %s", i+1, ty, right[i]),
                span = form.items[3].span,
            }
        }
    }
    return left, {}
}

emit_binding_rhs :: proc(e: ^Emitter, form: CST_Form, ty: string) -> (string, Compile_Error, bool) {
    if form_has_nested_owned_value(form, e) {
        return emit_expr_with_owned_nested_temps(e, form)
    }
    if issue, bad := owned_result_usage_error(form, true, e); bad { return "", issue, false }
    return emit_expr_for_expected_type(e, form, ty)
}

emit_tuple_assignment :: proc(e: ^Emitter, form: CST_Form, names: string, scope: []CST_Form) -> (Compile_Error, bool) {
    if decl_head_name(form) != "if" {
        value, issue, ok := emit_binding_rhs(e, form, "")
        if !ok { return issue, false }
        emit_prefixed_expr_mapped(e, fmt.tprintf("%s = ", names), value, form.span)
        return {}, true
    }
    test, issue, ok := emit_if_statement_test(e, form.items[1], scope)
    if !ok { return issue, false }
    emit_prefixed_expr_mapped(e, "if ", fmt.tprintf("%s {{", test), form.items[1].span)
    for branch, i in form.items[2:] {
        if i > 0 { emit_line(e, "} else {") }
        e.indent += 1
        err, emitted := emit_tuple_assignment(e, branch, names, scope)
        e.indent -= 1
        if !emitted { return err, false }
    }
    emit_line(e, "}")
    return {}, true
}

emit_let_binding_value :: proc(e: ^Emitter, binding: Binding, let_form: CST_Form) -> (string, Compile_Error, bool) {
    if !binding_is_conditional_tuple(binding) {
        return emit_binding_rhs(e, binding.value, binding.ty)
    }
    types, issue := conditional_tuple_types(e, binding.value, len(binding.pattern))
    defer delete(types)
    if issue.message != "" { return "", issue, false }

    // Odin ternaries cannot carry multiple results. Evaluate only the selected
    // call and introduce the user's names after the entire initializer, so
    // both the condition and the arguments still see outer bindings.
    temps: [dynamic]string
    defer delete(temps)
    for ty, i in types {
        if !type_text_is_plain_value(e, resolved_zero_type_text(e, ty)) {
            return "", {
                message = fmt.tprintf("conditional destructuring requires plain values, result %d is %s. Bind the results inside each branch", i+1, ty),
                span = binding.value.span,
            }, false
        }
        temp := thread_temp_name(e)
        for transform_item_name_taken(e, temp, binding.pattern[:], let_form.items[1:]) {
            temp = thread_temp_name(e)
        }
        append(&temps, temp)
        emit_line_mapped(e, fmt.tprintf("%s: %s", temp, ty), binding.value.span)
    }
    names := strings.join(temps[:], ", ", context.temp_allocator)
    if err, ok := emit_tuple_assignment(e, binding.value, names, let_form.items[1:]); !ok { return "", err, false }
    return names, {}, true
}
