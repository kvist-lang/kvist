package kvist

import "core:fmt"
import "core:strings"

// Native sequence and Data destructuring take precedence at the call sites.
binding_needs_tuple_slots :: proc(binding: Binding) -> bool {
    if (!binding.is_destructure && !binding.is_result_binding) || len(binding.pattern) < 2 { return false }
    head := decl_head_name(binding.value)
    return head == "if" || head == "let" || form_head_is_do(binding.value)
}

binding_tuple_types :: proc(e: ^Emitter, form: CST_Form, count: int, owner: ^Proc_Decl = nil) -> ([dynamic]string, Compile_Error) {
    if decl_head_name(form) != "if" {
        types := try_call_result_types(e, form, owner)
        when EXTERNAL_OWNERS {
            if len(types) == 0 && len(e.external_views) > 0 && len(form.items) > 1 &&
               form.items[0].kind == .Symbol && !form.items[0].local_call {
                // This establishes the shape only. Emission checks each
                // opaque slot against all viable implementations.
                name := map_name(form.items[0].text)
                defer delete(name)
                decision := overload_results(e, name, form.items[1:])
                for field in decision.fields {
                    if field.ty in e.external_views && opaque_handle_value(e, field.ty) {
                        for slot in decision.fields { append(&types, slot.ty) }
                        break
                    }
                }
            }
        }
        if len(types) == 0 || (count >= 0 && len(types) != count) {
            message := "destructuring requires calls with known result signatures"
            if len(types) != 0 {
                message = fmt.tprintf("destructuring expects %d results, got %d", count, len(types))
            }
            delete(types)
            return nil, {message = message, span = form.span}
        }
        return types, {}
    }
    if len(form.items) != 4 {
        return nil, {message = "conditional destructuring requires a test and both branches", span = form.span}
    }
    left, left_issue := binding_tuple_types(e, form.items[2], count, owner)
    if left_issue.message != "" { return nil, left_issue }
    right, right_issue := binding_tuple_types(e, form.items[3], len(left), owner)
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

// Keep every prefix and its cleanup in the original lexical scope.
// Destructure the final call once, then copy its results to the same outer
// slots used for if branches. User bindings become visible afterwards.
tuple_assignment_block :: proc(e: ^Emitter, form: CST_Form, temps: []string, scope: []CST_Form) -> CST_Form {
    if decl_head_name(form) == "let" || form_head_is_do(form) {
        last := len(form.items)-1
        block := make_list_form(form.items[:last], form.span)
        append(&block.items, tuple_assignment_block(e, form.items[last], temps, scope))
        return block
    }
    local := make_vector_form(nil, form.span)
    tail := flow_form("let", form.span)
    for _ in temps {
        name := thread_temp_name(e)
        for transform_item_name_taken(e, name, temps, scope) { name = thread_temp_name(e) }
        append(&local.items, make_symbol_form(name, form.span))
    }
    append(&tail.items, make_vector_form({local, form}, form.span))
    for temp, i in temps {
        slot := make_symbol_form(temp, form.span)
        append(&tail.items, flow_form("set!", form.span, slot, local.items[i]))
    }
    return tail
}

emit_tuple_assignment :: proc(e: ^Emitter, form: CST_Form, temps: []string, scope: []CST_Form) -> (Compile_Error, bool) {
    if decl_head_name(form) == "let" || form_head_is_do(form) {
        block := tuple_assignment_block(e, form, temps, scope)
        return emit_stmt(e, block, false, e.current_proc_returns)
    }
    if decl_head_name(form) != "if" {
        value, issue, ok := emit_binding_rhs(e, form, "")
        if !ok { return issue, false }
        names := strings.join(temps, ", ", context.temp_allocator)
        emit_prefixed_expr_mapped(e, fmt.tprintf("%s = ", names), value, form.span)
        return {}, true
    }
    test, issue, ok := emit_if_statement_test(e, form.items[1], scope)
    if !ok { return issue, false }
    emit_prefixed_expr_mapped(e, "if ", fmt.tprintf("%s {{", test), form.items[1].span)
    for branch, i in form.items[2:] {
        if i > 0 { emit_line(e, "} else {") }
        e.indent += 1
        err, emitted := emit_tuple_assignment(e, branch, temps, scope)
        e.indent -= 1
        if !emitted { return err, false }
    }
    emit_line(e, "}")
    return {}, true
}

emit_let_binding_value :: proc(e: ^Emitter, binding: Binding, let_form: CST_Form) -> (string, Compile_Error, bool) {
    if !binding_needs_tuple_slots(binding) {
        return emit_binding_rhs(e, binding.value, binding.ty)
    }
    types, issue := binding_tuple_types(e, binding.value, len(binding.pattern))
    defer delete(types)
    if issue.message != "" { return "", issue, false }

    // Results must be safe to copy before the initializer's scope ends.
    // A wrapper around an opaque handle has the same lifetime obligation
    // as the handle itself. Neither is a plain scalar.
    temps: [dynamic]string
    defer delete(temps)
    for ty, i in types {
        if !type_text_is_plain_value(e, resolved_zero_type_text(e, ty)) {
            if opaque_handle_value(e, ty) {
                if !tuple_preserves_input(e, binding.value, types[:], i) &&
                   !external_tuple_view(e, binding.value, ty, i, len(types)) {
                    return "", {
                        message = fmt.tprintf("destructuring cannot prove a common live input for result %d of type %s. Bind the results inside the block or branch", i+1, ty),
                        span = binding.value.span,
                    }, false
                }
            } else {
                return "", {
                    message = fmt.tprintf("destructuring requires plain values, result %d is %s. Bind the results inside the block or branch", i+1, ty),
                    span = binding.value.span,
                }, false
            }
        }
        temp := thread_temp_name(e)
        for transform_item_name_taken(e, temp, binding.pattern[:], let_form.items[1:]) {
            temp = thread_temp_name(e)
        }
        append(&temps, temp)
        emit_line_mapped(e, fmt.tprintf("%s: %s", temp, ty), binding.value.span)
    }
    names := strings.join(temps[:], ", ", context.temp_allocator)
    if err, ok := emit_tuple_assignment(e, binding.value, temps[:], let_form.items[1:]); !ok { return "", err, false }
    return names, {}, true
}

// Treat the initializer as one expression in the enclosing scope. The
// shared return-path visitor already follows branch tails, local aliases
// and forwarded slots. Only the outer inputs differ from a named proc.
tuple_preserves_input :: proc(e: ^Emitter, form: CST_Form, types: []string, index: int) -> bool {
    scope := Proc_Decl{returns = {kind = .Named}}
    append(&scope.body, form)
    defer delete(scope.body)
    defer delete(scope.returns.named)
    for ty in types { append(&scope.returns.named, Named_Return{ty = ty}) }
    query := Projection_Query{scope = &scope}
    defer delete(query.reads)
    defer delete(query.results)
    if !projection_readonly(e, &scope, &query, 0) { return false }
    source := projection_result(e, &scope, index, &query, 0)
    return source.ty != "" && source.inputs == 1 && query.root != ""
}
