package kvist

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

lint_defer_in_loop_form :: proc(e: ^Emitter, form: CST_Form, in_loop_scope: bool) {
    if form.kind != .List || len(form.items) == 0 {
        for item in form.items {
            lint_defer_in_loop_form(e, item, in_loop_scope)
        }
        return
    }

    head, ok := form_head_symbol_text(form)
    if !ok {
        for item in form.items {
            lint_defer_in_loop_form(e, item, in_loop_scope)
        }
        return
    }

    if head == "defer" && in_loop_scope {
        emit_coded_warning(
            e,
            "defer inside loop runs when the surrounding scope exits, not after each iteration; wrap the iteration body in block or clean up explicitly",
            form.span,
            .Ownership_Defer_In_Loop,
        )
        return
    }

    switch head {
    case "for":
        if len(form.items) > 2 {
            lint_defer_in_loop_body(e, form.items[2:], true)
        }
        return
    case "while":
        if len(form.items) > 2 {
            lint_defer_in_loop_body(e, form.items[2:], true)
        }
        return
    case "block":
        if len(form.items) > 1 {
            lint_defer_in_loop_body(e, form.items[1:], false)
        }
        return
    case "let", "with-allocator", "with-temp-allocator":
        if len(form.items) > 2 {
            lint_defer_in_loop_body(e, form.items[2:], false)
        }
        return
    }

    for item in form.items[1:] {
        lint_defer_in_loop_form(e, item, in_loop_scope)
    }
}

lint_defer_in_loop_body :: proc(e: ^Emitter, forms: []CST_Form, in_loop_scope: bool) {
    for form in forms {
        lint_defer_in_loop_form(e, form, in_loop_scope)
    }
}

bind_for_in_types :: proc(e: ^Emitter, coll_form: CST_Form, first_name, second_name: string) {
    if coll_ty, ok_coll_ty := obvious_form_type(e, coll_form); ok_coll_ty {
        if key_ty, value_ty, ok_map := map_type_parts(coll_ty); ok_map {
            if second_name == "" {
                bind_local_type(e, first_name, value_ty)
            } else {
                bind_local_type(e, first_name, key_ty)
                bind_local_type(e, second_name, value_ty)
            }
        } else if item_ty, ok_item_ty := collection_element_type(coll_ty); ok_item_ty {
            if second_name == "" {
                bind_local_type(e, first_name, item_ty)
            } else {
                bind_local_type(e, first_name, item_ty)
                bind_local_type(e, second_name, "int")
            }
        }
    }
}

emit_for_in_loop_body :: proc(e: ^Emitter, coll_form: CST_Form, coll_text, first_name, second_name: string, body: []CST_Form) -> (Compile_Error, bool) {
    emit_indent(e)
    strings.write_string(&e.builder, "for ")
    strings.write_string(&e.builder, binding_output_name(first_name))
    prefix_len := len("for ") + len(binding_output_name(first_name))
    if second_name != "" {
        strings.write_string(&e.builder, ", ")
        strings.write_string(&e.builder, binding_output_name(second_name))
        prefix_len += len(", ") + len(binding_output_name(second_name))
    }
    strings.write_string(&e.builder, " in ")
    prefix_len += len(" in ")
    parenthesize_collection := false
    if coll_form.kind == .List &&
       len(coll_form.items) == 2 &&
       (coll_form.items[1].kind == .Vector ||
        coll_form.items[1].kind == .Brace ||
        coll_form.items[1].kind == .Set) {
        if type_text, _, ok_type := parse_type_text(coll_form.items[0]); ok_type {
            delete(type_text)
            parenthesize_collection = true
        }
    }
    if parenthesize_collection {
        strings.write_byte(&e.builder, '(')
        strings.write_string(&e.builder, coll_text)
        strings.write_byte(&e.builder, ')')
        record_current_line_fragment_map(e, prefix_len+1, coll_text, coll_form.span)
    } else {
        strings.write_string(&e.builder, coll_text)
        record_current_line_fragment_map(e, prefix_len, coll_text, coll_form.span)
    }
    strings.write_string(&e.builder, " {")
    emit_raw_newline(e)
    e.indent += 1
    push_local_type_scope(e)
    bind_for_in_types(e, coll_form, first_name, second_name)
    err_body, ok_body := emit_body_forms(e, body, Return_Spec{kind = .None})
    pop_local_type_scope(e)
    if !ok_body {
        return err_body, false
    }
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

// Inner arrays borrowed from an owned group expire with the group,
// just like an unretained Data element in a temporary native array.
temporary_items_expire :: proc(e: ^Emitter, source: CST_Form, elem: string) -> bool {
    return type_text_has_managed_lifecycle(e, elem) ||
           (type_text_is_dynamic_array(elem) && nested_result_cleanup(e, source) != "")
}

emit_owned_loop_source :: proc(
    e: ^Emitter, source: CST_Form, ty: string, names: []string, body: []CST_Form,
) -> (string, Compile_Error, bool) {
    if elem, is_dynamic := dynamic_array_element_type(ty); is_dynamic && temporary_items_expire(e, source, elem) {
        if err, bad := temporary_item_escape(e, body, names); bad { return "", err, false }
    }
    return emit_owned_collection_expr(e, source, ty)
}

emit_owned_collection_expr :: proc(e: ^Emitter, source: CST_Form, ty: string) -> (string, Compile_Error, bool) {
    nested := form_has_nested_owned_value(source, e)
    if err, bad := owned_result_usage_error(source, true, e, materialize_receivers = nested); bad {
        return "", err, false
    }
    if nested { return emit_expr_with_owned_nested_temps(e, source, ty) }
    return emit_expr_for_expected_type(e, source, ty)
}

emit_for_in_loop :: proc(e: ^Emitter, coll_form: CST_Form, first_name, second_name: string, body: []CST_Form) -> (Compile_Error, bool) {
    // A registered iterator was already handled by iteration_source.
    // Catch a push-only adapter here, before Odin tries to iterate a struct.
    if e.core_reducible != nil {
        if ty, known := obvious_form_type(e, coll_form); known && transform_reduction_member(e, ty) != nil {
            return missing_iteration_source(ty, coll_form.span), false
        }
    }
    if !loop_collection_needs_temp_binding(e, coll_form) {
        err_owned, bad_owned := owned_result_usage_error(coll_form, false, e)
        if bad_owned {
            return err_owned, false
        }
        coll, err_coll, ok_coll := emit_expr(e, coll_form)
        if !ok_coll {
            return err_coll, false
        }
        return emit_for_in_loop_body(e, coll_form, coll, first_name, second_name, body)
    }

    e.temp_counter += 1
    temp := fmt.tprintf("kvist_loop_%d", e.temp_counter)
    emit_line(e, "{")
    e.indent += 1
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    coll_ty, _ := obvious_form_type(e, coll_form)
    coll, err_coll, ok_coll := emit_owned_loop_source(e, coll_form, coll_ty, []string{first_name}, body)
    if !ok_coll { return err_coll, false }
    emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", temp), coll, coll_form.span)
    emit_native_temp_cleanup(e, coll_form, coll_ty, temp)
    err_loop, ok_loop := emit_for_in_loop_body(e, coll_form, temp, first_name, second_name, body)
    if !ok_loop {
        return err_loop, false
    }
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

emit_for_data_pattern_body :: proc(e: ^Emitter, pattern: CST_Form, item_name: string, body: []CST_Form, index_name: string = "") -> (Compile_Error, bool) {
    emit_line(e, "{")
    e.indent += 1
    push_local_type_scope(e)
    if index_name != "" {
        bind_local_type(e, index_name, "int")
    }
    err_bind, ok_bind := emit_data_pattern_bindings(e, pattern, item_name)
    if !ok_bind {
        pop_local_type_scope(e)
        return err_bind, false
    }
    err_body, ok_body := emit_body_forms(e, body, Return_Spec{kind = .None})
    pop_local_type_scope(e)
    if !ok_body {
        return err_body, false
    }
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

emit_for_data_pattern_loop :: proc(e: ^Emitter, pattern, coll_form: CST_Form, body: []CST_Form, index_name: string = "") -> (Compile_Error, bool) {
    names: [dynamic]string
    defer delete(names)
    err_pattern, ok_pattern := validate_data_pattern_names(pattern, &names, true)
    if !ok_pattern {
        return err_pattern, false
    }
    if index_name != "" && name_in_list(names[:], index_name) {
        return Compile_Error{
            message = fmt.tprintf("duplicate Data loop binding `%s`", index_name),
            span = pattern.span,
        }, false
    }
    coll_ty, ok_coll_ty := obvious_form_type(e, coll_form)
    literal_data_source := coll_form.kind == .Vector || coll_form.kind == .Set
    if literal_data_source {
        coll_ty = "Data"
        ok_coll_ty = true
    }
    if !ok_coll_ty {
        return Compile_Error{message = "Data destructuring for requires a statically known Data collection or native collection of Data", span = coll_form.span}, false
    }
    is_data_source := coll_ty == "Data"
    if !is_data_source {
        if !type_text_is_slice_or_fixed_array(coll_ty) && !type_text_is_dynamic_array(coll_ty) {
            return Compile_Error{message = "Data destructuring for supports native arrays, slices, and dynamic arrays", span = coll_form.span}, false
        }
        item_ty, ok_item_ty := collection_element_type(coll_ty)
        if !ok_item_ty || item_ty != "Data" {
            return Compile_Error{message = "Data destructuring for expects Data elements", span = coll_form.span}, false
        }
    }
    mark_data_type(e)
    emit_line(e, "{")
    e.indent += 1
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    collection := thread_temp_name(e)
    iterable := collection
    if is_data_source {
        owns_data := form_produces_owned_managed_type(e, coll_form, "Data")
        if owns_data || form_has_nested_owned_value(coll_form, e) {
            if err, bad := temporary_item_escape(e, body, names[:]); bad { return err, false }
        }
        // A lookup may borrow from a nested owned expression such as
        // (:rows (edn.read text)). Scope both values to this loop.
        value, err_value, ok_value := emit_expr_with_owned_nested_temps(e, coll_form, coll_ty)
        if !ok_value {
            return err_value, false
        }
        emit_owned_data_local(e, collection, value, coll_form.span, owns_data)
        emit_line_mapped(e, fmt.tprintf(
            "assert(%s.kind == .Nil || %s.kind == .List || %s.kind == .Vector || %s.kind == .Set, \"Data for source must be nil, list, vector, or set\")",
            collection,
            collection,
            collection,
            collection,
        ), coll_form.span)
        emit_line(e, fmt.tprintf("if %s.kind != .Nil {{", collection))
        e.indent += 1
        iterable = fmt.tprintf("%s.payload.items", collection)
    } else {
        owned := loop_collection_needs_temp_binding(e, coll_form)
        value: string
        err_value: Compile_Error
        ok_value: bool
        if owned {
            value, err_value, ok_value = emit_owned_loop_source(e, coll_form, coll_ty, names[:], body)
        } else {
            value, err_value, ok_value = emit_expr_for_expected_type(e, coll_form, coll_ty)
        }
        if !ok_value { return err_value, false }
        emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", collection), value, coll_form.span)
        if owned {
            emit_native_temp_cleanup(e, coll_form, coll_ty, collection)
        }
    }
    item_name := thread_temp_name(e)
    loop_names := item_name
    if index_name != "" {
        loop_names = fmt.tprintf("%s, %s", item_name, index_name)
    }
    emit_line(e, fmt.tprintf("for %s in %s {{", loop_names, iterable))
    e.indent += 1
    err_body, ok_body := emit_for_data_pattern_body(e, pattern, item_name, body, index_name)
    if !ok_body {
        return err_body, false
    }
    e.indent -= 1
    emit_line(e, "}")
    if is_data_source {
        e.indent -= 1
        emit_line(e, "}")
    }
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

emit_source_each_loop :: proc(e: ^Emitter, source_form: CST_Form, source: ^Source_Decl, value_name, index_name: string, body: []CST_Form) -> (Compile_Error, bool) {
    state_ty, err_state_ty, ok_state_ty := source_state_type(e, source)
    if !ok_state_ty {
        return err_state_ty, false
    }
    err_protocol, ok_protocol := validate_source_protocol(e, source, state_ty, source_form.span)
    if !ok_protocol {
        return err_protocol, false
    }
    arg_texts, err_args, ok_args := source_call_arg_texts(e, source, source_form)
    if !ok_args {
        return err_args, false
    }
    item_ty, err_item_ty, ok_item_ty := source_call_item_type(e, source, source_form)
    if !ok_item_ty {
        return err_item_ty, false
    }
    source_text := source_call_text(e, source, arg_texts[:])
    temp := source_temp_name(e)
    ok_name := source_ok_name(e)
    source_index := ""
    if index_name != "" {
        source_index = loop_temp_name(e, "source_index")
    }

    emit_line(e, "{")
    e.indent += 1
    push_local_type_scope(e)
    emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", temp), source_text, source_form.span)
    if source.has_dispose {
        emit_line(e, fmt.tprintf("defer %s(&%s)", source.dispose_name, temp))
    }
    if source_index != "" {
        emit_line(e, fmt.tprintf("%s := 0", source_index))
    }
    emit_line(e, "for {")
    e.indent += 1
    emit_line(e, fmt.tprintf("%s, %s := %s(&%s)", binding_output_name(value_name), ok_name, source.next_name, temp))
    emit_line(e, fmt.tprintf("if !%s %s", ok_name, "{"))
    e.indent += 1
    emit_line(e, "break")
    e.indent -= 1
    emit_line(e, "}")
    push_local_type_scope(e)
    if source_index != "" {
        emit_loop_binding_assignment(e, index_name, source_index)
    }
    if !is_discard_binding_name(value_name) {
        bind_local_type(e, value_name, item_ty)
    }
    if !is_discard_binding_name(index_name) {
        bind_local_type(e, index_name, "int")
    }
    err_body, ok_body := emit_body_forms(e, body, Return_Spec{kind = .None})
    pop_local_type_scope(e)
    if !ok_body {
        return err_body, false
    }
    if source_index != "" {
        emit_line(e, fmt.tprintf("%s += 1", source_index))
    }
    e.indent -= 1
    emit_line(e, "}")
    pop_local_type_scope(e)
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

// A mapcat adds physical loops, but a Kvist break still targets the source
// loop. Each nested user for/while saves and restores its own break target.
transform_for_label_prefix :: proc(e: ^Emitter, steps: []Transform_Step) -> string {
    for step in steps {
        if step.kind == .Mapcat {
            e.loop_break_label = loop_temp_name(e, "source")
            return fmt.tprintf("%s: ", e.loop_break_label)
        }
    }
    return ""
}

emit_transform_for_body :: proc(e: ^Emitter, steps: []Transform_Step, initial_text, initial_ty, index_name, value_name, key_name, key_ty: string, body: []CST_Form) -> (Compile_Error, bool) {
    base_indent := e.indent
    borrowed := false
    value_text, value_ty, close_count, err_pipeline, ok_pipeline := emit_transform_pipeline_body(e, &e.builder, steps, initial_text, initial_ty, base_indent, loop_view = &borrowed)
    if !ok_pipeline {
        return err_pipeline, false
    }

    e.indent = base_indent + close_count
    emit_loop_binding_assignment(e, value_name, value_text)
    push_local_type_scope(e)
    if !is_discard_binding_name(index_name) {
        bind_local_type(e, index_name, "int")
    }
    if !is_discard_binding_name(key_name) {
        bind_local_type(e, key_name, key_ty)
    }
    if !is_discard_binding_name(value_name) {
        bind_local_type(e, value_name, value_ty)
    }
    if borrowed && !is_discard_binding_name(value_name) {
        names := []string{value_name}
        budget := 2048
        for stmt in body {
            issue := scratch_stores(e, nil, stmt, names, nil, &budget, 0)
            if issue.message != "" || callback_consumes_buffer(e, []CST_Form{stmt}, names) {
                pop_local_type_scope(e)
                e.indent = base_indent
                return {message = "a projected view is borrowed for one iteration. Keep the original row or copy the elements before saving them", span = stmt.span}, false
            }
        }
    }
    err_body, ok_body := emit_body_forms(e, body, Return_Spec{kind = .None})
    pop_local_type_scope(e)
    e.indent = base_indent
    if !ok_body {
        return err_body, false
    }
    if !is_discard_binding_name(index_name) {
        e.indent = base_indent + close_count
        emit_line(e, fmt.tprintf("%s += 1", index_name))
        e.indent = base_indent
    }
    emit_transform_closers(&e.builder, base_indent+close_count, close_count)
    return {}, true
}

emit_transform_for_collection_loop_body :: proc(e: ^Emitter, coll_form: CST_Form, coll_text, coll_ty, index_name, value_name: string, transform_form: CST_Form, body: []CST_Form) -> (Compile_Error, bool) {
    source_elem_ty, ok_source_elem_ty := transform_source_value_type(coll_ty)
    if !ok_source_elem_ty {
        if transform_reduction_member(e, coll_ty) != nil {
            return missing_iteration_source(coll_ty, coll_form.span), false
        }
        return Compile_Error{message = fmt.tprintf("for :transform expects slice, array, or map source, got %s", coll_ty), span = coll_form.span}, false
    }
    key_name := ""
    key_ty := ""
    loop_index_name := index_name
    if map_key_ty, _, ok_map := map_type_parts(coll_ty); ok_map {
        key_ty = map_key_ty
        key_name = index_name
        loop_index_name = ""
    }
    steps, err_steps, ok_steps := parse_transform_steps(e, transform_form)
    if !ok_steps {
        return err_steps, false
    }
    err_prelude, ok_prelude := emit_transform_state_prelude(e, &e.builder, steps[:], e.indent, source_elem_ty)
    if !ok_prelude {
        return err_prelude, false
    }
    if !is_discard_binding_name(loop_index_name) {
        emit_line(e, fmt.tprintf("%s := 0", loop_index_name))
    }
    prefix := transform_for_label_prefix(e, steps[:])
    item_name := transform_item_name(e, []string{index_name, value_name}, body)
    emit_line(e, transform_source_loop_header(coll_ty, coll_text, key_name, item_name, prefix))
    e.indent += 1
    if guard := transform_pull_guard(steps[:]); guard != "" {
        emit_line(e, guard)
    }
    err_body, ok_body := emit_transform_for_body(e, steps[:], item_name, source_elem_ty, loop_index_name, value_name, key_name, key_ty, body)
    e.indent -= 1
    if !ok_body {
        return err_body, false
    }
    emit_line(e, "}")
    return {}, true
}

emit_transform_for_collection_loop :: proc(e: ^Emitter, coll_form: CST_Form, index_name, value_name: string, transform_form: CST_Form, body: []CST_Form) -> (Compile_Error, bool) {
    if form_is_transform_loop_call(coll_form) {
        spec, err_spec, ok_spec := transform_loop_source(e, coll_form)
        if !ok_spec {
            return err_spec, false
        }
        steps, err_steps, ok_steps := parse_transform_steps(e, transform_form)
        if !ok_steps {
            return err_steps, false
        }
        err_prelude, ok_prelude := emit_transform_state_prelude(e, &e.builder, steps[:], e.indent, spec.item_ty)
        if !ok_prelude {
            return err_prelude, false
        }
        if !is_discard_binding_name(index_name) {
            emit_line(e, fmt.tprintf("%s := 0", index_name))
        }
        prefix := transform_for_label_prefix(e, steps[:])
        emit_line(e, fmt.tprintf("%sfor %s, %s in %s %s", prefix, spec.key_name, spec.value_name, spec.source_text, "{"))
        e.indent += 1
        if guard := transform_pull_guard(steps[:]); guard != "" {
            emit_line(e, guard)
        }
        item_name := transform_item_name(e, []string{index_name, value_name, spec.key_name, spec.value_name}, body)
        emit_line(e, fmt.tprintf("%s := %s", item_name, spec.item_text))
        err_body, ok_body := emit_transform_for_body(e, steps[:], item_name, spec.item_ty, index_name, value_name, "", "", body)
        if !ok_body {
            return err_body, false
        }
        e.indent -= 1
        emit_line(e, "}")
        return {}, true
    }
    coll_ty, ok_coll_ty := obvious_form_type(e, coll_form)
    if !ok_coll_ty {
        return Compile_Error{message = "for :transform expects a collection with an obvious type; bind or annotate it first", span = coll_form.span}, false
    }
    if !loop_collection_needs_temp_binding(e, coll_form) {
        err_owned, bad_owned := owned_result_usage_error(coll_form, false, e)
        if bad_owned {
            return err_owned, false
        }
        coll, err_coll, ok_coll := emit_expr(e, coll_form)
        if !ok_coll {
            return err_coll, false
        }
        return emit_transform_for_collection_loop_body(e, coll_form, coll, coll_ty, index_name, value_name, transform_form, body)
    }

    e.temp_counter += 1
    temp := fmt.tprintf("kvist_loop_%d", e.temp_counter)
    emit_line(e, "{")
    e.indent += 1
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    coll, err_coll, ok_coll := emit_owned_loop_source(e, coll_form, coll_ty, []string{value_name}, body)
    if !ok_coll { return err_coll, false }
    emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", temp), coll, coll_form.span)
    emit_native_temp_cleanup(e, coll_form, coll_ty, temp)
    err_loop, ok_loop := emit_transform_for_collection_loop_body(e, coll_form, temp, coll_ty, index_name, value_name, transform_form, body)
    if !ok_loop {
        return err_loop, false
    }
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

emit_transform_for_source_loop :: proc(e: ^Emitter, source_form: CST_Form, source: ^Source_Decl, index_name, value_name: string, transform_form: CST_Form, body: []CST_Form) -> (Compile_Error, bool) {
    state_ty, err_state_ty, ok_state_ty := source_state_type(e, source)
    if !ok_state_ty {
        return err_state_ty, false
    }
    err_protocol, ok_protocol := validate_source_protocol(e, source, state_ty, source_form.span)
    if !ok_protocol {
        return err_protocol, false
    }
    arg_texts, err_args, ok_args := source_call_arg_texts(e, source, source_form)
    if !ok_args {
        return err_args, false
    }
    item_ty, err_item_ty, ok_item_ty := source_call_item_type(e, source, source_form)
    if !ok_item_ty {
        return err_item_ty, false
    }
    steps, err_steps, ok_steps := parse_transform_steps(e, transform_form)
    if !ok_steps {
        return err_steps, false
    }
    source_text := source_call_text(e, source, arg_texts[:])
    temp := source_temp_name(e)
    ok_name := source_ok_name(e)

    emit_line(e, "{")
    e.indent += 1
    push_local_type_scope(e)
    emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", temp), source_text, source_form.span)
    if source.has_dispose {
        emit_line(e, fmt.tprintf("defer %s(&%s)", source.dispose_name, temp))
    }
    err_prelude, ok_prelude := emit_transform_state_prelude(e, &e.builder, steps[:], e.indent, item_ty)
    if !ok_prelude {
        return err_prelude, false
    }
    if !is_discard_binding_name(index_name) {
        emit_line(e, fmt.tprintf("%s := 0", index_name))
    }
    prefix := transform_for_label_prefix(e, steps[:])
    emit_line(e, fmt.tprintf("%sfor %s", prefix, "{"))
    e.indent += 1
    if guard := transform_pull_guard(steps[:]); guard != "" {
        emit_line(e, guard)
    }
    item_name := transform_item_name(e, []string{index_name, value_name}, body)
    emit_line(e, fmt.tprintf("%s, %s := %s(&%s)", item_name, ok_name, source.next_name, temp))
    emit_line(e, fmt.tprintf("if !%s %s", ok_name, "{"))
    e.indent += 1
    emit_line(e, "break")
    e.indent -= 1
    emit_line(e, "}")
    err_body, ok_body := emit_transform_for_body(e, steps[:], item_name, item_ty, index_name, value_name, "", "", body)
    e.indent -= 1
    if !ok_body {
        return err_body, false
    }
    emit_line(e, "}")
    pop_local_type_scope(e)
    e.indent -= 1
    emit_line(e, "}")
    return {}, true
}

is_plain_identifier_text :: proc(text: string) -> bool {
    if len(text) == 0 {
        return false
    }
    for ch, idx in text {
        alpha := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
        digit := ch >= '0' && ch <= '9'
        if !(alpha || digit || ch == '_') {
            return false
        }
        if idx == 0 && digit {
            return false
        }
    }
    return true
}

emit_proc_literal_expr :: proc(e: ^Emitter, form: CST_Form, expected := "") -> (string, Compile_Error, bool) {
    if len(form.items) < 2 || !is_symbol(form.items[0], "fn") || form.items[1].kind != .Vector {
        return "", Compile_Error{message = "invalid function literal", span = form.span}, false
    }

    if form.runtime_capture {
        return "", {message = "a captured local rule cannot escape. Call it directly or pass it to a non-escaping callback", span = form.span}, false
    }
    parsed, err_parse, ok_parse := parse_callback_literal_for_param(e, form, expected)
    if !ok_parse {
        return "", err_parse, false
    }
    when EXPERIMENTAL_EXTENSIONS {
        if proc_literal_uses_rule_capture(e, parsed) {
            return "", {message = "a captured local rule cannot escape inside a stored fn. Pass the fn directly to a non-escaping callback", span = form.span}, false
        }
    }
    // An inferred local or a generic parameter may have no expected
    // procedure type. The literal still borrows all its ordinary inputs.
    if err, valid := validate_callback_literal(e, parsed, form.span); !valid {
        return "", err, false
    }
    return emit_proc_literal_text(e, parsed.params[:], parsed.returns, parsed.body[:])
}

Proc_Literal :: struct {
    params:  [dynamic]Param,
    returns: Return_Spec,
    body:    [dynamic]CST_Form,
}

// A local constant is evaluated when bound. Its generated callback
// borrows the item and returns the scalar saved in the enclosing scope.
parse_callback_literal :: proc(e: ^Emitter, form: CST_Form, input := "") -> (Proc_Literal, Compile_Error, bool) {
    parsed, err, ok := parse_proc_literal_form(form)
    when EXPERIMENTAL_EXTENSIONS {
        if ok && form.captured_constant {
            if len(parsed.params) != 1 || len(parsed.body) != 1 || parsed.returns.kind != .Single {
                return {}, {message = "invalid captured constant callback", span = form.span}, false
            }
            if input != "" { parsed.params[0].ty = input }
            // A literal already has a scalar result type from expansion.
            if parsed.body[0].kind == .Number || parsed.body[0].kind == .Bool { return parsed, {}, true }
            if parsed.body[0].kind != .Symbol {
                return {}, {message = "expected a scalar literal or a captured binding", span = form.span}, false
            }
            name := map_name(parsed.body[0].text)
            defer delete(name)
            ty, found := lookup_local_type(e, name)
            if !found || !type_text_is_plain_value_scalar(ty) {
                return {}, {message = "captured constant requires a known scalar value", span = form.span}, false
            }
            parsed.returns.single_ty = ty
        }
    }
    return parsed, err, ok
}

parse_callback_literal_for_param :: proc(e: ^Emitter, callback: CST_Form, expected: string) -> (Proc_Literal, Compile_Error, bool) {
    input := ""
    when EXPERIMENTAL_EXTENSIONS {
        if callback.captured_constant {
            params, valid := proc_type_param_types(expected)
            defer delete(params)
            if !valid || len(params) != 1 || strings.contains(params[0], "$") {
                return {}, {message = fmt.tprintf("captured constant needs a concrete unary input, got %s", expected), span = callback.span}, false
            }
            input = params[0]
        }
    }
    return parse_callback_literal(e, callback, input)
}

parse_proc_literal_form :: proc(form: CST_Form) -> (Proc_Literal, Compile_Error, bool) {
    if len(form.items) < 2 || !is_symbol(form.items[0], "fn") || form.items[1].kind != .Vector {
        return Proc_Literal{}, Compile_Error{message = "invalid function literal", span = form.span}, false
    }

    params, err_params, ok_params := parse_param_vector(form.items[1])
    if !ok_params {
        return Proc_Literal{}, err_params, false
    }

    body_index := 2
    returns := Return_Spec{kind = .None}
    if body_index < len(form.items) && is_symbol(form.items[body_index], "->") {
        if body_index+1 >= len(form.items) {
            return Proc_Literal{}, Compile_Error{message = "missing function literal return spec", span = form.items[body_index].span}, false
        }
        return_form := form.items[body_index+1]
        #partial switch return_form.kind {
        case .Vector:
            if vector_is_named_returns(return_form) {
                named, err_named, ok_named := parse_named_returns(return_form)
                if !ok_named {
                    return Proc_Literal{}, err_named, false
                }
                returns.kind = .Named
                returns.named = named
                body_index += 2
            } else {
                return_text, next_index, err_return, ok_return := parse_type_text_from_forms(form.items[:], body_index+1)
                if !ok_return {
                    return Proc_Literal{}, err_return, false
                }
                returns.kind = .Single
                returns.single_ty = return_text
                body_index = next_index
            }
        case .Symbol, .List, .Keyword:
            return_text, next_index, err_return, ok_return := parse_type_text_from_forms(form.items[:], body_index+1)
            if !ok_return {
                return Proc_Literal{}, err_return, false
            }
            returns.kind = .Single
            returns.single_ty = return_text
            body_index = next_index
        case:
            return Proc_Literal{}, Compile_Error{message = "unsupported function literal return spec", span = return_form.span}, false
        }
    }
    if body_index >= len(form.items) {
        return Proc_Literal{}, Compile_Error{message = "function literal body is empty", span = form.span}, false
    }

    body: [dynamic]CST_Form
    for item in form.items[body_index:] {
        append(&body, item)
    }
    return Proc_Literal{
        params  = params,
        returns = returns,
        body    = body,
    }, Compile_Error{}, true
}

proc_literal_emitter :: proc(e: ^Emitter, returns: Return_Spec) -> Emitter {
    ensure_emitter_indexes(e)
    inner := Emitter{
        builder     = strings.builder_make(),
        indent      = 1,
        decls       = e.decls,
        indexes     = e.indexes,
        direct_returns = e.direct_returns,
        structs     = e.structs,
        unions      = e.unions,
        enum_case_scope = e.enum_case_scope,
        local_structs = e.local_structs,
        local_unions  = e.local_unions,
        features    = e.features,
        source_map  = e.source_map,
        warnings    = e.warnings,
        line        = e.line,
        temp_counter = e.temp_counter,
        captured_proc_specializations = e.captured_proc_specializations,
        current_proc_returns = returns,
        extension_requirements = e.extension_requirements,
        repl_value_names = e.repl_value_names,
        repl_var_names = e.repl_var_names,
        repl_debug_enabled = e.repl_debug_enabled,
        repl_debug_capture_values = e.repl_debug_capture_values,
        import_cache = e.import_cache,
    }
    inner.call_inspection = e.call_inspection
    inner.current_source_path = e.current_source_path
    inner.current_source_file = e.current_source_file
    return inner
}

// A procedure value carries no ownership transfer for its inputs. An
// outer call can invoke a callback zero or many times, so moving the
// original owner at that call would be unsound. Direct calls still use
// the named procedure's inferred contract.
callback_input_can_own_storage :: proc(e: ^Emitter, ty: string) -> bool {
    return type_text_is_owned_result(ty) || type_text_is_slice(ty) ||
           type_text_is_string(ty) || type_text_has_data_lifecycle(e, ty)
}

consuming_callback_error :: proc(param: Param, span: Span) -> Compile_Error {
    return Compile_Error{
        message = fmt.tprintf(
            "callback consumes parameter %s but callback inputs are borrowed. Call the consuming procedure directly",
            param.name,
        ),
        span = span,
    }
}

validate_callback_literal :: proc(e: ^Emitter, literal: Proc_Literal, span: Span) -> (Compile_Error, bool) {
    return validate_procedure_value_ownership(e, literal.params[:], literal.returns, literal.body[:], span, false)
}

validate_callback_decl :: proc(e: ^Emitter, decl: ^Proc_Decl, span: Span) -> (Compile_Error, bool) {
    return validate_procedure_value_ownership(e, decl.params[:], decl.returns, decl.body[:], span, true)
}

// A view can keep the source buffer alive through a struct field or
// another slice. In either case deleting the descriptor frees storage
// still owned by the caller.
callback_buffer_type :: proc(e: ^Emitter, ty: string, depth := 0) -> bool {
    if type_text_is_dynamic_array(ty) || type_text_is_slice(ty) { return true }
    if depth >= 16 { return false }
    if decl, found := find_struct_decl(e, ty); found {
        for field in decl.fields {
            if callback_buffer_type(e, field.ty, depth+1) { return true }
        }
    }
    return false
}

callback_buffer_alias :: proc(e: ^Emitter, value: CST_Form, names: []string) -> bool {
    head := decl_head_name(value)
    if (head == "slice" || head == "odin-slice" || head == "__kvist_slice") && len(value.items) > 1 {
        return callback_buffer_alias(e, value.items[1], names)
    }
    root, fields, span, field := field_path_place_parts(value)
    defer delete(fields)
    if !field { root = value }
    for name in names {
        if !result_symbol_maps_to_name(root, name) { continue }
        if !field { return true }
        if ty, found := lookup_local_type(e, name); found {
            ft, _, known := struct_field_type_for_update_path(e, ty, fields[:], "callback", span)
            if known { return callback_buffer_type(e, ft) }
        }
        return true
    }
    return false
}

// A native array alias copies the descriptor, not the storage. Follow
// sequential let bindings before a consuming callback can invalidate
// the pipeline's pending delete. Managed Data aliases retain separately.
callback_consumes_buffer :: proc(e: ^Emitter, body: []CST_Form, names: []string) -> bool {
    for form in body {
        head, known := form_head_symbol_text(form)
        if !known || head == "quote" || head == "quasiquote" || head == "fn" { continue }
        if head == "let" && len(form.items) >= 3 {
            bindings, _, parsed := parse_let_bindings(form.items[1])
            defer delete(bindings)
            if !parsed { continue }
            active: [dynamic]string
            defer delete(active)
            append(&active, ..names)
            for b in bindings {
                if callback_consumes_buffer(e, []CST_Form{b.value}, active[:]) { return true }
                alias := callback_buffer_alias(e, b.value, active[:])
                for i := len(active)-1; i >= 0; i -= 1 {
                    if binding_declares_mapped_name(b, active[i]) { unordered_remove(&active, i) }
                }
                if alias && b.name != "" {
                    if b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup { return true }
                    append(&active, b.name)
                }
            }
            if callback_consumes_buffer(e, form.items[2:], active[:]) { return true }
            continue
        }
        for name in names {
            if form_is_delete_of_name(e, form, name) { return true }
        }
        for arg, i in form.items[1:] {
            if callback_buffer_alias(e, arg, names) &&
               (head == "delete" || call_arg_targets_owned_param(e, form, i+1)) { return true }
        }
        if callback_consumes_buffer(e, form.items[1:], names) { return true }
    }
    return false
}

validate_procedure_value_ownership :: proc(
    e: ^Emitter, params: []Param, returns: Return_Spec,
    body: []CST_Form, span: Span, named: bool,
) -> (Compile_Error, bool) {
    for param in params {
        buffer := callback_buffer_type(e, param.ty)
        if named && param.ownership != .Owned && !buffer { continue }
        if !buffer && !callback_input_can_own_storage(e, param.ty) { continue }
        if !named || returns.kind != .None || (buffer && param.ownership != .Owned) {
            // Returning an alias can also mark a parameter as owned.
            // Check destruction and consuming calls in the callback's
            // own scope. Only literals can see the caller's locals.
            scope := proc_literal_emitter(e, returns)
            defer strings.builder_destroy(&scope.builder)
            if !named { append(&scope.local_types, ..e.local_types[:]) }
            defer delete(scope.local_types)
            for p in params { bind_local_type(&scope, p.name, p.ty, p.ownership) }
            if buffer {
                if !callback_consumes_buffer(&scope, body, []string{param.name}) { continue }
            } else if !body_consumes_data_parameter(&scope, body, param.name) { continue }
        }
        return consuming_callback_error(param, span), false
    }
    return {}, true
}

emit_proc_literal_text :: proc(e: ^Emitter, params: []Param, returns: Return_Spec, body: []CST_Form, capture_count := 0) -> (string, Compile_Error, bool) {
    for param in params {
        mark_keyword_type_for_text(e, param.ty)
    }
    mark_keyword_type_for_return_spec(e, returns)
    sub := proc_literal_emitter(e, returns)
    defer strings.builder_destroy(&sub.builder)

    when CORE_COLLECTIONS {
        // A selector is compile-time information. Make it available to
        // the inner reducer without capturing a nonexistent procedure.
        for ctx in e.callback_contexts {
            if ctx.field_selector == "" { continue }
            if _, active := lookup_callback_context(e, ctx.name); active {
                bind_field_callback_context(&sub, ctx.name, ctx.field_selector)
            }
        }
    }
    // Captures are explicit parameters. Other enclosing bindings are not
    // in scope in the generated Odin proc, including at debug pauses.
    for param, idx in params {
        if idx < capture_count {
            if ctx, known := lookup_callback_context(e, param.name); known && len(ctx.capture_names) > 0 {
                ty, _ := lookup_local_type(e, param.name)
                bind_local_type(&sub, param.name, ty)
                bind_callback_context(&sub, param.name, param.ty, ctx.capture_names[:])
                continue
            }
        }
        bind_local_type(&sub, param.name, param.ty)
    }

    // A source fn owns its own loop and failure exits. An outer plan cannot see
    // resources acquired by its callback, which may run zero or many times.
    shadow: Ownership_IR_Shadow_Proc
    plan: Ownership_IR_Cleanup_Plan
    defer if sub.current_ownership_plan != nil {
        ownership_ir_cleanup_plan_delete(&plan)
        ownership_ir_shadow_proc_delete(&shadow)
    }
    if returns.kind != .None || body_has_flow_exit(body, bare_only = false) {
        literal := Proc_Decl{returns = returns}
        append(&literal.params, ..params)
        append(&literal.body, ..body)
        issue: Compile_Error
        ok: bool
        shadow, plan, issue, ok = ownership_ir_plan_proc(&sub, &literal)
        sub.current_ownership_shadow = &shadow
        sub.current_ownership_plan = &plan
        if !ok { return "", issue, false }
        if err, valid := emit_ownership_plan_diagnostics(&sub, plan); !valid { return "", err, false }
    }

    strings.write_string(&sub.builder, "proc(")
    for param, idx in params {
        if idx > 0 {
            strings.write_string(&sub.builder, ", ")
        }
        fmt.sbprintf(&sub.builder, "%s: %s", param.name, param.ty)
    }
    strings.write_byte(&sub.builder, ')')
    emit_return_spec(&sub, returns)
    strings.write_string(&sub.builder, " {\n")
    debug_emit_proc_frame_scope(&sub)
    err_body, ok_body := emit_body_forms(&sub, body, returns)
    if !ok_body {
        return "", err_body, false
    }
    strings.write_string(&sub.builder, "}")
    return strings.clone(strings.to_string(sub.builder)), {}, true
}

name_in_list :: proc(names: []string, name: string) -> bool {
    for existing in names {
        if existing == name {
            return true
        }
    }
    return false
}

append_capture_param_unique :: proc(captures: ^[dynamic]Param, capture: Param) {
    for existing in captures^ {
        if existing.name == capture.name {
            return
        }
    }
    append(captures, capture)
}

proc_literal_capture_param :: proc(name, ty: string) -> Param {
    // `$T` introduces T on the enclosing procedure. A nested proc captures a
    // value of that already-bound type and must refer to it as `T`, including
    // inside compound types such as `[]T`; spelling `$T` again would try to
    // introduce a new polymorphic parameter in a value parameter position.
    capture_ty, _ := strings.replace_all(
        ty,
        "$",
        "",
        context.temp_allocator,
    )
    return Param{name = name, ty = capture_ty}
}

proc_literal_capture_root :: proc(name: string) -> string {
    root := name
    if dot := strings.index(root, "."); dot > 0 {
        root = root[:dot]
    }
    for strings.has_suffix(root, "^") {
        root = root[:len(root)-1]
    }
    return root
}

// For a generated immediate call we can record the precise free uses
// during the existing lexical walk. A normal callback never rewrites them.
Expression_Capture_Use :: struct {
    root: string,
    site: ^CST_Form,
    address: bool,
    argument: Call_Argument, // Direct consumer of the address, if there is one.
}

collect_proc_literal_captures :: proc(e: ^Emitter, body: []CST_Form, param_names: []string, uses: ^[dynamic]Expression_Capture_Use = nil) -> (captures: [dynamic]Param) {
    for &form in body {
        collect_proc_literal_captures_from_form(e, &form, param_names, &captures, uses)
    }
    // Capturing a specialized callback also captures its environment.
    // The nested Odin procedure needs the complete physical signature.
    for i in 0..<len(captures) {
        capture := captures[i]
        ctx, known := lookup_callback_context(e, capture.name)
        if !known || len(ctx.capture_names) == 0 { continue }
        captures[i] = proc_literal_capture_param(capture.name, ctx.capture_type)
        for name in ctx.capture_names {
            if ty, typed := lookup_local_type(e, name); typed {
                append_capture_param_unique(&captures, proc_literal_capture_param(name, ty))
            }
        }
    }
    return captures
}

collect_proc_literal_captures_from_form :: proc(
    e: ^Emitter, form: ^CST_Form, bound_names: []string, captures: ^[dynamic]Param,
    uses: ^[dynamic]Expression_Capture_Use = nil, address := false,
) {
    #partial switch form.kind {
    case .Symbol:
        if form.bound_transform { return }
        if uses != nil && len(form.text) > 1 && form.text[0] == '&' {
            target := make_symbol_form(form.text[1:], form.span)
            form^ = make_list_form({make_symbol_form("addr", form.span), target}, form.span)
            collect_proc_literal_captures_from_form(e, form, bound_names, captures, uses)
            return
        }
        name := map_name(form.text)
        if name_in_list(bound_names, name) {
            return
        }
        when CORE_COLLECTIONS {
            if ctx, known := lookup_callback_context(e, name); known && ctx.field_selector != "" { return }
        }
        if ty, ok := lookup_local_type(e, name); ok {
            if uses != nil { append(uses, Expression_Capture_Use{name, form, address, {}}) }
            append_capture_param_unique(
                captures,
                proc_literal_capture_param(name, ty),
            )
            return
        }
        // Dereferences and field selectors are represented as one symbol.
        // Capture the typed local at the selector root so block expressions
        // can read `pointer^` and `pointer^.field` through their generated
        // procedure literal.
        root := proc_literal_capture_root(name)
        if root != name && !name_in_list(bound_names, root) {
            if ty, ok := lookup_local_type(e, root); ok {
                if uses != nil { append(uses, Expression_Capture_Use{root, form, address, {}}) }
                append_capture_param_unique(
                    captures,
                    proc_literal_capture_param(root, ty),
                )
            }
        }
    case .List:
        if uses != nil && len(form.items) == 2 && is_symbol(form.items[0], "addr") &&
           form.items[1].kind == .Symbol && !strings.contains(form.items[1].text, "^") {
            collect_proc_literal_captures_from_form(e, &form.items[1], bound_names, captures, uses, true)
            return
        }
        if len(form.items) > 0 && is_symbol(form.items[0], "quote") { return }
        if len(form.items) > 0 && is_symbol(form.items[0], "fn") {
            // A callback inside another callback can use an outer local.
            // Forward that local through the enclosing procedure too.
            if form.bound_transform { return }
            nested, _, ok := parse_proc_literal_form(form^)
            if !ok { return }
            defer delete(nested.body)
            defer delete(nested.params)
            defer delete(nested.returns.named)
            names: [dynamic]string
            defer delete(names)
            append(&names, ..bound_names)
            for param in nested.params { append(&names, param.name) }
            for result in nested.returns.named { append(&names, result.name) }
            // Keep sites in the original tree. The parsed body's shallow
            // copy goes away here, before addressed roots are rewritten.
            start := len(uses^) if uses != nil else 0
            for &item in form.items[len(form.items)-len(nested.body):] {
                collect_proc_literal_captures_from_form(e, &item, names[:], captures, uses)
            }
            // A nested procedure owns its address-taking operations.
            // Its arguments cannot prove a pointer local to the outer call.
            if uses != nil {
                for &use in uses^[start:] { use.argument = {} }
            }
            return
        }
        if len(form.items) >= 3 &&
           is_symbol(form.items[0], "for") &&
           form.items[1].kind == .Vector {
            binding := form.items[1]
            collection_index := -1
            bound_count := 0
            transform_index := -1
            switch len(binding.items) {
            case 2:
                collection_index = 1
                bound_count = 1
            case 3:
                collection_index = 2
                bound_count = 2
            case 4:
                if binding.items[2].kind == .Keyword && binding.items[2].text == ":transform" {
                    collection_index = 1
                    bound_count = 1
                    transform_index = 3
                }
            case 5:
                if binding.items[3].kind == .Keyword && binding.items[3].text == ":transform" {
                    collection_index = 2
                    bound_count = 2
                    transform_index = 4
                }
            }
            if collection_index >= 0 {
                collect_proc_literal_captures_from_form(
                    e,
                    &binding.items[collection_index],
                    bound_names,
                    captures, uses,
                )
                if transform_index >= 0 {
                    collect_proc_literal_captures_from_form(
                        e,
                        &binding.items[transform_index],
                        bound_names,
                        captures, uses,
                    )
                }
                loop_bound: [dynamic]string
                for name in bound_names {
                    append(&loop_bound, name)
                }
                for target in binding.items[:bound_count] {
                    if target.kind == .Symbol {
                        append(&loop_bound, map_name(target.text))
                    } else if target.kind == .Vector || target.kind == .Brace {
                        pattern_names: [dynamic]string
                        if _, ok_pattern := validate_data_pattern_names(target, &pattern_names, true); ok_pattern {
                            append(&loop_bound, ..pattern_names[:])
                        }
                        delete(pattern_names)
                    }
                }
                for &item in form.items[2:] {
                    collect_proc_literal_captures_from_form(e, &item, loop_bound[:], captures, uses)
                }
                delete(loop_bound)
                return
            }
        }
        if len(form.items) >= 4 && is_symbol(form.items[0], "match") {
            collect_proc_literal_captures_from_form(e, &form.items[1], bound_names, captures, uses)
            for i := 2; i+1 < len(form.items); i += 2 {
                names: [dynamic]string
                if _, ok_pattern := validate_match_pattern(form.items[i], &names); !ok_pattern {
                    delete(names)
                    continue
                }
                arm_bound: [dynamic]string
                for name in bound_names {
                    append(&arm_bound, name)
                }
                for name in names {
                    append(&arm_bound, name)
                }
                collect_proc_literal_captures_from_form(e, &form.items[i+1], arm_bound[:], captures, uses)
                delete(arm_bound)
                delete(names)
            }
            return
        }
        if len(form.items) > 1 && is_symbol(form.items[0], "let") {
            ends: [dynamic]int
            defer delete(ends)
            bindings, _, _ := parse_let_bindings(form.items[1], &ends)
            defer delete(bindings)
            names: [dynamic]string
            for name in bound_names {
                append(&names, name)
            }
            for binding, i in bindings {
                at := ends[i]-1
                if binding.deferred_delete || binding.err_deferred_delete { at -= 1 }
                if binding.is_result_binding { at -= 1 }
                if binding.defer_with_cleanup { at -= 2 }
                collect_proc_literal_captures_from_form(e, &form.items[1].items[at], names[:], captures, uses)
                binding_declared_names_append(binding, &names)
            }
            for &item in form.items[2:] {
                collect_proc_literal_captures_from_form(e, &item, names[:], captures, uses)
            }
            delete(names)
            return
        }
        for &item, i in form.items {
            start := len(uses^) if uses != nil else 0
            collect_proc_literal_captures_from_form(e, &item, bound_names, captures, uses)
            if uses == nil || i == 0 || len(uses^) != start+1 || !uses^[start].address { continue }
            if _, direct := native_cleanup_address(item); !direct { continue }
            head, call := form_head_symbol_text(form^)
            if !call { continue }
            mapped := map_name(head)
            defer delete(mapped)
            if !name_in_list(bound_names, mapped) {
                uses^[start].argument = call_argument(direct_arguments(e, form^), i-1)
            }
        }
    case .Vector, .Brace, .Set:
        for &item in form.items {
            collect_proc_literal_captures_from_form(e, &item, bound_names, captures, uses)
        }
    case:
    }
}

Captured_Callback_Kind :: enum {
    Value,
    Predicate,
    Keep,
}

captured_unary_callback_proc :: proc(e: ^Emitter, callback: CST_Form, helper_name: string, kind: Captured_Callback_Kind) -> (proc_text: string, capture_names: [dynamic]string, captured: bool, err: Compile_Error, ok: bool) {
    if callback.kind != .List || len(callback.items) == 0 || !is_symbol(callback.items[0], "fn") {
        return "", capture_names, false, Compile_Error{}, true
    }
    parsed, err_parse, ok_parse := parse_proc_literal_form(callback)
    if !ok_parse {
        return "", capture_names, false, err_parse, false
    }
    if len(parsed.params) != 1 {
        return "", capture_names, false, Compile_Error{message = fmt.tprintf("capturing %s callback currently expects exactly one parameter", helper_name), span = callback.span}, false
    }
    switch kind {
    case .Value:
        if parsed.returns.kind != .Single {
            return "", capture_names, false, Compile_Error{message = fmt.tprintf("capturing %s callback currently requires an explicit single return type", helper_name), span = callback.span}, false
        }
    case .Predicate:
        if parsed.returns.kind != .Single || parsed.returns.single_ty != "bool" {
            return "", capture_names, false, Compile_Error{message = fmt.tprintf("capturing %s callback currently requires an explicit bool return type", helper_name), span = callback.span}, false
        }
    case .Keep:
        if parsed.returns.kind != .Named || len(parsed.returns.named) != 2 || parsed.returns.named[1].ty != "bool" {
            return "", capture_names, false, Compile_Error{message = fmt.tprintf("capturing %s callback currently requires explicit named returns [value: T, ok: bool]", helper_name), span = callback.span}, false
        }
    }
    param_names := []string{parsed.params[0].name}
    captures := collect_proc_literal_captures(e, parsed.body[:], param_names)
    if len(captures) == 0 {
        return "", capture_names, false, Compile_Error{}, true
    }
    if err, valid := validate_callback_literal(e, parsed, callback.span); !valid {
        return "", capture_names, false, err, false
    }
    params: [dynamic]Param
    for capture in captures {
        append(&params, capture)
        append(&capture_names, capture.name)
    }
    append(&params, parsed.params[0])
    proc_text_value, err_proc, ok_proc := emit_proc_literal_text(e, params[:], parsed.returns, parsed.body[:], len(captures))
    if !ok_proc {
        return "", capture_names, false, err_proc, false
    }
    return proc_text_value, capture_names, true, Compile_Error{}, true
}

return_spec_text :: proc(returns: Return_Spec) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    switch returns.kind {
    case .None:
    case .Single:
        fmt.sbprintf(&builder, " -> %s", returns.single_ty)
    case .Named:
        strings.write_string(&builder, " -> (")
        for field, idx in returns.named {
            if idx > 0 {
                strings.write_string(&builder, ", ")
            }
            fmt.sbprintf(&builder, "%s: %s", field.name, field.ty)
        }
        strings.write_byte(&builder, ')')
    }
    return strings.clone(strings.to_string(builder))
}

proc_type_with_capture_params_text :: proc(capture_count: int, params: []Param, returns: Return_Spec) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "proc(")
    for idx in 0..<capture_count {
        if idx > 0 {
            strings.write_string(&builder, ", ")
        }
        fmt.sbprintf(&builder, "c%d: $C%d", idx+1, idx+1)
    }
    for param, idx in params {
        if capture_count > 0 || idx > 0 {
            strings.write_string(&builder, ", ")
        }
        fmt.sbprintf(&builder, "%s: %s", param.name, param.ty)
    }
    strings.write_byte(&builder, ')')
    ret := return_spec_text(returns)
    defer delete(ret)
    strings.write_string(&builder, ret)
    return strings.clone(strings.to_string(builder))
}

proc_type_insert_capture_params_text :: proc(proc_ty: string, capture_count: int, already_bound := false, offset := 0) -> (string, bool) {
    if !strings.has_prefix(proc_ty, "proc(") {
        return "", false
    }
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "proc(")
    for idx in 0..<capture_count {
        if idx > 0 {
            strings.write_string(&builder, ", ")
        }
        fmt.sbprintf(&builder, "c%d: %sC%d", offset+idx+1, "" if already_bound else "$", offset+idx+1)
    }
    rest := proc_ty[len("proc("):]
    if capture_count > 0 && len(rest) > 0 && rest[0] != ')' {
        strings.write_string(&builder, ", ")
    }
    strings.write_string(&builder, rest)
    return strings.clone(strings.to_string(builder)), true
}

captured_proc_literal_for_param :: proc(e: ^Emitter, callback: CST_Form, expected: string) -> (proc_text: string, capture_names: [dynamic]string, parsed: Proc_Literal, captured: bool, err: Compile_Error, ok: bool) {
    if callback.kind != .List || len(callback.items) == 0 || !is_symbol(callback.items[0], "fn") {
        return "", capture_names, parsed, false, Compile_Error{}, true
    }
    parsed_value, err_parse, ok_parse := parse_callback_literal_for_param(e, callback, expected)
    if !ok_parse {
        return "", capture_names, parsed, false, err_parse, false
    }
    parsed = parsed_value
    param_names: [dynamic]string
    for param in parsed.params {
        append(&param_names, param.name)
    }
    captures := collect_proc_literal_captures(e, parsed.body[:], param_names[:])
    if len(captures) == 0 {
        return "", capture_names, parsed, false, Compile_Error{}, true
    }

    if ownership_err, valid := validate_callback_literal(e, parsed, callback.span); !valid {
        return "", capture_names, parsed, false, ownership_err, false
    }
    params: [dynamic]Param
    for capture in captures {
        append(&params, capture)
        append(&capture_names, capture.name)
    }
    for param in parsed.params {
        append(&params, param)
    }
    proc_text_value, err_proc, ok_proc := emit_proc_literal_text(e, params[:], parsed.returns, parsed.body[:], len(captures))
    if !ok_proc {
        return "", capture_names, parsed, false, err_proc, false
    }
    return proc_text_value, capture_names, parsed, true, Compile_Error{}, true
}

type_text_is_proc :: proc(ty: string) -> bool {
    return strings.has_prefix(ty, "proc(")
}

worker_arg_callback_is_non_escaping :: proc(e: ^Emitter, worker_decl: ^Proc_Decl, worker_args: []CST_Form, callback_name: string, arg_idx, depth: int) -> bool {
    if worker_decl == nil || arg_idx < 0 || arg_idx >= len(worker_decl.params) || arg_idx >= len(worker_args) {
        return false
    }
    arg := worker_args[arg_idx]
    if arg.kind != .Symbol {
        return false
    }
    arg_name := map_name(arg.text)
    defer delete(arg_name)
    if arg_name != callback_name {
        return false
    }
    if !type_text_is_proc(worker_decl.params[arg_idx].ty) {
        return false
    }
    return proc_callback_param_non_escaping_depth(e, worker_decl, arg_idx, depth+1)
}

thread_launch_callback_arg_is_non_escaping :: proc(e: ^Emitter, form: CST_Form, callback_name: string, worker_index, args_start, arg_idx, depth: int) -> bool {
    if worker_index >= len(form.items) || args_start > len(form.items) {
        return false
    }
    worker_form := form.items[worker_index]
    if worker_form.kind != .Symbol {
        return false
    }
    _, worker_decl, ok_worker := resolve_proc_call_decl(e, worker_form.text)
    if !ok_worker {
        return false
    }
    return worker_arg_callback_is_non_escaping(e, worker_decl, form.items[args_start:], callback_name, arg_idx, depth)
}

transform_argument_index :: proc(form: CST_Form) -> int {
    if form.kind == .List { return transform_call_layout(form).transform }
    if form.kind == .Vector && len(form.items) >= 4 && form.items[len(form.items)-2].text == ":transform" {
        return len(form.items)-1
    }
    return -1
}

callback_symbol_escapes_form :: proc(e: ^Emitter, callback_name: string, form: CST_Form, depth: int, transform := false) -> bool {
    #partial switch form.kind {
    case .Symbol:
        return map_name(form.text) == callback_name
    case .List:
        if len(form.items) == 0 {
            return false
        }
        if form.items[0].kind == .Symbol {
            head := form.items[0].text
            head_name := map_name(head)
            // A real transform step invokes the callback synchronously.
            // Do not grant the same escape rule to arbitrary calls with
            // names such as map or filter outside a transform argument.
            if transform && len(form.items) == 2 && form.items[1].kind == .Symbol {
                if kind, step := transform_step_kind(head, e); step && unary_transform_callback(kind) { return false }
            }
            xf := transform_argument_index(form)
            if xf >= 0 || (transform && head == "comp") {
                for item, i in form.items[1:] {
                    if callback_symbol_escapes_form(e, callback_name, item, depth, transform || i+1 == xf) { return true }
                }
                return false
            }
            if head == "for" && len(form.items) >= 3 && form.items[1].kind == .Vector {
                binding := form.items[1].items
                if len(binding) >= 4 && binding[len(binding)-2].text == ":transform" {
                    for item, i in binding {
                        if callback_symbol_escapes_form(e, callback_name, item, depth, i == len(binding)-1) { return true }
                    }
                    for item in form.items[2:] {
                        if callback_symbol_escapes_form(e, callback_name, item, depth) { return true }
                    }
                    return false
                }
            }
            if head_name == callback_name {
                for arg in form.items[1:] {
                    if callback_symbol_escapes_form(e, callback_name, arg, depth) {
                        return true
                    }
                }
                return false
            }
            if head == "thread-start" && len(form.items) >= 3 {
                for item, idx in form.items[3:] {
                    if thread_launch_callback_arg_is_non_escaping(e, form, callback_name, 2, 3, idx, depth) {
                        continue
                    }
                    if callback_symbol_escapes_form(e, callback_name, item, depth) {
                        return true
                    }
                }
                return false
            }
            if head == "thread-detach" && len(form.items) >= 2 {
                for item, idx in form.items[2:] {
                    if thread_launch_callback_arg_is_non_escaping(e, form, callback_name, 1, 2, idx, depth) {
                        continue
                    }
                    if callback_symbol_escapes_form(e, callback_name, item, depth) {
                        return true
                    }
                }
                return false
            }
            when CORE_COLLECTIONS {
                // The concrete member is selected only when this generic
                // body is emitted. Its specialization checks the forwarded
                // callback again, including whether that member stores it.
                if op := operation_contract(e, head_name); op != nil && len(op.inputs) > 0 &&
                   len(form.items) == len(op.params)+1 && form.items[1].kind == .Symbol &&
                   map_name(form.items[1].text) == callback_name {
                    for arg in form.items[2:] {
                        if callback_symbol_escapes_form(e, callback_name, arg, depth) { return true }
                    }
                    return false
                }
            }
            when EXPERIMENTAL_EXTENSIONS {
                // A derived eager operation may select a different member
                // per input. Require every candidate to keep the callback local.
                if group, known := find_overload_decl(e, head_name); known && group.derived_overload != nil &&
                   len(group.overload_members) > 0 && lookup_local_binding(e, head_name) == nil {
                    for arg, idx in form.items[1:] {
                        if !callback_symbol_escapes_form(e, callback_name, arg, depth) { continue }
                        for member in group.overload_members {
                            decl, found := find_proc_decl(e, member)
                            if !found || !worker_arg_callback_is_non_escaping(e, decl, form.items[1:], callback_name, idx, depth) {
                                return true
                            }
                        }
                    }
                    return false
                }
            }
            if _, callee, ok_callee := resolve_proc_call_decl(e, head); ok_callee {
                for item, idx in form.items[1:] {
                    if worker_arg_callback_is_non_escaping(e, callee, form.items[1:], callback_name, idx, depth) {
                        continue
                    }
                    if callback_symbol_escapes_form(e, callback_name, item, depth) {
                        return true
                    }
                }
                return false
            }
        }
        for item in form.items {
            if callback_symbol_escapes_form(e, callback_name, item, depth) {
                return true
            }
        }
    case .Vector, .Brace, .Set:
        for item in form.items {
            if callback_symbol_escapes_form(e, callback_name, item, depth) {
                return true
            }
        }
    case:
    }
    return false
}

proc_callback_param_non_escaping_depth :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, callback_param_index: int, depth: int) -> bool {
    if depth > 8 {
        return false
    }
    if callback_param_index < 0 || callback_param_index >= len(proc_decl.params) {
        return false
    }
    callback_name := strings.trim_prefix(proc_decl.params[callback_param_index].name, "$")
    for form in proc_decl.body {
        if callback_symbol_escapes_form(e, callback_name, form, depth) {
            return false
        }
    }
    return true
}

proc_callback_param_non_escaping :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, callback_param_index: int) -> bool {
    return proc_callback_param_non_escaping_depth(e, proc_decl, callback_param_index, 0)
}

captured_specialization_name :: proc(proc_name: string, callback_param_index, capture_count: int) -> string {
    return fmt.tprintf("%s__kvist_capture_%d_%d", proc_name, callback_param_index, capture_count)
}

field_specialization_name :: proc(proc_name: string, callback_param_index: int, field: string) -> string {
    return fmt.tprintf("%s__kvist_field_%d_%s", proc_name, callback_param_index, field)
}

proc_specialization_name :: proc(spec: Captured_Proc_Specialization) -> string {
    name := spec.original_name
    for slot in spec.callbacks {
        if slot.field_selector != "" {
            name = field_specialization_name(name, slot.param_index, slot.field_selector)
        } else {
            name = captured_specialization_name(name, slot.param_index, slot.capture_count)
        }
    }
    if len(spec.forwarded_params) > 0 {
        name = fmt.tprintf("%s__kvist_forward", name)
        for slot in spec.forwarded_params { name = fmt.tprintf("%s_%d", name, slot) }
    }
    return name
}

mark_callback_specialization :: proc(e: ^Emitter, proc_name: string, slots: []Callback_Specialization, forwarded: []int = nil) {
    if e.captured_proc_specializations == nil { return }
    for spec in e.captured_proc_specializations^ {
        if spec.original_name == proc_name && slice.equal(spec.callbacks, slots) &&
           slice.equal(spec.forwarded_params, forwarded) { return }
    }
    owned := make([]Callback_Specialization, len(slots))
    copy(owned, slots)
    append(e.captured_proc_specializations, Captured_Proc_Specialization{
        original_name = proc_name, callbacks = owned, forwarded_params = forwarded,
    })
}

mark_captured_proc_specialization :: proc(e: ^Emitter, proc_name: string, callback_param_index, capture_count: int) {
    mark_callback_specialization(e, proc_name, []Callback_Specialization{{callback_param_index, capture_count, ""}})
}

emit_odin_operator_arg_texts :: proc(e: ^Emitter, form: CST_Form, start: int) -> (arg_texts: [dynamic]string, err: Compile_Error, ok: bool) {
    for arg in form.items[start:] {
        value, err_value, ok_value := emit_expr(e, arg)
        if !ok_value {
            return arg_texts, err_value, false
        }
        append(&arg_texts, value)
    }
    return arg_texts, {}, true
}

emit_odin_infix_expr :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    if len(form.items) < 4 || form.items[1].kind != .String {
        return "", Compile_Error{message = "odin-infix expects an operator string and at least two arguments", span = form.span}, false
    }
    if decl := optional_value_reader(e, form); decl != nil {
        if err := optional_value_error(e, form, decl); err.message != "" { return "", err, false }
    } else if ty := optional_static_text_type(e, form); ty != "" {
        if err := optional_static_text_error(e, form, ty); err.message != "" { return "", err, false }
    }
    op := unquote_string(form.items[1].text)
    defer delete(op)
    arg_texts, err_args, ok_args := emit_odin_operator_arg_texts(e, form, 2)
    if !ok_args {
        return "", err_args, false
    }
    defer delete(arg_texts)

    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    for arg_text, idx in arg_texts {
        if idx > 0 {
            fmt.sbprintf(&builder, " %s ", op)
        }
        fmt.sbprintf(&builder, "(%s)", arg_text)
    }
    return strings.clone(strings.to_string(builder)), {}, true
}

emit_odin_prefix_expr :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    if len(form.items) != 3 || form.items[1].kind != .String {
        return "", Compile_Error{message = "odin-prefix expects an operator string and one argument", span = form.span}, false
    }
    op := unquote_string(form.items[1].text)
    defer delete(op)
    value, err_value, ok_value := emit_expr(e, form.items[2])
    if !ok_value {
        return "", err_value, false
    }
    return fmt.tprintf("%s(%s)", op, value), {}, true
}

emit_odin_call_expr :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    if len(form.items) < 2 || form.items[1].kind != .String {
        return "", Compile_Error{message = "odin-call expects a callee string and optional arguments", span = form.span}, false
    }
    callee := unquote_string(form.items[1].text)
    defer delete(callee)
    if callee == "len" && len(form.items) == 3 {
        ty, known := obvious_form_type(e, form.items[2])
        if known && ty == "Data" {
            value, err_value, ok_value := emit_expr(e, form.items[2])
            if !ok_value {
                return "", err_value, false
            }
            mark_data_type(e)
            return emit_call_text("kvist_data_count", []string{value}), Compile_Error{}, true
        }
        when CORE_COLLECTIONS {
            if known && !type_text_is_string(ty) && !type_text_is_map(ty) && collection_shape(e, ty) == .Unknown {
                ensure_emitter_indexes(e)
                if member := installed_core_member(e, e.core_counted, ty); member != nil {
                    value, err, ok := emit_expr(e, form.items[2])
                    if !ok { return "", err, false }
                    if e.call_inspection != nil { inspect_call_use(e, form.span, "implementation", member.name, "Counted") }
                    return emit_call_text(member.name, []string{value}), {}, true
                }
            }
        }
    }
    arg_texts, err_args, ok_args := emit_odin_operator_arg_texts(e, form, 2)
    if !ok_args {
        return "", err_args, false
    }
    defer delete(arg_texts)
    return emit_call_text(callee, arg_texts[:]), {}, true
}

emit_operator_operand :: proc(
    e: ^Emitter,
    form: CST_Form,
    expected_type := "",
) -> (string, Compile_Error, bool) {
    if expected_type != "" {
        return emit_expr_for_expected_type(e, form, expected_type)
    }
    return emit_expr(e, form)
}

operator_context_type :: proc(
    e: ^Emitter,
    form: CST_Form,
    expected_type := "",
) -> string {
    // The enclosing result type is authoritative for these same-type
    // operators. Passing it through without enumerating concrete numeric
    // names also supports aliases, distinct types, and generic parameters;
    // Odin remains responsible for rejecting types that do not implement the
    // operator.
    if expected_type != "" {
        return expected_type
    }
    if inferred_type, inferred := obvious_form_type(e, form); inferred {
        return inferred_type
    }
    return ""
}

emit_operator_expr :: proc(
    e: ^Emitter,
    form: CST_Form,
    expected_type := "",
) -> (string, Compile_Error, bool) {
    head := form.items[0]
    if head.kind != .Symbol {
        return "", {}, false
    }

    op := head.text
    if canonical_op, _, _, ok := resolve_kvist_head(e, op); ok {
        op = canonical_op
    }
    if op == "not" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = "not expects one argument", span = form.span}, false
        }
        value, err_value, ok_value :=
            emit_condition_expr(e, form.items[1])
        if !ok_value {
            return "", err_value, false
        }
        return fmt.tprintf("!(%s)", value), {}, true
    }

    if op == "and" || op == "or" {
        if len(form.items) < 3 {
            return "", Compile_Error{message = fmt.tprintf("%s expects at least two arguments", op), span = form.span}, false
        }
        joiner := " && "
        if op == "or" {
            joiner = " || "
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        for arg, idx in form.items[1:] {
            if idx > 0 {
                strings.write_string(&builder, joiner)
            }
            value, err_value, ok_value :=
                emit_condition_expr(e, arg)
            if !ok_value {
                return "", err_value, false
            }
            fmt.sbprintf(&builder, "(%s)", value)
        }
        return strings.clone(strings.to_string(builder)), {}, true
    }

    if op == "+" || op == "*" || op == "/" || op == "%" {
        if len(form.items) < 3 {
            return "", Compile_Error{message = fmt.tprintf("%s expects at least two arguments", op), span = form.span}, false
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        operand_type :=
            operator_context_type(e, form, expected_type)
        for arg, idx in form.items[1:] {
            if idx > 0 {
                fmt.sbprintf(&builder, " %s ", op)
            }
            value, err_value, ok_value :=
                emit_operator_operand(e, arg, operand_type)
            if !ok_value {
                return "", err_value, false
            }
            fmt.sbprintf(&builder, "(%s)", value)
        }
        return strings.clone(strings.to_string(builder)), {}, true
    }

    if op == "min" || op == "max" {
        if len(form.items) < 3 {
            return "", Compile_Error{message = fmt.tprintf("%s expects at least two arguments", op), span = form.span}, false
        }
        operand_type :=
            operator_context_type(e, form, expected_type)
        result, err_result, ok_result :=
            emit_operator_operand(e, form.items[1], operand_type)
        if !ok_result {
            return "", err_result, false
        }
        for arg in form.items[2:] {
            value, err_value, ok_value :=
                emit_operator_operand(e, arg, operand_type)
            if !ok_value {
                return "", err_value, false
            }
            result = fmt.tprintf("%s(%s, %s)", op, result, value)
        }
        return result, {}, true
    }

    if op == "-" {
        operand_type :=
            operator_context_type(e, form, expected_type)
        if len(form.items) == 2 {
            value, err_value, ok_value :=
                emit_operator_operand(e, form.items[1], operand_type)
            if !ok_value {
                return "", err_value, false
            }
            return fmt.tprintf("-(%s)", value), {}, true
        }
        if len(form.items) >= 3 {
            builder := strings.builder_make()
            defer strings.builder_destroy(&builder)
            for arg, idx in form.items[1:] {
                if idx > 0 {
                    strings.write_string(&builder, " - ")
                }
                value, err_value, ok_value :=
                    emit_operator_operand(e, arg, operand_type)
                if !ok_value {
                    return "", err_value, false
                }
                fmt.sbprintf(&builder, "(%s)", value)
            }
            return strings.clone(strings.to_string(builder)), {}, true
        }
        return "", Compile_Error{message = "- expects at least one argument", span = form.span}, false
    }

    if op == "=" || op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" {
        return emit_nary_comparison_expr(e, op, form.items[1:], form.span)
    }

    if op == "in?" || op == "in" || op == "core/in" {
        return "", Compile_Error{message = "`in` has been removed; use `contains?`", span = form.items[0].span}, false
    }

    if op == "not-in?" || op == "not-in" || op == "core/not-in" {
        return "", Compile_Error{message = "`not-in` has been removed; use `(not (contains? collection value))`", span = form.items[0].span}, false
    }

    if op == "odin-contains" {
        if len(form.items) != 3 {
            return "", Compile_Error{message = "odin-contains expects collection and key", span = form.span}, false
        }
        collection, err_collection, ok_collection := emit_expr(e, form.items[1])
        if !ok_collection {
            return "", err_collection, false
        }
        key, err_key, ok_key := emit_expr(e, form.items[2])
        if !ok_key {
            return "", err_key, false
        }
        if ty, ok := obvious_form_type(e, form.items[1]); ok {
            if ty == "Data" {
                data_key, err_data_key, ok_data_key :=
                    emit_call_arg_for_expected_type(e, form.items[2], "Data")
                if !ok_data_key {
                    return "", err_data_key, false
                }
                return emit_call_text("kvist_data_contains", []string{collection, data_key}), {}, true
            }
            if ty == "string" {
                key_ty, ok_key_ty := obvious_form_type(e, form.items[2])
                if ok_key_ty && key_ty == "string" {
                    mark_core_strings(e)
                    return emit_call_text("strings.contains", []string{collection, key}), {}, true
                }
                return "", Compile_Error{message = "contains? on strings expects a string needle", span = form.items[2].span}, false
            }
            if strings.has_prefix(ty, "map[") {
                return fmt.tprintf("(%s) in (%s)", key, collection), {}, true
            }
            if type_text_is_pointer_to_map(ty) {
                return fmt.tprintf("(%s) in (%s)", key, deref_expr_text(collection)), {}, true
            }
            if strings.has_prefix(ty, "[]") || strings.has_prefix(ty, "[dynamic]") || (len(ty) > 1 && ty[0] == '[') {
                mark_core_contains_value(e)
                return emit_call_text("kvist_contains_value", []string{fmt.tprintf("(%s)[:]", collection), key}), {}, true
            }
        }
        return fmt.tprintf("(%s) in (%s)", key, collection), {}, true
    }

    return "", {}, false
}

find_union_decl :: proc(e: ^Emitter, name: string) -> (^Union_Decl, bool) {
    for i := len(e.local_unions) - 1; i >= 0; i -= 1 {
        if e.local_unions[i].name == name {
            return &e.local_unions[i], true
        }
    }
    ensure_emitter_indexes(e)
    if idx, found := e.union_indices[name]; found {
        return &e.unions[idx], true
    }
    return nil, false
}

find_struct_decl :: proc(e: ^Emitter, name: string) -> (^Struct_Decl, bool) {
    for i := len(e.local_structs) - 1; i >= 0; i -= 1 {
        if e.local_structs[i].name == name {
            return &e.local_structs[i], true
        }
    }
    ensure_emitter_indexes(e)
    if idx, found := e.struct_indices[name]; found {
        return &e.structs[idx], true
    }
    // A plain alias can re-export a Kvist struct across packages. Follow
    // only declared aliases and stop at distinct or parameterized types.
    if idx, found := e.const_indices[name]; found && e.decls[idx].const_decl.is_type_alias {
        if _, local := lookup_local_type(e, name); local { return nil, false }
        target := resolved_zero_type_text(e, name, preserve_distinct = true)
        if base, known := e.struct_indices[target]; known {
            return &e.structs[base], true
        }
    }
    return nil, false
}

find_enum_decl :: proc(e: ^Emitter, name: string) -> (^Enum_Decl, bool) {
    ensure_emitter_indexes(e)
    if idx, found := e.enum_indices[name]; found {
        return &e.decls[idx].enum_decl, true
    }
    return nil, false
}

enum_type_exists :: proc(e: ^Emitter, name: string) -> bool {
    ensure_emitter_indexes(e)
    if _, found := e.enum_indices[name]; found {
        return true
    }
    if imported_odin_enum_type_exists(e, name) {
        return true
    }
    return false
}

find_struct_field :: proc(struct_decl: ^Struct_Decl, name: string) -> (^Struct_Field, bool) {
    for i in 0..<len(struct_decl.fields) {
        if struct_decl.fields[i].name == name {
            return &struct_decl.fields[i], true
        }
    }
    return nil, false
}

find_field_in_slice :: proc(fields: []Struct_Field, name: string) -> (^Struct_Field, bool) {
    for i in 0..<len(fields) {
        if fields[i].name == name {
            return &fields[i], true
        }
    }
    return nil, false
}

quoted_symbol_name :: proc(form: CST_Form) -> (string, bool) {
    if form.kind == .Symbol && len(form.text) >= 2 && form.text[0] == '\'' {
        return map_name(form.text[1:]), true
    }
    if form.kind == .List &&
       len(form.items) == 2 &&
       form.items[0].kind == .Symbol &&
       form.items[0].text == "quote" &&
       form.items[1].kind == .Symbol {
        return map_name(form.items[1].text), true
    }
    return "", false
}

find_decl_doc_text :: proc(e: ^Emitter, name: string) -> (string, bool) {
    ensure_emitter_indexes(e)
    lookup_name := name
    qualified_name := ""
    separator := strings.index(name, ".")
    if separator > 0 && separator < len(name)-1 {
        alias := name[:separator]
        suffix := name[separator+1:]
        if pkg, found := e.kvist_import_packages[alias]; found {
            qualified_name = fmt.tprintf("%s__%s", pkg, suffix)
            lookup_name = qualified_name
        }
    }
    defer delete(qualified_name)
    if idx, found := e.decl_indices[lookup_name]; found {
        decl := e.decls[idx]
        if len(decl.doc_lines) == 0 {
            return "", true
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        for line, i in decl.doc_lines {
            if i > 0 {
                strings.write_byte(&builder, '\n')
            }
            strings.write_string(&builder, symbols_clean_doc_line(line))
        }
        return strings.clone(strings.to_string(builder)), true
    }
    return language_symbol_doc_text(name)
}

emit_struct_fields_literal :: proc(struct_decl: ^Struct_Decl) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "[]string{")
    for field, i in struct_decl.fields {
        if i > 0 {
            strings.write_string(&builder, ", ")
        }
        display_name := field.name
        if len(field.source_name) > 0 {
            display_name = field.source_name
        }
        strings.write_string(&builder, fmt.tprintf("%q", display_name))
    }
    strings.write_string(&builder, "}")
    return strings.clone(strings.to_string(builder))
}

surface_type_text :: proc(ty: string) -> string {
    switch ty {
    case "bool":
        return "bool"
    case "int":
        return "int"
    case "f64":
        return "float"
    case "string":
        return "string"
    case "rune":
        return "char"
    }

    if strings.has_prefix(ty, "[dynamic]") {
        elem := ty[len("[dynamic]"):]
        return fmt.tprintf("[dynamic]%s", surface_type_text(elem))
    }

    if strings.has_prefix(ty, "#soa[") {
        closing := strings.index(ty, "]")
        if closing > len("#soa[") {
            length := ty[len("#soa["):closing]
            elem := ty[closing+1:]
            return fmt.tprintf("#soa[%s]%s", length, surface_type_text(elem))
        }
    }

    if strings.has_prefix(ty, "#simd[") {
        closing := strings.index(ty, "]")
        if closing > len("#simd[") {
            length := ty[len("#simd["):closing]
            elem := ty[closing+1:]
            return fmt.tprintf("#simd[%s]%s", length, surface_type_text(elem))
        }
    }

    if strings.has_prefix(ty, "[]") {
        elem := ty[2:]
        return fmt.tprintf("[]%s", surface_type_text(elem))
    }

    if strings.has_prefix(ty, "map[") && strings.has_suffix(ty, "]struct{}") {
        return ty
    }

    if strings.has_prefix(ty, "bit_set[") {
        closing := strings.index(ty, "]")
        if closing > len("bit_set[") && closing == len(ty)-1 {
            return normalize_bit_set_text(ty[len("bit_set["):closing])
        }
    }

    if strings.has_prefix(ty, "matrix[") {
        closing := strings.index(ty, "]")
        if closing > len("matrix[") {
            dims := normalize_matrix_dims_text(ty[len("matrix["):closing])
            defer delete(dims)
            elem := ty[closing+1:]
            return fmt.tprintf("matrix[%s]%s", dims, surface_type_text(elem))
        }
    }

    if len(ty) > 2 && ty[0] == '[' {
        closing := strings.index(ty, "]")
        if closing > 1 {
            length := ty[1:closing]
            elem := ty[closing+1:]
            return fmt.tprintf("[%s]%s", length, surface_type_text(elem))
        }
    }

    return ty
}

emit_struct_types_literal :: proc(struct_decl: ^Struct_Decl) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "map[string]string{")
    for field, i in struct_decl.fields {
        if i > 0 {
            strings.write_string(&builder, ", ")
        }
        display_name := field.name
        if len(field.source_name) > 0 {
            display_name = field.source_name
        }
        strings.write_string(&builder, fmt.tprintf("%q = %q", display_name, surface_type_text(field.ty)))
    }
    strings.write_string(&builder, "}")
    return strings.clone(strings.to_string(builder))
}

literal_matches_struct_field_type :: proc(e: ^Emitter, ty: string, value: CST_Form) -> bool {
    switch ty {
    case "string":
        if value.kind == .String || value.kind == .Regex {
            return true
        }
        return value.kind != .Number && value.kind != .Bool
    case "int":
        if value.kind == .Number {
            return number_literal_type(value.text) == "int"
        }
        return value.kind != .String && value.kind != .Regex && value.kind != .Bool
    case "f64":
        if value.kind == .Number {
            return true
        }
        return value.kind != .String && value.kind != .Regex && value.kind != .Bool
    case "bool":
        if value.kind == .Bool {
            return true
        }
        return value.kind != .String && value.kind != .Regex && value.kind != .Number
    case "keyword":
        if value.kind == .Keyword {
            return true
        }
        return value.kind != .String && value.kind != .Regex && value.kind != .Number && value.kind != .Bool
    }

    nested_struct, ok_nested := find_struct_decl(e, ty)
    if ok_nested && value.kind == .List && len(value.items) >= 1 && value.items[0].kind == .Symbol && map_name(value.items[0].text) == nested_struct.name {
        return true
    }

    return true
}

is_numeric_scalar_type :: proc(text: string) -> bool {
    switch text {
    case "int", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "uintptr", "f32", "f64":
        return true
    case:
        return false
    }
}

emit_union_named_constructor :: proc(e: ^Emitter, union_decl: ^Union_Decl, args: []CST_Form, span: Span) -> (string, Compile_Error, bool) {
    if len(args) != 2 {
        return "", Compile_Error{message = "named union construction expects exactly one :variant value pair", span = span}, false
    }

    key := args[0]
    value := args[1]
    variant_name, ok_key := brace_key_name(key)
    if !ok_key {
        return "", Compile_Error{message = "union construction expects a prefix keyword variant such as :value", span = key.span}, false
    }

    found := false
    variant_ty := ""
    for variant in union_decl.variants {
        if variant.name == variant_name {
            found = true
            variant_ty = variant.ty
            break
        }
    }
    if !found {
        return "", Compile_Error{message = "unknown union variant", span = key.span}, false
    }

    value_text, err_value, ok_value := emit_expr_for_expected_type(e, value, variant_ty)
    if !ok_value {
        return "", err_value, false
    }
    if value.kind == .Number && is_numeric_scalar_type(variant_ty) {
        value_text = fmt.tprintf("%s(%s)", variant_ty, value_text)
    }
    return fmt.tprintf("%s(%s)", union_decl.name, value_text), {}, true
}

emit_union_positional_constructor :: proc(e: ^Emitter, union_decl: ^Union_Decl, value: CST_Form) -> (string, Compile_Error, bool) {
    matching_type := ""
    matches := 0
    for variant in union_decl.variants {
        if literal_matches_struct_field_type(e, variant.ty, value) {
            matching_type = variant.ty
            matches += 1
        }
    }
    value_text := ""
    err_value: Compile_Error
    ok_value := false
    if matches == 1 {
        value_text, err_value, ok_value = emit_expr_for_expected_type(e, value, matching_type)
    } else {
        value_text, err_value, ok_value = emit_expr(e, value)
    }
    if !ok_value {
        return "", err_value, false
    }
    return fmt.tprintf("%s(%s)", union_decl.name, value_text), {}, true
}

emit_directive_expr :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    if len(form.items) < 2 || form.items[0].kind != .Symbol || len(form.items[0].text) == 0 || form.items[0].text[0] != '#' {
        return "", Compile_Error{message = "invalid directive expression", span = form.span}, false
    }

    if form.items[0].text == "#caller_expression" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = "#caller_expression expects exactly one expression", span = form.span}, false
        }
        target_text, err_target, ok_target := emit_expr(e, form.items[1])
        if !ok_target {
            return "", err_target, false
        }
        return fmt.tprintf("#caller_expression(%s)", target_text), {}, true
    }

    target := form.items[1]
    if len(form.items) > 2 {
        call_items: [dynamic]CST_Form
        for item in form.items[1:] {
            append(&call_items, item)
        }
        target = CST_Form{
            kind  = .List,
            items = call_items,
            span  = form.span,
        }
    }

    target_text, err_target, ok_target := emit_expr(e, target)
    if !ok_target {
        return "", err_target, false
    }
    return fmt.tprintf("%s %s", form.items[0].text, target_text), {}, true
}

is_call_directive_symbol :: proc(form: CST_Form) -> bool {
    return form.kind == .Symbol &&
           len(form.text) > 0 &&
           form.text[0] == '#' &&
           !strings.has_prefix(form.text, "#soa[") &&
           !strings.has_prefix(form.text, "#simd[")
}

captured_callback_arg_context :: proc(e: ^Emitter, arg: CST_Form, expected: string) -> (proc_text: string, capture_names: [dynamic]string, field_selector: string, specialized: bool, err: Compile_Error, ok: bool) {
    if field, ok_field := field_from_selector(arg); ok_field {
        return "", capture_names, field, true, Compile_Error{}, true
    }

    if arg.kind == .Symbol {
        name := map_name(arg.text)
        if ctx, ok_context := lookup_callback_context(e, name); ok_context {
            if ctx.field_selector != "" {
                return name, capture_names, ctx.field_selector, true, Compile_Error{}, true
            }
            for capture_name in ctx.capture_names {
                append(&capture_names, capture_name)
            }
            return name, capture_names, "", true, Compile_Error{}, true
        }
        return "", capture_names, "", false, Compile_Error{}, true
    }

    proc_text_value, capture_names_value, _, captured_value, err_value, ok_value := captured_proc_literal_for_param(e, arg, expected)
    return proc_text_value, capture_names_value, "", captured_value, err_value, ok_value
}

field_selector_typeid_bindings :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form, callback_index: int, field_selector: string) -> (bindings: [dynamic]Param, err: Compile_Error, ok: bool) {
    callback_ty := proc_decl.params[callback_index].ty
    generic_params := generic_type_params_in_text(callback_ty)
    if len(generic_params) == 0 {
        return bindings, Compile_Error{}, true
    }
    return_generic_params := proc_type_return_generic_params(callback_ty)
    input_generic_params := proc_type_param_generic_params(callback_ty)
    when CORE_COLLECTIONS {
        // An opaque collection need not expose its callback's fields.
        // Generic slice helpers can still use type_of on the element below.
        if callback_index == 0 && len(input_generic_params) == 0 && proc_decl.operation_member {
            selector := CST_Form{kind = .Symbol, text = fmt.tprintf(".%s", field_selector), span = args[0].span}
            mapping, err := mapping_callback_for_type(e, proc_decl, selector, "")
            if err.message != "" { return bindings, err, false }
            if mapping.field {
                for param in return_generic_params {
                    append(&bindings, Param{name = param, ty = mapping.output})
                }
                return bindings, {}, true
            }
        }
    }

    source_arg_idx := -1
    for param, idx in proc_decl.params {
        if idx == callback_index || type_text_is_proc(param.ty) {
            continue
        }
        if len(input_generic_params) > 0 {
            matches_input_generic := false
            for generic_param in input_generic_params {
                if type_text_mentions_generic_param(param.ty, generic_param) {
                    matches_input_generic = true
                    break
                }
            }
            if !matches_input_generic {
                continue
            }
        }
        source_arg_idx = idx
        break
    }
    if source_arg_idx < 0 {
        for param, idx in proc_decl.params {
            if idx == callback_index || type_text_is_proc(param.ty) {
                continue
            }
            source_arg_idx = idx
            break
        }
    }
    if source_arg_idx < 0 || source_arg_idx >= len(args) {
        return bindings, Compile_Error{message = "field-selector callback specialization could not infer generic return type"}, false
    }

    source_text, err_source, ok_source := emit_expr(e, args[source_arg_idx])
    if !ok_source {
        return bindings, err_source, false
    }

    source_param_ty := proc_decl.params[source_arg_idx].ty
    source_is_slice := strings.has_prefix(source_param_ty, "[]") || strings.has_prefix(source_param_ty, "[dynamic]")
    source_is_ptr_slice := strings.has_prefix(source_param_ty, "^[]") || strings.has_prefix(source_param_ty, "^[dynamic]")
    source_item_text := source_text
    if source_is_ptr_slice {
        source_item_text = deref_expr_text(source_text)
    }

    type_expr := ""
    if source_is_slice || source_is_ptr_slice {
        type_expr = fmt.tprintf("type_of((%s)[0].%s)", source_item_text, field_selector)
    } else {
        type_expr = fmt.tprintf("type_of((%s).%s)", source_text, field_selector)
    }
    item_type_expr := ""
    if source_is_slice || source_is_ptr_slice {
        item_type_expr = fmt.tprintf("type_of((%s)[0])", source_item_text)
    } else {
        item_type_expr = fmt.tprintf("type_of(%s)", source_text)
    }

    for generic_param in generic_params {
        if generic_param_in_slice(return_generic_params[:], generic_param) {
            append(&bindings, Param{name = generic_param, ty = type_expr})
        } else {
            append(&bindings, Param{name = generic_param, ty = item_type_expr})
        }
    }
    return bindings, Compile_Error{}, true
}

append_unique_typeid_binding :: proc(bindings: ^[dynamic]Param, binding: Param) {
    for existing in bindings^ {
        if existing.name == binding.name {
            return
        }
    }
    append(bindings, binding)
}

emit_specialized_proc_call_if_needed :: proc(
    e: ^Emitter, call_name: string, proc_decl: ^Proc_Decl, paths: []Collection_Contract,
    args: []CST_Form, span: Span, collection_call: bool, emitted_name: ^string,
) -> (text: string, handled: bool, err: Compile_Error, ok: bool) {
    slots: [dynamic]Callback_Specialization
    Callback_Value :: struct { expression: string, captures: [dynamic]string }
    values: [dynamic]Callback_Value
    defer delete(slots)
    defer delete(values)
    defer for value in values { delete(value.captures) }
    for arg, idx in args {
        if idx >= len(proc_decl.params) || !type_text_is_proc(proc_decl.params[idx].ty) { continue }
        expected := proc_decl.params[idx].ty
        when EXPERIMENTAL_EXTENSIONS {
            if arg.captured_constant && strings.contains(expected, "$") {
                concrete, _, known := proc_decl_specialized_signature_for_args(e, proc_decl, args)
                defer delete(concrete)
                if known { expected = concrete[idx].ty }
            }
        }
        expression, captures, field, specialized, issue, valid := captured_callback_arg_context(e, arg, expected)
        if !valid { return "", true, issue, false }
        if !specialized { continue }
        append(&slots, Callback_Specialization{idx, len(captures), field})
        append(&values, Callback_Value{expression, captures})
    }
    if len(slots) == 0 { return "", false, {}, true }
    if len(args) != len(proc_decl.params) {
        return "", true, Compile_Error{message = "callback specialization currently requires explicit positional arguments", span = span}, false
    }
    typeids: [dynamic]Param
    defer delete(typeids)
    for slot in slots {
        i := slot.param_index
        if !proc_callback_param_non_escaping(e, proc_decl, i) {
            kind := "field-selector" if slot.field_selector != "" else "captured"
            display := call_name
            when EXPERIMENTAL_EXTENSIONS {
                if e.captured_proc_specializations != nil {
                    for spec in e.captured_proc_specializations^ {
                        if spec.managed_decl == proc_decl { display = spec.original_name; break }
                    }
                }
            }
            return "", true, {message = fmt.tprintf("%s callback cannot be passed to %s because callback parameter %s may escape", kind, display, proc_decl.params[i].name), span = args[i].span}, false
        }
        if slot.field_selector != "" {
            bindings, issue, valid := field_selector_typeid_bindings(e, proc_decl, args, i, slot.field_selector)
            defer delete(bindings)
            if !valid { return "", true, issue, false }
            for binding in bindings { append_unique_typeid_binding(&typeids, binding) }
        }
    }
    tags, forwarded := static_callback_arguments(e, proc_decl, args)
    mark_callback_specialization(e, proc_decl.name, slots[:], forwarded[:])
    specialized_name := proc_specialization_name({
        original_name = proc_decl.name, callbacks = slots[:], forwarded_params = forwarded[:],
    })
    arg_texts: [dynamic]string
    defer delete(arg_texts)
    append(&arg_texts, ..tags[:])
    for binding in typeids { append(&arg_texts, binding.ty) }
    next := 0
    for arg, idx in args {
        if next < len(slots) && slots[next].param_index == idx {
            value := values[next]
            slot := slots[next]
            next += 1
            if slot.field_selector != "" { continue }
            if len(paths) > 0 && decl_head_name(arg) == "fn" {
                value.expression = projection_callback_text(e, paths, idx, arg, value.expression, value.captures[:])
            }
            captures_first := static_proc_param(proc_decl.params[idx])
            if !captures_first { append(&arg_texts, value.expression) }
            append(&arg_texts, ..value.captures[:])
            if captures_first { append(&arg_texts, value.expression) }
            continue
        }
        // A mapping can resolve a parameter to Data only after the
        // enclosing expression has looked for owned temporaries. Use the
        // same cleanup and transfer rules as an ordinary positional call.
        param := proc_decl.params[idx]
        arg_text: string
        err_arg: Compile_Error
        ok_arg: bool
        if type_text_is_managed_value(e, param.ty) {
            contract := procedure_ownership_contract(proc_decl, e)
            defer procedure_ownership_contract_delete(&contract)
            ownership := param.ownership
            if procedure_ownership_contract_consumes(&contract, idx) { ownership = .Owned }
            arg_text, err_arg, ok_arg = emit_call_arg_for_expected_type(e, arg, param.ty, ownership)
        } else {
            arg_text, err_arg, ok_arg = emit_expr(e, arg)
        }
        if !ok_arg {
            return "", true, err_arg, false
        }
        when CORE_COLLECTIONS {
            if len(paths) > 0 {
                arg_text = projection_callback_text(e, paths, idx, arg, arg_text)
            }
            // Managed specialization replaces call_name with a generated
            // procedure. The original operation still expects a slice.
            if idx == len(args)-1 && collection_call {
                arg_text = mapping_slice_argument(e, proc_decl, arg, arg_text, true, idx)
            }
        }
        append(&arg_texts, arg_text)
    }
    if emitted_name != nil { emitted_name^ = specialized_name }
    return emit_call_text(specialized_name, arg_texts[:]), true, Compile_Error{}, true
}
