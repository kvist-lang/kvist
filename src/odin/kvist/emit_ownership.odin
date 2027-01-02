package kvist

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

binding_value_is_let :: proc(binding: Binding) -> bool {
    return !binding.is_destructure &&
        !binding.is_result_binding &&
        binding.name != "" &&
        binding.value.kind == .List &&
        len(binding.value.items) > 0 &&
        binding.value.items[0].kind == .Symbol &&
        binding.value.items[0].text == "let"
}

// Keep inner owners in a real lexical scope. Plain results can leave by
// value. A Data result first acquires its own reference through a typed
// binding, even when the tail borrows a value from the outer scope.
emit_scoped_let_initializer :: proc(e: ^Emitter, binding: Binding, returns: Return_Spec, ty: string) -> (Compile_Error, bool) {
    form := binding.value
    if len(form.items) < 3 {
        return Compile_Error{message = "let expects bindings and body", span = form.span}, false
    }
    if ty == "Data" { mark_data_type(e) }
    dest := thread_temp_name(e)
    emit_line_mapped(e, fmt.tprintf("%s: %s", dest, ty), form.span)
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    bind_local_type(e, dest, ty, mutable = true)
    tail := form.items[len(form.items)-1]
    span := tail.span
    block := make_list_form(form.items[:], form.span)
    if type_text_is_dynamic_array(ty) && (form_is_owned_constructor_result(tail, e) || form_is_owned_allocation_result(tail, e)) {
        // Store the new array directly. Only the outer binding owns it.
        block.items[len(block.items)-1] = make_list_form({make_symbol_form("set!", span), make_symbol_form(dest, span), tail}, span)
    } else {
        temp := thread_temp_name(e)
        local := make_vector_form({make_symbol_form(fmt.tprintf("%s:", temp), span), make_symbol_form(ty, span), tail}, span)
        transfer := make_list_form({make_symbol_form("set!", span), make_symbol_form(dest, span), make_symbol_form(temp, span)}, span)
        block.items[len(block.items)-1] = make_list_form({make_symbol_form("let", span), local, transfer}, span)
    }
    if err, ok := emit_stmt(e, block, false, returns); !ok { return err, false }
    emit_binding_assignment(e, binding, dest)
    return {}, true
}

// A sibling cannot see this initializer's locals. Use a real block when
// its result can cross the boundary. A fresh array owns its buffer, but
// its elements may still point into a local or borrow an inner owner.
let_initializer_can_scope :: proc(e: ^Emitter, form: CST_Form, bindings: []Binding, ty: string) -> bool {
    if type_text_is_plain_value(e, ty) { return true }
    elem, array := dynamic_array_element_type(ty)
    if !array || !block_tail_allocates(e, form) { return false }
    if type_text_is_plain_value(e, elem) { return true }
    if elem != "string" && !standard_protocol_record(e, elem, .Scalar_Input) { return false }
    // Text fields may be forwarded from the caller. Keep the existing
    // lifetime for fixed storage, unknown locals, and allocated text.
    if expression_has_address(form) || storage_has_opaque_code(form.items[:]) { return false }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for inner in bindings {
        if inner.deferred_delete || inner.defer_with_cleanup || inner.err_deferred_delete ||
           binding_value_is_let(inner) || binding_value_produces_owned_value(inner, e) { return false }
        local, known := obvious_binding_type(e, inner)
        if !known || !(type_text_is_plain_value_scalar(local) || standard_protocol_record(e, local, .Scalar_Input) ||
                       inner.value.kind == .String) { return false }
        bind_obvious_binding_types(e, inner)
    }
    return true
}

emit_let_value_binding_assignment :: proc(e: ^Emitter, binding: Binding, returns: Return_Spec = {}) -> (Compile_Error, bool) {
    let_form := binding.value
    if len(let_form.items) < 3 {
        return Compile_Error{message = "let expects bindings and body", span = let_form.span}, false
    }
    inner_bindings, err_bind, ok_bind := parse_let_bindings(let_form.items[1])
    if !ok_bind {
        return err_bind, false
    }
    defer delete(inner_bindings)
    if ty, known := obvious_binding_type(e, binding); known &&
       let_initializer_can_scope(e, let_form, inner_bindings[:], ty) {
        return emit_scoped_let_initializer(e, binding, returns, ty)
    }
    err_tail, bad_tail := let_errdefer_tail_error(inner_bindings[:], false)
    if bad_tail {
        return err_tail, false
    }
    body := let_form.items[2:]
    if len(body) == 0 {
        return Compile_Error{message = "let expects bindings and body", span = let_form.span}, false
    }

    for inner, i in inner_bindings {
        if err, ok := validate_slice_binding(e, inner, inner_bindings[i+1:], body); !ok { return err, false }
        if err, ok := validate_rule_capture(e, inner); !ok { return err, false }
        native_sequence := binding_is_native_sequence_destructure(e, inner)
        if native_sequence {
            err_native, ok_native := emit_native_sequence_let_binding(e, inner)
            if !ok_native {
                return err_native, false
            }
        } else if binding_is_data_destructure(e, inner) {
            err_data, ok_data := emit_data_let_binding(e, inner)
            if !ok_data {
                return err_data, false
            }
        } else if binding_value_is_let(inner) {
            err_inner, ok_inner := emit_let_value_binding_assignment(e, inner, returns)
            if !ok_inner {
                return err_inner, false
            }
        } else {
            value, err_value, ok_value := emit_let_binding_value(e, inner, let_form)
            if !ok_value {
                return err_value, false
            }
            emit_binding_assignment(e, inner, value)
            when EXPERIMENTAL_EXTENSIONS {
                if index, _ := operation_slice_binding(e, inner); index >= 0 {
                    owners: [dynamic]Destructured_Owner
                    defer delete(owners)
                    emit_managed_destructure_cleanup(e, inner, inner_bindings[:], i, body, &owners)
                }
            }
        }

        err_guard, ok_guard := emit_result_binding_guard(e, inner, Return_Spec{})
        if !ok_guard {
            return err_guard, false
        }
        if inner.deferred_delete {
            err_defer, ok_defer := emit_binding_deferred_delete(e, inner)
            if !ok_defer {
                return err_defer, false
            }
        }
        if inner.defer_with_cleanup {
            err_defer, ok_defer := emit_binding_defer_with_cleanup(e, inner)
            if !ok_defer {
                return err_defer, false
            }
        }
        if inner.err_deferred_delete {
            err_defer, ok_defer := emit_binding_err_deferred_delete(e, inner)
            if !ok_defer {
                return err_defer, false
            }
        }
        bind_obvious_binding_types(e, inner)
    }

    if len(body) > 1 {
        err_body, ok_body := emit_body_forms(e, body[:len(body)-1], Return_Spec{})
        if !ok_body {
            return err_body, false
        }
    }
    final_text, err_final, ok_final := emit_expr_for_expected_type(e, body[len(body)-1], binding.ty)
    if !ok_final {
        return err_final, false
    }
    emit_binding_assignment(e, binding, final_text)
    return {}, true
}

emit_result_binding_named_return_assignment :: proc(e: ^Emitter, binding: Binding, value: string) {
    line_builder := strings.builder_make()
    defer strings.builder_destroy(&line_builder)
    for name, idx in binding.pattern {
        if idx > 0 {
            strings.write_string(&line_builder, ", ")
        }
        strings.write_string(&line_builder, binding_output_name(name))
    }
    fmt.sbprintf(&line_builder, " = %s", value)
    emit_prefixed_expr_mapped(e, "", strings.clone(strings.to_string(line_builder)), binding.value.span)
}

form_is_owned_allocation_result :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    if form.kind != .List || len(form.items) < 2 || form.items[0].kind != .Symbol {
        return false
    }
    head := form.items[0].text
    if head != "make" {
        return false
    }
    type_text, _, ok_type := parse_type_text(form.items[1])
    if !ok_type {
        return false
    }
    defer delete(type_text)
    return type_text_is_dynamic_array(native_array_type(e, type_text)) || type_text_is_dynamic_soa(type_text) || type_text_is_map(type_text)
}

form_is_owned_constructor_result :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    if form.kind == .Vector || form.kind == .Brace || form.kind == .Set {
        return true
    }
    if form.kind != .List || len(form.items) == 0 {
        return false
    }
    if len(form.items) == 2 &&
       (form.items[1].kind == .Vector || form.items[1].kind == .Brace || form.items[1].kind == .Set) {
        type_text, _, ok_type := parse_type_text(form.items[0])
        if ok_type {
            defer delete(type_text)
            if form.items[1].kind == .Vector && !form.items[0].local_call &&
               type_text_is_dynamic_array(native_array_type(e, type_text)) { return true }
            return type_text_is_dynamic_array(type_text) || type_text_is_dynamic_soa(type_text) || type_text_is_map(type_text)
        }
    }
    return false
}

form_is_literal_constructor_call :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return false
    }
    head_name := map_name(form.items[0].text)
    defer delete(head_name)
    if _, ok_struct := find_struct_decl(e, head_name); ok_struct {
        return true
    }
    if _, ok_union := find_union_decl(e, head_name); ok_union {
        return true
    }
    if symbol_tail_starts_upper(form.items[0].text) {
        imported_fields, _, ok_imported := imported_odin_type_fields(e, head_name)
        if ok_imported {
            delete_struct_field_slice(&imported_fields)
            return true
        }
    }
    return false
}

// A lexical block can forward an existing array even when its result type
// is dynamic. Only a fresh allocation in the tail proves a new owner.
block_tail_allocates :: proc(e: ^Emitter, form: CST_Form) -> bool {
    tail := form
    for tail.kind == .List && (decl_head_name(tail) == "let" || form_head_is_do(tail)) {
        if len(tail.items) < (3 if decl_head_name(tail) == "let" else 2) { return false }
        tail = tail.items[len(tail.items)-1]
    }
    return form_is_owned_constructor_result(tail, e) || form_is_owned_allocation_result(tail, e)
}

// A borrowed view must not outlive the temporary that owns its array.
// Check both direct producers and blocks before hoisting the owner. A
// block that forwards an existing array leaves its caller responsible.
temporary_slice_argument :: proc(e: ^Emitter, call: CST_Form, index: int) -> Call_Argument {
    if e == nil || index < 1 || call.kind != .List { return {} }
    item := call.items[index]
    if item.kind != .List { return {} }
    arg := call_argument(direct_arguments(e, call), index-1)
    if arg.decl == nil || !needs_slice_view(e, item, arg.decl.params[arg.slot].ty) { return {} }
    if decl_head_name(item) == "let" || form_head_is_do(item) {
        if !block_tail_allocates(e, item) { return {} }
    } else if !form_produces_owned_value(item, e) {
        return {}
    }
    return arg
}

form_produces_owned_value :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    // Known native text allocations can be materialized and deleted by the
    // nested-temporary emitter, like make/collection allocations. Conditional
    // strings.replace results may alias their input and need a sibling flag.
    native_text := form_is_owned_alloc_call(form, .String, e) &&
                   !imported_interop_call_matches(e, form.items[0].text, "core:strings", "replace")
    return form_is_owned_result(form, e) || form_is_owned_alloc_call(form, .Container, e) || native_text
}

form_requires_explicit_owned_cleanup :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    if !form_produces_owned_value(form, e) {
        return false
    }
    _, compiler_managed := owned_managed_form_type(e, form)
    return !compiler_managed
}

// Native values whose ownership and builtin destructor are both known can be
// reclaimed without introducing a type-level lifecycle protocol. Keep opaque
// resources out of this path: an inferred owned result is not enough to prove
// that Odin's delete is the correct destructor for an arbitrary native type.
type_supports_automatic_native_delete :: proc(ty: string) -> bool {
    return type_text_is_string(ty) ||
           type_text_is_slice(ty) ||
           type_text_is_dynamic_array(ty) ||
           type_text_is_dynamic_soa(ty) ||
           type_text_is_map(ty)
}

form_supports_automatic_native_delete :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    if !form_requires_explicit_owned_cleanup(form, e) {
        return false
    }
    ty, ok_ty := obvious_form_type(e, form)
    if !ok_ty && form_is_owned_alloc_call(form, .String, e) {
        ty, ok_ty = "string", true
    }
    if !ok_ty {
        return false
    }
    return type_supports_automatic_native_delete(ty)
}

binding_value_produces_owned_value :: proc(binding: Binding, e: ^Emitter = nil) -> bool {
    if binding.value.recur_slice { return true }
    if binding_value_is_let(binding) && block_tail_allocates(e, binding.value) {
        ty, known := obvious_binding_type(e, binding)
        return known && type_text_is_dynamic_array(ty)
    }
    if binding.is_typed &&
       (binding.value.kind == .Vector || binding.value.kind == .Brace || binding.value.kind == .Set) {
        return type_text_is_owned_result(native_array_type(e, binding.ty))
    }
    return form_produces_owned_value(binding.value, e)
}

form_is_owned_temp_escape_result :: proc(form: CST_Form, e: ^Emitter = nil) -> bool {
    return form_produces_owned_value(form, e)
}

with_temp_allocator_escape_error :: proc(e: ^Emitter, body: []CST_Form, last_in_proc: bool, returns: Return_Spec) -> (Compile_Error, bool) {
    if err_span, ok := body_escape_owned_temp_result_span_names(e, body, nil, returns); ok {
        return Compile_Error{
            message = "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning",
            span = err_span,
        }, true
    }
    return {}, false
}

loop_collection_needs_temp_binding :: proc(e: ^Emitter, form: CST_Form) -> bool {
    return form_is_owned_result(form, e) || form_is_owned_allocation_result(form, e) || form_is_owned_constructor_result(form, e)
}
