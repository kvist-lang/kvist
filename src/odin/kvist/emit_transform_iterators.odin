package kvist

import "core:fmt"
import "core:strings"

Reduction_Iterator :: struct {
    source: ^Source_Decl,
    args: []string,
}

// Pass each argument once, in source order. The cursor itself belongs
// inside the generated procedure, where its address and lifetime are stable.
reduction_iterator_call :: proc(
    e: ^Emitter, iterator: Reduction_Iterator, item_ty: string, body: []CST_Form,
    params, args: ^[dynamic]string,
) -> string {
    source := iterator.source
    names: [dynamic]string
    defer delete(names)
    for param, i in source.params {
        name := transform_item_name(e, nil, body, fmt.tprintf("source_arg_%d", i+1))
        ty := source_param_type_for_item(param.ty, source.item_ty, item_ty)
        append(params, fmt.tprintf("%s: %s", name, ty))
        append(args, iterator.args[i])
        append(&names, name)
    }
    return source_call_text(e, source, names[:])
}

emit_reduction_iterator_open :: proc(b: ^strings.Builder, source: ^Source_Decl, name, call: string) {
    fmt.sbprintf(b, "    %s := %s\n", name, call)
    if source.has_dispose { fmt.sbprintf(b, "    defer %s(&%s)\n", source.dispose_name, name) }
}

// Direct loops check their quota before every pull. A reduction checks
// it on entry and then stops through the step callback on the last item.
emit_iterator_pull_loop :: proc(
    b: ^strings.Builder, source: ^Source_Decl, name, item, ok: string, guard := "",
) {
    strings.write_string(b, "    for {\n")
    if guard != "" { fmt.sbprintf(b, "        %s\n", guard) }
    fmt.sbprintf(b, "        %s, %s := %s(&%s)\n", item, ok, source.next_name, name)
    fmt.sbprintf(b, "        if !%s {{\n            break\n        }}\n", ok)
}

// Consumers supply their terminal action. Source selection, specialization
// and early termination use the same traversal for all three operations.
emit_transform_traversal :: proc(
    e: ^Emitter, form: CST_Form, layout: Transform_Call_Layout, sink: Reduction_Consumer,
) -> (string, Compile_Error, bool) {
    input, transform := form.items[layout.source], form.items[layout.transform]
    src: Reduction_Source
    iterator_args: [dynamic]string
    defer delete(iterator_args)
    member: ^Operation_Member
    if call, cursor, found := iteration_source(e, input); found {
        state, issue, known := source_state_type(e, cursor)
        if !known { return "", issue, false }
        if err, ok := validate_source_protocol(e, cursor, state, call.span); !ok { return "", err, false }
        item, item_err, typed := source_call_item_type(e, cursor, call)
        if !typed { return "", item_err, false }
        args, arg_err, ready := source_call_arg_texts(e, cursor, call, item)
        iterator_args = args
        if !ready { return "", arg_err, false }
        src.item, src.iterator = item, {cursor, args[:]}
        if e.call_inspection != nil { inspect_call_use(e, form.span, "implementation", cursor.name, "iterator") }
    } else if form_is_transform_loop_call(input) {
        loop, issue, valid := transform_loop_source(e, input)
        if !valid { return "", issue, false }
        src = {item = loop.item_ty, ty = loop.source_ty, text = loop.source_text, loop = loop}
    } else {
        label := "transduce"
        if sink.kind == .Collect { label = "into transform" }
        if sink.kind == .Append { label = "into! transform" }
        ty, known := obvious_form_type(e, input)
        if !known {
            return "", {message = fmt.tprintf("%s expects a source with an obvious collection type; bind or annotate it first", label), span = input.span}, false
        }
        item, native := transform_source_value_type(ty)
        if !native {
            member = transform_reduction_member(e, ty)
            if member == nil {
                return "", {message = fmt.tprintf("%s expects slice, array, or map source, got %s", label, ty), span = input.span}, false
            }
            if e.call_inspection != nil { inspect_call_use(e, form.span, "implementation", member.name, "Reducible") }
            src.adapter, item, ty = member.name, member.item, member.receiver
        }
        text, issue, valid := emit_expr(e, input)
        if !valid { return "", issue, false }
        src.ty, src.item, src.text = ty, item, text
    }
    steps, issue, parsed := parse_transform_steps(e, transform)
    defer delete(steps)
    if !parsed { return "", issue, false }
    if member != nil {
        if err := scratch_transform_error(e, member, steps[:], sink, transform); err.message != "" { return "", err, false }
    } else if has_library_stage(steps[:]) || has_reducible_mapcat(e, steps[:], src.item) {
        if src.iterator.source != nil {
            // A cursor may reuse storage on every pull, even without dispose.
            if !type_text_is_plain_value(e, src.item) {
                if err := borrowed_transform_error(e, steps[:], sink, transform, src.item); err.message != "" { return "", err, false }
            }
        } else if has_library_stage(steps[:]) && (src.loop.item_text != "" ||
                  !(type_text_is_slice_or_fixed_array(src.ty) || type_text_is_dynamic_array(src.ty))) {
            return "", unsupported_library_source(transform.span), false
        }
    } else {
        if src.iterator.source != nil && sink.kind == .Collect && sink.output.kind != .Dynamic_Array {
            return "", {message = "into transform over defiter sources currently expects a dynamic array output type", span = form.items[layout.target].span}, false
        }
        return emit_direct_transform(e, form, src, steps[:], sink)
    }
    return emit_prepared_reduction(e, src, transform, sink, steps[:])
}

// Native collections and cursors use a direct loop when no step needs
// a push boundary. The terminal action is independent of the loop shape.
emit_direct_transform :: proc(
    e: ^Emitter, form: CST_Form, src: Reduction_Source,
    steps: []Transform_Step, sink: Reduction_Consumer,
) -> (string, Compile_Error, bool) {
    captures, capture_err, captured := transform_consumer_captures(e, steps, sink)
    defer delete(captures)
    if !captured { return "", capture_err, false }
    b := strings.builder_make()
    defer strings.builder_destroy(&b)
    params, args: [dynamic]string
    defer delete(params)
    defer delete(args)
    body := []CST_Form{form}
    name := transform_item_name(e, nil, body, "source")
    out := transform_item_name(e, nil, body, "acc" if sink.kind == .Fold else "out")
    seed_name := transform_seed_parameter(e, sink.output, &params, &args)
    if sink.kind == .Append {
        append(&params, fmt.tprintf("%s: ^%s", out, sink.result_ty))
        append(&args, address_of_expr_text(sink.target))
    }
    for c in captures {
        append(&params, fmt.tprintf("%s: %s", c.name, c.ty))
        append(&args, c.name)
    }
    cursor := src.iterator.source
    open_call := ""
    if cursor != nil {
        open_call = reduction_iterator_call(e, src.iterator, src.item, body, &params, &args)
    } else {
        append(&params, fmt.tprintf("%s: %s", name, src.ty))
        append(&args, src.text)
    }
    returns, stop, init := "", "return", ""
    switch sink.kind {
    case .Fold:
        init = transform_item_name(e, nil, body, "init")
        append(&params, fmt.tprintf("%s: %s", init, sink.result_ty))
        append(&args, sink.init)
        returns = fmt.tprintf(" -> %s", sink.result_ty)
        stop = fmt.tprintf("return %s", out)
    case .Collect:
        returns = fmt.tprintf(" -> %s", sink.result_ty)
        stop = fmt.tprintf("return %s", transform_into_finalize_text(sink.output, out))
    case .Append:
    }
    param_list := strings.join(params[:], ", ", context.allocator)
    defer delete(param_list)
    fmt.sbprintf(&b, "(proc(%s)%s {{\n", param_list, returns)
    if cursor != nil { emit_reduction_iterator_open(&b, cursor, name, open_call) }
    if sink.kind == .Fold { fmt.sbprintf(&b, "    %s := %s\n", out, init) }
    if err, ok := emit_transform_state_prelude(e, &b, steps, 1, src.item); !ok { return "", err, false }
    if sink.kind == .Collect {
        capacity := "" if cursor != nil else transform_output_capacity_text(name, src.ty, steps)
        emit_transform_output_init(e, &b, sink.output, out, seed_name, capacity)
    }
    item := ""
    if cursor != nil {
        item = transform_item_name(e, nil, body)
        ok := transform_item_name(e, nil, body, "source_ok")
        emit_iterator_pull_loop(&b, cursor, name, item, ok, transform_pull_guard(steps))
    } else {
        item = emit_transform_collection_open(e, &b, src.ty, src.loop.item_text != "", src.loop, steps, name)
    }
    value, ty, close, issue, emitted := emit_transform_pipeline_body(e, &b, steps, item, src.item, 2, stop, fold = sink)
    if !emitted { return "", issue, false }
    if sink.kind == .Fold {
        update, err, ok := transform_reduce_update_text(e, sink.reducer, out, sink.result_ty, value, ty)
        if !ok { return "", err, false }
        write_transform_reduce_text(&b, 2+close, update)
    } else {
        if !transform_into_output_accepts_value(e, sink.output, ty) {
            if sink.kind == .Append {
                return "", {message = fmt.tprintf("into! transform target element type is %s, but pipeline produces %s", sink.output.value_ty, ty), span = form.items[1].span}, false
            }
            return "", {message = fmt.tprintf("into transform output value type is %s, but pipeline produces %s", transform_into_output_value_description(sink.output), ty), span = form.items[1].span}, false
        }
        if sink.kind == .Append {
            append_indent(&b, 2+close)
            emit_transform_array_append(&b, out, value, sink.output.value_ty)
        } else {
            emit_transform_into_output_write(&b, 2+close, sink.output, value, out)
        }
    }
    emit_transform_closers(&b, 2+close, close)
    strings.write_string(&b, "    }\n")
    if sink.kind != .Append { fmt.sbprintf(&b, "    %s\n", stop) }
    strings.write_string(&b, "})")
    return emit_call_text(strings.to_string(b), args[:]), {}, true
}
