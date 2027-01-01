package kvist

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

emit_data_callable_lookup :: proc(
    e: ^Emitter,
    target_form, key_form: CST_Form,
    fallback_form: ^CST_Form,
    span: Span,
) -> (string, Compile_Error, bool) {
    target, err_target, ok_target := emit_expr(e, target_form)
    if !ok_target {
        return "", err_target, false
    }
    key, err_key, ok_key := emit_data_lookup_key(e, key_form)
    if !ok_key {
        return "", err_key, false
    }
    mark_data_type(e)
    if fallback_form == nil {
        return emit_call_text("kvist_data_map_call", []string{target, key}), {}, true
    }
    fallback, fallback_owned, err_fallback, ok_fallback := emit_contextual_data_value(e, fallback_form^)
    if !ok_fallback {
        err_fallback.span = span
        return "", err_fallback, false
    }
    if fallback_owned {
        temp := thread_temp_name(e)
        emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", temp), fallback, fallback_form.span)
        emit_line_mapped(e, fmt.tprintf("defer kvist_data_release(%s)", temp), fallback_form.span)
        fallback = temp
    }
    return emit_call_text("kvist_data_map_call_or", []string{target, key, fallback}), {}, true
}

emit_call_like :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    head := form.items[0]
    if head.kind != .Symbol {
        return "", Compile_Error{message = "unsupported call head", span = head.span}, false
    }

    ensure_emitter_indexes(e)
    if len(e.transform_indices) > 0 {
        name := map_name(head.text)
        defer delete(name)
        if name in e.transform_indices {
            if _, local := lookup_local_type(e, name); !local { return "", transform_runtime_error(head), false }
        }
    }
    if head_ty, ok_head_ty := obvious_form_type(e, head);
       ok_head_ty && type_text_is_managed_value(e, head_ty) {
        if len(form.items) != 2 && len(form.items) != 3 {
            return "", Compile_Error{message = "Data map invocation expects key and optional fallback", span = form.span}, false
        }
        fallback: ^CST_Form
        if len(form.items) == 3 {
            fallback = &form.items[2]
        }
        return emit_data_callable_lookup(e, head, form.items[1], fallback, form.span)
    }

    if len(form.items) > 1 && is_call_directive_symbol(form.items[len(form.items)-1]) {
        directive := form.items[len(form.items)-1]
        stripped_items: [dynamic]CST_Form
        defer delete(stripped_items)
        for item in form.items[:len(form.items)-1] {
            append(&stripped_items, item)
        }
        stripped := form
        stripped.items = stripped_items
        target_text, err_target, ok_target := emit_call_like(e, stripped)
        if !ok_target {
            return "", err_target, false
        }
        return fmt.tprintf("%s %s", directive.text, target_text), {}, true
    }

    if head.text == "zero" {
        if len(form.items) < 2 {
            return "", Compile_Error{message = "zero expects a type", span = form.span}, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], 1)
        if !ok_type {
            return "", err_type, false
        }
        if next_i != len(form.items) {
            return "", Compile_Error{message = "zero expects exactly one type", span = form.items[next_i].span}, false
        }
        return fmt.tprintf("%s{{}}", type_text), {}, true
    }

    if head.text == "zero-of" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = "zero-of expects one value", span = form.span}, false
        }
        value, err_value, ok_value := emit_expr(e, form.items[1])
        if !ok_value {
            return "", err_value, false
        }
        return fmt.tprintf("type_of(%s){{}}", value), {}, true
    }

    if member, implicit := implicit_data_member(e, head.text); implicit {
        if member == "tagged" {
            if len(form.items) != 3 {
                return "", Compile_Error{message = fmt.tprintf("%s expects tag text and a Data value", head.text), span = form.span}, false
            }
            tag, err_tag, ok_tag := emit_expr(e, form.items[1])
            if !ok_tag {
                return "", err_tag, false
            }
            value, err_value, ok_value := emit_expr(e, form.items[2])
            if !ok_value {
                return "", err_value, false
            }
            mark_data_type(e)
            return emit_call_text("kvist_data_make_tagged", []string{tag, value}), Compile_Error{}, true
        }
        if member == "item-at" || member == "key-at" || member == "value-at" {
            if len(form.items) != 3 {
                return "", Compile_Error{message = fmt.tprintf("%s expects Data map and index", head.text), span = form.span}, false
            }
            value, err_value, ok_value := emit_expr(e, form.items[1])
            if !ok_value {
                return "", err_value, false
            }
            index, err_index, ok_index := emit_expr(e, form.items[2])
            if !ok_index {
                return "", err_index, false
            }
            mark_data_type(e)
            return emit_call_text(fmt.tprintf("kvist_data_%s", map_name(member)), []string{value, index}), Compile_Error{}, true
        }
        if len(form.items) != 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects one Data value", head.text), span = form.span}, false
        }
        value, err_value, ok_value := emit_expr(e, form.items[1])
        if !ok_value {
            return "", err_value, false
        }
        mark_data_type(e)
        switch member {
        case "retain":
            return emit_call_text("kvist_data_retain", []string{value}), Compile_Error{}, true
        case "release":
            return emit_call_text("kvist_data_release", []string{value}), Compile_Error{}, true
        case "int", "float", "bool", "string", "keyword", "symbol", "text", "tag", "tagged-value", "count", "kind",
             "nil?", "bool?", "int?", "float?", "string?", "symbol?", "keyword?", "list?", "vector?", "map?", "set?", "tagged?":
            return emit_call_text(fmt.tprintf("kvist_data_%s", map_name(member)), []string{value}), Compile_Error{}, true
        case:
            return "", Compile_Error{message = fmt.tprintf("unknown Data operation: %s", head.text), span = head.span}, false
        }
    }

    if form_is_native_append(e, form) {
        args := form.items[1:]
        if i := first_keyword_arg_tail_start(args); i >= 0 {
            texts, err, ok := emit_general_mixed_call_arg_texts(e, "append", args[:i], args[i:], form.span)
            if !ok { return "", err, false }
            return emit_call_text("append", texts[:]), {}, true
        }
        texts, err, ok := emit_odin_operator_arg_texts(e, form, 1)
        if !ok { return "", err, false }
        defer delete(texts)
        // Native append consumes the values after its destination. A local
        // with conditional scope cleanup holds its flag on the binding.
        // Move at argument evaluation, including in nested/discarded calls.
        for arg, i in args {
            if i == 0 || arg.kind != .Symbol { continue }
            name := map_name(arg.text)
            defer delete(name)
            flag, tracked := lookup_managed_local_owner(e, name)
            if !tracked { continue }
            if _, moved := ownership_ir_active_event_place(e, name, arg.span, .Transfer); !moved { continue }
            if ty, known := lookup_local_type(e, name); known {
                texts[i] = managed_move_local_value_text(e, ty, texts[i], flag)
            }
        }
        return emit_call_text("append", texts[:]), {}, true
    }
    canonical_head, _, err_head, ok_head := resolve_kvist_head(e, head.text)
    if !ok_head {
        err_head.span = head.span
        return "", err_head, false
    }
    head.text = canonical_head
    if head.text == "into" {
        return emit_transform_into_expr(e, form)
    }
    if head.text == "transform-into!" {
        return emit_transform_into_bang_expr(e, form)
    }

    if head.text == "transduce" {
        return emit_transform_transduce_expr(e, form)
    }

    if head.text == "thread-start" {
        return emit_thread_start_expr(e, form)
    }

    if head.text == "thread-detach" {
        return emit_thread_detach_expr(e, form)
    }

    if source, ok_source_call := source_call_decl(e, form); ok_source_call {
        return emit_source_materialized_expr(e, form, source)
    }

    // A valid early return has already been lowered by reduce or
    // transduce. Do not send an unbound marker to Odin as a function.
    if head.text == "reduced" {
        ensure_emitter_indexes(e)
        if _, local := lookup_local_type(e, head.text); !local && head.text not_in e.decl_indices &&
           !call_head_is_overload(e, head) {
            return "", {message = "use (reduced value) as a result branch of an inline fn in reduce or transduce", span = head.span}, false
        }
    }

    if head.resolved_transform_head {
        return "", {message = "a transform cannot be used as a runtime value", span = head.span}, false
    }
    if _, ok_step := transform_step_kind(head.text); ok_step && len(form.items) == 2 {
        // A callback or declared function can shadow a transform name.
        name := map_name(head.text)
        defer delete(name)
        _, local := lookup_local_type(e, name)
        _, declared := find_proc_decl(e, name)
        if !head.local_call && !local && !declared && !call_head_is_overload(e, head) {
            return "", Compile_Error{message = fmt.tprintf("transform step `%s` cannot be used as a runtime value; use it with into, transduce, or for :transform", display_head_name(head.text)), span = head.span}, false
        }
    }

    surface_head := display_head_name(head.text)

    if ctx, ok_context := lookup_callback_context(e, map_name(head.text)); ok_context {
        if ctx.field_selector != "" {
            if len(form.items) != 2 {
                return "", Compile_Error{message = "field-selector callback expects exactly one argument", span = form.span}, false
            }
            receiver, err_receiver, ok_receiver := emit_expr(e, form.items[1])
            if !ok_receiver {
                return "", err_receiver, false
            }
            return fmt.tprintf("%s.%s", receiver, ctx.field_selector), {}, true
        }
        arg_texts: [dynamic]string
        defer delete(arg_texts)
        for capture_name in ctx.capture_names {
            append(&arg_texts, capture_name)
        }
        for arg in form.items[1:] {
            arg_text, err_arg, ok_arg := emit_expr(e, arg)
            if !ok_arg {
                return "", err_arg, false
            }
            append(&arg_texts, arg_text)
        }
        return emit_call_text(map_name(head.text), arg_texts[:]), {}, true
    }

    if operator_text, err_op, ok_op := emit_operator_expr(e, form); ok_op {
        return operator_text, {}, true
    } else if err_op.message != "" {
        return "", err_op, false
    }

    if head.text == "new" {
        return "", Compile_Error{message = "`new` has been removed; use type-call syntax like (T literal)", span = form.items[0].span}, false
    }

    if head.text == "as" {
        return "", Compile_Error{message = "`as` has been removed; use type-call syntax like (T x)", span = form.items[0].span}, false
    }

    if head.text == "foreign-import" {
        return "", Compile_Error{message = "foreign-import is a top-level declaration form", span = form.items[0].span}, false
    }

    if head.text == "transmute" {
        if len(form.items) < 3 {
            return "", Compile_Error{message = "transmute expects type and value", span = form.span}, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], 1)
        if !ok_type {
            return "", err_type, false
        }
        if next_i >= len(form.items) {
            return "", Compile_Error{message = "transmute missing value", span = form.span}, false
        }
        if next_i+1 != len(form.items) {
            return "", Compile_Error{message = "transmute expects exactly one value", span = form.items[next_i+1].span}, false
        }
        value, err_value, ok_value := emit_expr(e, form.items[next_i])
        if !ok_value {
            return "", err_value, false
        }
        return fmt.tprintf("transmute(%s)%s", type_text, value), {}, true
    }

    if head.text == "type-assert" {
        if len(form.items) < 3 {
            return "", Compile_Error{message = "type-assert expects value and type", span = form.span}, false
        }
        value, err_value, ok_value := emit_expr(e, form.items[1])
        if !ok_value {
            return "", err_value, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], 2)
        if !ok_type {
            return "", err_type, false
        }
        if next_i != len(form.items) {
            return "", Compile_Error{message = "type-assert expects exactly one type", span = form.items[next_i].span}, false
        }
        return fmt.tprintf("(%s).(%s)", value, type_text), {}, true
    }

    if head.text == "odin-get" {
        if len(form.items) != 3 && len(form.items) != 4 {
            return "", Compile_Error{message = "odin-get expects collection, key, and optional default", span = form.span}, false
        }
        target, err_target, ok_target := emit_expr(e, form.items[1])
        if !ok_target {
            return "", err_target, false
        }
        target_ty, target_is_typed := obvious_form_type(e, form.items[1])
        if target_is_typed && target_ty == "Data" {
            key, err_key, ok_key := emit_data_lookup_key(e, form.items[2])
            if !ok_key {
                return "", err_key, false
            }
            call := emit_call_text("kvist_data_get", []string{target, key})
            if len(form.items) == 4 {
                fallback, err_fallback, ok_fallback := emit_static_data_value_expr(e, form.items[3])
                if form.items[3].kind == .Symbol ||
                   (form.items[3].kind == .List && len(form.items[3].items) > 0 && is_symbol(form.items[3].items[0], "quote")) {
                    fallback, err_fallback, ok_fallback = emit_expr(e, form.items[3])
                }
                if !ok_fallback {
                    return "", err_fallback, false
                }
                return emit_call_text("kvist_data_get_or", []string{target, key, fallback}), Compile_Error{}, true
            }
            return call, Compile_Error{}, true
        }
        map_target := map_index_target_text(e, form.items[1], target)
        if field, ok_field := selector_accesses_field(e, form.items[1], form.items[2]); ok_field {
            if len(form.items) == 4 {
                return "", Compile_Error{message = "odin-get field access does not support a default value", span = form.items[2].span}, false
            }
            return fmt.tprintf("(%s).%s", target, field), {}, true
        }
        key, err_key, ok_key := emit_expr(e, form.items[2])
        if !ok_key {
            return "", err_key, false
        }
        if len(form.items) == 4 {
            default_value, err_default, ok_default := emit_expr(e, form.items[3])
            if !ok_default {
                return "", err_default, false
            }
            mark_core_get_or_default(e)
            return emit_call_text("kvist_get_or_default", []string{map_target, key, default_value}), {}, true
        }
        if native_split_projection(e, form) { return emit_split_projection(e, target, key), {}, true }
        return fmt.tprintf("%s[%s]", map_target, key), {}, true
    }

    is_struct_fields := head.text == "struct-fields"
    is_struct_types := head.text == "struct-types"
    if is_struct_fields || is_struct_types {
        if len(form.items) != 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects a quoted struct name", head.text), span = form.span}, false
        }
        struct_name, ok_name := quoted_symbol_name(form.items[1])
        if !ok_name {
            return "", Compile_Error{message = fmt.tprintf("%s currently expects a quoted struct name", head.text), span = form.items[1].span}, false
        }
        struct_decl, ok_struct := find_struct_decl(e, struct_name)
        if !ok_struct {
            return "", Compile_Error{message = fmt.tprintf("unknown struct: %s", struct_name), span = form.items[1].span}, false
        }
        if is_struct_fields {
            return emit_struct_fields_literal(struct_decl), {}, true
        }
        mark_dynamic_literals(e)
        return emit_struct_types_literal(struct_decl), {}, true
    }

    if head.text == "source-doc" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = "source-doc expects one declaration name", span = form.span}, false
        }
        name := ""
        ok_name := false
        if form.items[1].kind == .Symbol &&
           (len(form.items[1].text) == 0 || form.items[1].text[0] != '\'') {
            name = map_name(form.items[1].text)
            ok_name = true
        } else {
            name, ok_name = quoted_symbol_name(form.items[1])
        }
        if !ok_name {
            return "", Compile_Error{message = "source-doc expects a declaration symbol", span = form.items[1].span}, false
        }
        defer delete(name)
        text, ok_doc := find_decl_doc_text(e, name)
        if !ok_doc {
            return "", Compile_Error{message = fmt.tprintf("unknown declaration: %s", name), span = form.items[1].span}, false
        }
        defer delete(text)
        return fmt.tprintf("%q", text), {}, true
    }

    if head.text == "odin-slice" {
        if len(form.items) < 2 || len(form.items) > 4 {
            return "", Compile_Error{message = "odin-slice expects target, optional start, and optional end", span = form.span}, false
        }
        if err, invalid := slice_parameter_error(e, form.items[1]); invalid { return "", err, false }
        target, err_target, ok_target := emit_expr(e, form.items[1])
        if !ok_target {
            return "", err_target, false
        }
        full := len(form.items) == 2 || (len(form.items) == 3 &&
            form.items[2].kind == .Number && form.items[2].text == "0")
        if value, literal := slice_literal_target(form.items[1], target, full); literal {
            if full { return value, {}, true }
            target = value
        }
        if len(form.items) == 2 {
            return fmt.tprintf("(%s)[:]", target), {}, true
        }
        start, err_start, ok_start := emit_expr(e, form.items[2])
        if !ok_start {
            return "", err_start, false
        }
        if len(form.items) == 3 {
            return fmt.tprintf("(%s)[%s:]", target, start), {}, true
        }
        end, err_end, ok_end := emit_expr(e, form.items[3])
        if !ok_end {
            return "", err_end, false
        }
        return fmt.tprintf("(%s)[%s:%s]", target, start, end), {}, true
    }

    if head.text == "^" || head.text == "deref" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects one pointer expression", head.text), span = form.span}, false
        }
        target, err_target, ok_target := emit_expr(e, form.items[1])
        if !ok_target {
            return "", err_target, false
        }
        return deref_expr_text(target), {}, true
    }

    if head.text == "&" {
        return "", Compile_Error{message = "address-of list form is not supported; use &value or (addr value)", span = form.span}, false
    }

    if head.text == "addr" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects one addressable expression", head.text), span = form.span}, false
        }
        target, err_target, ok_target := emit_expr(e, form.items[1])
        if !ok_target {
            return "", err_target, false
        }
        if native_split_projection(e, form.items[1]) {
            return "", {message = "cannot address a temporary split element. Bind the split result before taking its address", span = form.items[1].span}, false
        }
        return addr_expr_text(target), {}, true
    }

    if head.text == "mut" {
        if len(form.items) != 2 {
            return "", Compile_Error{message = "mut expects one mutable target expression", span = form.span}, false
        }
        target, err_target, ok_target := emit_expr(e, form.items[1])
        if !ok_target {
            return "", err_target, false
        }
        return mutation_target_text(e, form.items[1], target), {}, true
    }

    if head.text == "copy-with" {
        return emit_shallow_assoc_expr(e, form)
    }
    if head.text == "copy-update" {
        return emit_shallow_update_expr(e, form)
    }
    if head.text == "copy-dissoc" {
        return emit_data_dissoc_expr(e, form)
    }
    if head.text == "copy-dissoc-in" {
        return emit_data_dissoc_in_expr(e, form)
    }
    if head.text == "decode-data" || head.text == "decode-data-strict" {
        return emit_data_decode_expr(e, form, head.text == "decode-data-strict")
    }
    if head.text == "validate-data" || head.text == "validate-data-strict" {
        return emit_data_validate_expr(e, form, head.text == "validate-data-strict")
    }

    if head.text == "as->" {
        return emit_as_thread_expr(e, form)
    }

    if head.text == "make" {
        if len(form.items) < 2 {
            return "", Compile_Error{message = "make expects a type and optional arguments", span = form.span}, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], 1)
        if !ok_type {
            return "", err_type, false
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        fmt.sbprintf(&builder, "make(%s", type_text)
        for arg in form.items[next_i:] {
            arg_text, err_arg, ok_arg := emit_expr(e, arg)
            if !ok_arg {
                return "", err_arg, false
            }
            strings.write_string(&builder, ", ")
            strings.write_string(&builder, arg_text)
        }
        strings.write_byte(&builder, ')')
        return strings.clone(strings.to_string(builder)), {}, true
    }

    if head.text == "alloc" {
        if len(form.items) < 2 {
            return "", Compile_Error{message = "alloc expects a type and optional allocator", span = form.span}, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], 1)
        if !ok_type {
            return "", err_type, false
        }
        if next_i != len(form.items) && next_i+1 != len(form.items) {
            return "", Compile_Error{message = "alloc expects a type and optional allocator", span = form.items[next_i].span}, false
        }
        if next_i == len(form.items) {
            return fmt.tprintf("new(%s)", type_text), {}, true
        }
        allocator, err_allocator, ok_allocator := emit_expr(e, form.items[next_i])
        if !ok_allocator {
            return "", err_allocator, false
        }
        return fmt.tprintf("new(%s, %s)", type_text, allocator), {}, true
    }

    {
        constructor_head_name := map_name(head.text)
        defer delete(constructor_head_name)
        constructor_args := form.items[1:]
        if struct_decl, ok_struct := find_struct_decl(e, constructor_head_name); ok_struct {
            // Resolve fields on the original struct, but emit the visible
            // alias so package builds need only the re-exporting import.
            visible := struct_decl^
            if visible.name != constructor_head_name {
                if len(constructor_args) == 1 {
                    if ty, known := obvious_form_type(e, constructor_args[0]);
                       known && resolved_zero_type_text(e, ty) == visible.name {
                        return emit_type_application_expr(e, head, constructor_args, form.span)
                    }
                }
                visible.name = constructor_head_name
                struct_decl = &visible
            }
            if struct_args_use_named_fields(constructor_args) {
                return emit_struct_named_literal(e, struct_decl, constructor_args, form.span)
            }
            return emit_struct_positional_literal(e, struct_decl, constructor_args, form.span)
        }
        if union_decl, ok_union := find_union_decl(e, constructor_head_name); ok_union {
            if len(constructor_args) == 1 && constructor_args[0].kind == .Brace {
                return "", Compile_Error{
                    message = fmt.tprintf("%s receives a map as one value; construct the union with one value or one :variant value pair", head.text),
                    span = constructor_args[0].span,
                }, false
            }
            if len(constructor_args) == 2 && constructor_args[0].kind == .Keyword {
                return emit_union_named_constructor(e, union_decl, constructor_args, form.span)
            }
            if len(constructor_args) == 1 {
                return emit_union_positional_constructor(e, union_decl, constructor_args[0])
            }
            return "", Compile_Error{message = fmt.tprintf("%s union construction expects one value or one :variant value pair", head.text), span = form.span}, false
        }
        imported_type_candidate := !strings.has_prefix(constructor_head_name, "^") &&
                                   ((len(constructor_head_name) > 0 &&
                                    constructor_head_name[0] >= 'A' &&
                                    constructor_head_name[0] <= 'Z') ||
                                   dotted_head_member_starts_upper(constructor_head_name))
        if imported_type_candidate {
            imported_fields, vector, ok_imported_type := imported_odin_type_fields(e, constructor_head_name)
            if ok_imported_type {
                defer delete_struct_field_slice(&imported_fields)
                if vector && len(constructor_args) == 1 && constructor_args[0].kind == .Vector {
                    return emit_type_application_expr(e, head, constructor_args, form.span)
                }
                if imported_struct_args_use_named_fields(constructor_args) {
                    return emit_imported_struct_named_literal(e, constructor_head_name, imported_fields[:], constructor_args, form.span)
                }
                if len(constructor_args) == 1 && constructor_args[0].kind == .Vector {
                    return emit_imported_struct_positional_literal(
                        e,
                        constructor_head_name,
                        imported_fields[:],
                        constructor_args[0].items[:],
                        form.span,
                    )
                }
                return emit_imported_struct_positional_literal(e, constructor_head_name, imported_fields[:], constructor_args, form.span)
            }
        }
    }

    if len(form.items) == 2 && form.items[1].kind == .Vector {
        if head.text == "quaternion" {
            return emit_quaternion_vector_constructor(e, form.items[1])
        }
        head_name := map_name(head.text)
        if !strings.contains(head_name, ".") {
            if call_head_is_overload(e, head) {
                // Let the normal call path apply the overload's literal context.
            } else if _, _, ok_proc := resolve_proc_call_decl(e, head.text); ok_proc {
                // Let the normal call path handle declared procedures with vector arguments.
            } else {
                type_text, err_type, ok_type := parse_type_text(head)
                if !ok_type {
                    return "", err_type, false
                }
                text, err_literal, ok_literal, _ := emit_typed_literal_value(e, head, type_text, form.items[1])
                return text, err_literal, ok_literal
            }
        } else {
            if _, ok_expected := imported_odin_proc_arg_type(e, head_name, 0); !ok_expected {
                type_text, err_type, ok_type := parse_type_text(head)
                if !ok_type {
                    return "", err_type, false
                }
                text, err_literal, ok_literal, _ := emit_typed_literal_value(e, head, type_text, form.items[1])
                return text, err_literal, ok_literal
            }
        }
    }

    if len(form.items) == 2 && form.items[1].kind == .Set && !call_head_is_overload(e, head) {
        type_text, err_type, ok_type := parse_type_text(head)
        if !ok_type {
            return "", err_type, false
        }
        text, err_literal, ok_literal, _ := emit_typed_literal_value(e, head, type_text, form.items[1])
        return text, err_literal, ok_literal
    }

    if head.text == "quaternion" {
        return emit_quaternion_arg_constructor(e, form.items[1:], form.span)
    }

    if len(form.items) == 2 && form.items[1].kind == .Brace && !call_head_is_overload(e, head) {
        head_name := map_name(head.text)
        if type_text_is_map(head_name) {
            mark_dynamic_literals(e)
            return emit_brace_literal(e, head_name, form.items[1])
        }
        if head_name == "Data" {
            value_text, _, err_value, ok_value := emit_contextual_data_value(e, form.items[1])
            return value_text, err_value, ok_value
        }
    }

    arg_texts: [dynamic]string
    head_name := map_name(head.text)
    // Escape local roots and declared package aliases. An unresolved
    // package call keeps its spelling for Odin's import diagnostic.
    if dot := strings.index(head.text, "."); dot > 0 {
        root := map_name(head.text[:dot])
        defer delete(root)
        if _, local := lookup_local_type(e, root); local || e.odin_import_aliases[root] {
            delete(head_name)
            head_name = map_value_path(head.text)
        }
    }
    if !strings.contains(head_name, ".") || first_keyword_arg_tail_start(form.items[1:]) >= 0 {
        if err := inline_text_input_error(e, form); err.message != "" { return "", err, false }
        issue: string
        call_name, proc_decl, result_slot := resolve_source_call(e, head.text, form.items[1:], &issue)
        if issue != "" { return "", Compile_Error{message = issue, span = head.span}, false }
        if proc_decl != nil {
            origin := proc_decl
            emitted_name := &call_name if e.call_inspection != nil else nil
            defer if emitted_name != nil {
                inspect_resolved_call(e, form, head_name, origin, call_name, result_slot)
            }
            call := form
            forwarding_map := CORE_COLLECTIONS && len(proc_decl.mapping_requirements) > 0
            when CORE_COLLECTIONS {
                if forwarding_map {
                    err: Compile_Error
                    call, err = prepare_mapping_call(e, proc_decl, form)
                    if err.message != "" { return "", err, false }
                    // The source selects the Reducible overload. Its array
                    // destination cannot accept an existing Data snapshot.
                    if len(form.items) == 3 && strings.has_suffix(origin.name, "__into_array") &&
                       reduction_collection_operation(e, origin.name) == "into_array" {
                        if ty, known := obvious_form_type(e, form.items[1]); known && type_text_is_managed_value(e, ty) {
                            return "", Compile_Error{
                                message = "into with a Data destination requires sequential Data as the source. Use (into Data (map f) source) to collect it first",
                                span = form.items[2].span,
                            }, false
                        }
                    }
                }
            }
            if concrete, specialized := managed_proc_specialization_for_args(e, proc_decl, form.items[1:], emitted_head = &head); specialized {
                proc_decl = concrete
                call_name = concrete.name
            }
            when CORE_COLLECTIONS {
                if len(proc_decl.mapping_requirements) > 0 {
                    return "", Compile_Error{message = "cannot infer all type arguments for generic mapping", span = form.span}, false
                }
            }
            when STATIC_PROTOCOLS {
                if err := prepare_lookup_callbacks(e, origin, proc_decl, &call); err.message != "" { return "", err, false }
            }
            call_args := call.items[1:]
            resolution := keyword_args_call_resolution(e, proc_decl, call_args)
            if err := validate_lookup_fallback(e, origin, call_args, resolution); err.message != "" {
                return "", err, false
            }
            if err := validate_static_transform_buffers(e, proc_decl, call_args, resolution); err.message != "" {
                return "", err, false
            }
            when CORE_COLLECTIONS {
                if len(proc_decl.extension_requirements) > 0 {
                    if _, shadowed := lookup_local_type(e, head_name); !shadowed {
                        return emit_forwarded_call(e, call_name, proc_decl, call, resolution.mode == .Named)
                    }
                }
            }
            if resolution.mode == .Named {
                arg_texts_with_named, err_args, ok_args := emit_mixed_call_with_defaults(e, proc_decl, call_args, resolution.split, form.span)
                if !ok_args {
                    return "", err_args, false
                }
                if specialized, found := static_callback_forward(e, proc_decl, call_args[:resolution.split], arg_texts_with_named[:], emitted_name); found {
                    return specialized, {}, true
                }
                return emit_call_text(call_name, arg_texts_with_named[:]), {}, true
            }
            if resolution.mode == .Ambiguous {
                return "", ambiguous_keyword_args_call_error(form.items[resolution.split+1].span), false
            }
            mapping: Mapping_Callback
            collection_call := false
            when CORE_COLLECTIONS {
                // A specialized wrapper already has the exact callback type.
                // Odin can bind the group directly, even for a $f parameter.
                if !forwarding_map {
                    err_mapping: Compile_Error
                    collection_call = mapping_group(e, head_name, len(call_args))
                    mapping, err_mapping = mapping_callback(e, proc_decl, call_args, validate_result = collection_call)
                    if err_mapping.message != "" { return "", err_mapping, false }
                }
            }
            projection := Collection_Contract{callback = -1}
            if forwarding_map { projection = collection_contract(e, origin) }
            specialized_call, handled_specialized, err_specialized, ok_specialized := emit_specialized_proc_call_if_needed(e, call_name, proc_decl, projection, call_args, form.span, collection_call, emitted_name)
            if handled_specialized {
                if !ok_specialized {
                    return "", err_specialized, false
                }
                return specialized_call, {}, true
            }
            arg_texts_with_defaults, err_args, ok_args := emit_positional_call_with_defaults(e, proc_decl, call_args, form.span)
            if !ok_args {
                return "", err_args, false
            }
            when CORE_COLLECTIONS {
                if op := operation_contract(e, head_name); op != nil && len(call_args) == len(arg_texts_with_defaults) {
                    idx := op.receiver_index
                    when STATIC_PROTOCOLS {
                        if op.item_slot != 0 {
                            if err := lookup_argument_error(e, call, op.params); err.message != "" { return "", err, false }
                        }
                    }
                    if len(op.inputs) == 0 {
                        if err := repeated_receiver_error(e, call, op.params, idx); err.message != "" {
                            return "", err, false
                        }
                    }
                    arg_texts_with_defaults[idx] = mapping_slice_argument(e, proc_decl, call_args[idx], arg_texts_with_defaults[idx], false, idx)
                }
                if mapping.member != "" {
                    // Odin cannot cast a package-qualified procedure group.
                    // Keep the local group when a member name is shadowed.
                    _, shadowed := lookup_local_type(e, mapping.member)
                    if strings.contains(mapping.member, "__") && !shadowed {
                        arg_texts_with_defaults[0] = mapping.member
                    } else {
                        arg_texts_with_defaults[0] = fmt.tprintf("(proc(%s) -> %s)(%s)", mapping.inputs, mapping.output, arg_texts_with_defaults[0])
                    }
                }
                if idx := projection.callback; idx >= 0 && idx < len(call_args) {
                    arg_texts_with_defaults[idx] = projection_callback_text(e, projection, call_args[idx], arg_texts_with_defaults[idx])
                }
            }
            if specialized, found := static_callback_forward(e, proc_decl, call_args, arg_texts_with_defaults[:], emitted_name); found {
                return specialized, {}, true
            }
            return emit_call_text(call_name, arg_texts_with_defaults[:]), {}, true
        }
        when CORE_COLLECTIONS {
            if err, missing := unresolved_operation_call(e, head_name, form); missing {
                return "", err, false
            }
        }
    }
    if len(form.items) == 2 && symbol_head_needs_type_conversion_parens(head.text) {
        type_text, err_type, ok_type := parse_type_text(head)
        if !ok_type {
            return "", err_type, false
        }
        mark_keyword_type_for_text(e, type_text)
        value_text, err_value, ok_value := emit_expr(e, form.items[1])
        if !ok_value {
            return "", err_value, false
        }
        return emit_type_conversion_text(type_text, value_text), {}, true
    }
    generic_ctor, err_generic_ctor, ok_generic_ctor := emit_generic_type_constructor_call(e, form)
    if ok_generic_ctor || err_generic_ctor.message != "" {
        return generic_ctor, err_generic_ctor, ok_generic_ctor
    }
    general_args := form.items[1:]
    if e.call_inspection != nil {
        if _, is_group := find_overload_decl(e, head_name); is_group {
            if _, shadow := lookup_local_type(e, head_name); !shadow && !head.local_call {
                if writer := emitted_array_writer(e, head_name, general_args); writer != nil {
                    inspect_call_use(e, head.span, "selected", writer.name)
                } else {
                    inspect_overload_group(e, form, head_name)
                }
            }
        }
    }
    if named_start := first_keyword_arg_tail_start(general_args); named_start >= 0 {
        arg_texts_with_mixed, err_mixed, ok_mixed := emit_general_mixed_call_arg_texts(e, head_name, general_args[:named_start], general_args[named_start:], form.span)
        if ok_mixed {
            return emit_call_text(head_name, arg_texts_with_mixed[:]), {}, true
        }
        return "", err_mixed, false
    }
    for arg, arg_idx in form.items[1:] {
        arg_text := ""
        err_arg: Compile_Error
        ok_arg := false
        if expected_type, ok_expected := overload_literal_arg_expected_type(e, head_name, form.items[1:], arg_idx); ok_expected {
            arg_text, err_arg, ok_arg = emit_call_arg_for_expected_type(e, arg, expected_type)
            delete(expected_type)
        } else if expected_type, ok_expected := imported_odin_proc_arg_type(e, head_name, arg_idx, general_args); ok_expected {
            arg_text, err_arg, ok_arg = emit_call_arg_for_expected_type(e, arg, expected_type)
            delete(expected_type)
        } else {
            arg_text, err_arg, ok_arg = emit_expr(e, arg)
        }
        if !ok_arg {
            return "", err_arg, false
        }
        append(&arg_texts, arg_text)
    }
    when CORE_COLLECTIONS {
        if writer := emitted_array_writer(e, head_name, general_args); writer != nil {
            return emit_call_text(writer.name, arg_texts[:]), {}, true
        }
    }
    return emit_call_text(head_name, arg_texts[:]), {}, true
}

emit_type_application_expr :: proc(e: ^Emitter, type_form: CST_Form, args: []CST_Form, span: Span) -> (string, Compile_Error, bool) {
    if len(args) == 0 {
        return "", Compile_Error{message = "type application expects at least one value", span = span}, false
    }

    type_text, err_type, ok_type := parse_type_text(type_form)
    if !ok_type {
        return "", err_type, false
    }
    mark_keyword_type_for_text(e, type_text)

    if keyword_arg_tail_is_syntax(args, 0) {
        named_values, err_named, ok_named := emit_named_call_arg_texts(e, args, span)
        if !ok_named {
            return "", err_named, false
        }
        inner := emit_vector_items_text(named_values[:])
        return surround_with_braces(type_text, inner), {}, true
    }

    if len(args) > 1 {
        values: [dynamic]string
        for arg in args {
            value_text, err_value, ok_value := emit_expr(e, arg)
            if !ok_value {
                return "", err_value, false
            }
            append(&values, value_text)
        }
        inner := emit_vector_items_text(values[:])
        return surround_with_braces(type_text, inner), {}, true
    }

    value := args[0]
    if text, err_literal, ok_literal, handled := emit_typed_literal_value(e, type_form, type_text, value); handled {
        return text, err_literal, ok_literal
    }
    value_text, err_value, ok_value := emit_expr(e, value)
    if !ok_value {
        return "", err_value, false
    }
    return emit_type_conversion_text(type_text, value_text), {}, true
}

generic_type_constructor_call_candidate :: proc(head: CST_Form) -> bool {
    if head.kind != .Symbol || len(head.text) == 0 {
        return false
    }
    if head.text[0] >= 'A' && head.text[0] <= 'Z' {
        return true
    }
    dot := strings.last_index(head.text, ".")
    return dot >= 0 && dot+1 < len(head.text) && head.text[dot+1] >= 'A' && head.text[dot+1] <= 'Z'
}

emit_generic_type_constructor_call :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    if len(form.items) < 3 || !generic_type_constructor_call_candidate(form.items[0]) {
        return "", Compile_Error{}, false
    }
    if _, ok_expected := imported_odin_proc_arg_type(e, map_name(form.items[0].text), 0); ok_expected {
        return "", Compile_Error{}, false
    }

    value := form.items[len(form.items)-1]
    if value.kind != .Vector && value.kind != .Brace {
        return "", Compile_Error{}, false
    }

    type_form := CST_Form{
        kind  = .List,
        span  = form.span,
        items = make([dynamic]CST_Form, 0, len(form.items)),
    }
    append(&type_form.items, CST_Form{kind = .Symbol, text = "typeid", span = form.items[0].span})
    for item in form.items[:len(form.items)-1] {
        append(&type_form.items, item)
    }

    result, err, ok := emit_type_application_expr(e, type_form, form.items[len(form.items)-1:], form.span)
    delete(type_form.items)
    return result, err, ok
}

emit_expr :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    #partial switch form.kind {
    case .String:
        return emit_string_literal_text(form), {}, true
    case .Regex:
        return emit_regex_literal_text(form), {}, true
    case .Number:
        return form.text, {}, true
    case .Bool:
        return form.text, {}, true
    case .Nil:
        return form.text, {}, true
    case .Symbol:
        if len(form.text) > 1 && form.text[len(form.text)-1] == ':' {
            return "", Compile_Error{
                message = "suffix `:` is reserved for type annotations; use a prefix keyword such as :name for data",
                span = form.span,
            }, false
        }
        if dot := strings.index(form.text, "."); dot > 0 && dot+1 < len(form.text) {
            root := map_name(form.text[:dot])
            if _, local := lookup_local_type(e, root); !local {
                field_path := map_value_path(form.text[dot+1:], field = true)
                if name_in_list(e.repl_var_names, root) {
                    return fmt.tprintf("((%s())^).%s", root, field_path), {}, true
                }
                if name_in_list(e.repl_value_names, root) {
                    return fmt.tprintf("(%s()).%s", root, field_path), {}, true
                }
            }
        }
        if len(form.text) > 1 && form.text[0] == '&' {
            target := map_name(form.text[1:])
            if name_in_list(e.repl_var_names, target) {
                if _, local := lookup_local_type(e, target); !local {
                    return fmt.tprintf("%s()", target), {}, true
                }
            }
            return addr_expr_text(target), {}, true
        }
        if symbol_is_simple_deref_suffix(form.text) {
            return deref_expr_text(map_name(form.text[:len(form.text)-1])), {}, true
        }
        name := map_value_path(form.text)
        when STANDARD_PROTOCOLS {
            if op := operation_contract(e, name); op != nil && op.user_method {
                return "", Compile_Error{message = "use a direct method call or a static callback with a known input type", span = form.span}, false
            }
        }
        if _, transform := find_transform_decl(e, name); transform {
            if _, local := lookup_local_type(e, name); !local {
                return "", transform_runtime_error(form), false
            }
        }
        if name_in_list(e.repl_var_names, name) {
            if _, local := lookup_local_type(e, name); !local {
                return deref_expr_text(fmt.tprintf("%s()", name)), {}, true
            }
        }
        if name_in_list(e.repl_value_names, name) {
            if _, local := lookup_local_type(e, name); !local {
                return fmt.tprintf("%s()", name), {}, true
            }
        }
        return name, {}, true
    case .Keyword:
        return keyword_literal_text(e, form.text), {}, true
    case .List:
        if len(form.items) == 0 {
            return "", Compile_Error{message = "empty list expression", span = form.span}, false
        }
        if form.items[0].kind == .Symbol &&
           len(form.items[0].text) > 0 &&
           form.items[0].text[0] == '#' &&
           !strings.has_prefix(form.items[0].text, "#soa[") &&
           !strings.has_prefix(form.items[0].text, "#simd[") {
            return emit_directive_expr(e, form)
        }
        if is_symbol(form.items[0], "proc") {
            return "", Compile_Error{message = "`proc` has been removed; use `fn` for function literals and function types, or `defn` for named functions", span = form.items[0].span}, false
        }
        if is_symbol(form.items[0], "quote") {
            return emit_quoted_data_expr(e, form)
        }
        if is_symbol(form.items[0], "quasiquote") {
            return emit_runtime_data_quasiquote_expr(e, form)
        }
        if head, ok_statement := form_head_is_statement_only(form); ok_statement {
            return "", Compile_Error{message = fmt.tprintf("%s is a statement and cannot be used as an expression", display_head_name(head)), span = form.items[0].span}, false
        }
        if is_symbol(form.items[0], "if") {
            return emit_if_expr(e, form)
        }
        if is_symbol(form.items[0], "let") || form_head_is_do(form) {
            return emit_block_expr(e, form)
        }
        if form_head_is_allocator_scope(form) {
            return emit_block_expr(e, form)
        }
        if form_head_is_case(form) {
            return emit_case_expr(e, form)
        }
        if form_head_is_match(form) {
            return emit_block_expr(e, form)
        }
        if is_symbol(form.items[0], "fn") {
            return emit_proc_literal_expr(e, form)
        }
        if is_symbol(form.items[0], "__kvist_field") {
            if len(form.items) != 3 || form.items[2].kind != .Symbol {
                return "", Compile_Error{message = "field access expects receiver and field", span = form.span}, false
            }
            receiver, err_receiver, ok_receiver := emit_expr(e, form.items[1])
            if !ok_receiver {
                return "", err_receiver, false
            }
            return fmt.tprintf("%s.%s", receiver, map_name(form.items[2].text)), {}, true
        }
        if is_symbol(form.items[0], "__kvist_index") {
            if len(form.items) != 3 {
                return "", Compile_Error{message = "index expression expects target and index", span = form.span}, false
            }
            target, err_target, ok_target := emit_expr(e, form.items[1])
            if !ok_target {
                return "", err_target, false
            }
            index, err_index, ok_index := emit_expr(e, form.items[2])
            if !ok_index {
                return "", err_index, false
            }
            if native_split_projection(e, form) { return emit_split_projection(e, target, index), {}, true }
            return fmt.tprintf("(%s)[%s]", target, index), {}, true
        }
        if is_symbol(form.items[0], "__kvist_slice") {
            if len(form.items) != 4 {
                return "", Compile_Error{message = "slice expression expects target, start, and end", span = form.span}, false
            }
            target, err_target, ok_target := emit_expr(e, form.items[1])
            if !ok_target {
                return "", err_target, false
            }
            if err, invalid := slice_parameter_error(e, form.items[1]); invalid { return "", err, false }
            start_omitted := form_is_omitted_slice_bound(form.items[2])
            end_omitted := form_is_omitted_slice_bound(form.items[3])
            if value, literal := slice_literal_target(form.items[1], target, start_omitted && end_omitted); literal {
                if start_omitted && end_omitted { return value, {}, true }
                target = value
            }
            if start_omitted && end_omitted {
                return fmt.tprintf("(%s)[:]", target), {}, true
            }
            if start_omitted {
                end, err_end, ok_end := emit_expr(e, form.items[3])
                if !ok_end {
                    return "", err_end, false
                }
                return fmt.tprintf("(%s)[:%s]", target, end), {}, true
            }
            start, err_start, ok_start := emit_expr(e, form.items[2])
            if !ok_start {
                return "", err_start, false
            }
            if end_omitted {
                return fmt.tprintf("(%s)[%s:]", target, start), {}, true
            }
            end, err_end, ok_end := emit_expr(e, form.items[3])
            if !ok_end {
                return "", err_end, false
            }
            return fmt.tprintf("(%s)[%s:%s]", target, start, end), {}, true
        }
        if is_symbol(form.items[0], "odin") {
            if len(form.items) != 2 || form.items[1].kind != .String {
                return "", Compile_Error{message = "odin expects one string literal", span = form.span}, false
            }
            return unquote_string(form.items[1].text), {}, true
        }
        if is_symbol(form.items[0], "odin-infix") {
            return emit_odin_infix_expr(e, form)
        }
        if is_symbol(form.items[0], "odin-prefix") {
            return emit_odin_prefix_expr(e, form)
        }
        if EXPERIMENTAL_EXTENSIONS && is_symbol(form.items[0], "experimental-implementation") {
            return emit_implementation(e, form)
        }
        if is_symbol(form.items[0], "odin-call") {
            return emit_odin_call_expr(e, form)
        }
        if is_symbol(form.items[0], "type") {
            return emit_runtime_type_expr(e, form)
        }
        if is_symbol(form.items[0], "typeid") {
            type_text, err_type, ok_type := parse_type_text(form)
            if !ok_type {
                return "", err_type, false
            }
            return type_text, {}, true
        }
        _, local_data_struct := find_struct_decl(e, "Data")
        if is_symbol(form.items[0], "Data") && !local_data_struct {
            if len(form.items) != 2 {
                return "", Compile_Error{message = "Data conversion expects one value", span = form.span}, false
            }
            value, _, err_value, ok_value :=
                emit_contextual_data_value(e, form.items[1])
            return value, err_value, ok_value
        }
        if form.items[0].kind == .Keyword {
            if len(form.items) != 2 && len(form.items) != 3 {
                return "", Compile_Error{message = "keyword invocation expects map and optional fallback", span = form.span}, false
            }
            fallback: ^CST_Form
            if len(form.items) == 3 {
                fallback = &form.items[2]
            }
            return emit_data_callable_lookup(e, form.items[1], form.items[0], fallback, form.span)
        }
        if form.items[0].kind != .Symbol {
            return emit_type_application_expr(e, form.items[0], form.items[1:], form.span)
        }
        return emit_call_like(e, form)
    case .Vector, .Brace, .Set:
        return emit_inferred_literal(e, form)
    }
    return "", Compile_Error{message = "unsupported expression", span = form.span}, false
}

// Odin cannot reslice a constant slice literal. Pass the descriptor by
// value so the backing storage is created in the calling scope. Keep
// evaluation inline, including in short-circuit and repeated expressions.
slice_literal_target :: proc(input: CST_Form, target: string, full: bool) -> (string, bool) {
    if input.kind != .List || len(input.items) != 2 || input.items[1].kind != .Vector ||
       input.items[0].kind != .Symbol || !type_text_is_slice(input.items[0].text) {
        return target, false
    }
    if full { return target, true }
    ty, _, ok := parse_type_text(input.items[0])
    if !ok { return target, false }
    defer delete(ty)
    return fmt.tprintf("(proc(xs: %s) -> %s {{ return xs }})(%s)", ty, ty, target), true
}
