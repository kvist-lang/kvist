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

// Explicit defiter calls and protocol receivers resolve to the same cursor.
// Both backends validate and specialize it before choosing a traversal.
emit_transform_source_expr :: proc(
    e: ^Emitter, form, transform, source_form: CST_Form, source: ^Source_Decl, sink: Reduction_Consumer,
) -> (string, Compile_Error, bool) {
    state_ty, state_err, known := source_state_type(e, source)
    if !known { return "", state_err, false }
    if issue, valid := validate_source_protocol(e, source, state_ty, source_form.span); !valid { return "", issue, false }
    item_ty, item_err, typed := source_call_item_type(e, source, source_form)
    if !typed { return "", item_err, false }
    args, arg_err, ready := source_call_arg_texts(e, source, source_form, item_ty)
    defer delete(args)
    if !ready { return "", arg_err, false }
    steps, step_err, parsed := parse_transform_steps(e, transform)
    defer delete(steps)
    if !parsed { return "", step_err, false }
    if e.call_inspection != nil { inspect_call_use(e, form.span, "implementation", source.name, "iterator") }
    iterator := Reduction_Iterator{source, args[:]}
    if EXPERIMENTAL_EXTENSIONS && has_library_stage(steps[:]) {
        // A cursor may reuse the same storage on every pull, even when
        // the state itself needs no explicit disposal.
        if !type_text_is_plain_value(e, item_ty) {
            if err := borrowed_transform_error(e, steps[:], sink, transform); err.message != "" { return "", err, false }
        }
        return emit_prepared_reduction(e, {item = item_ty, iterator = iterator}, transform, sink, steps[:])
    }
    if sink.kind == .Collect && sink.output.kind != .Dynamic_Array {
        return "", {message = "into transform over defiter sources currently expects a dynamic array output type", span = form.items[1].span}, false
    }
    return emit_direct_iterator_transform(e, form, iterator, item_ty, steps[:], sink)
}

// Built-ins keep their direct loop. Only the terminal action differs
// between transduce, into and arr.into!.
emit_direct_iterator_transform :: proc(
    e: ^Emitter, form: CST_Form, iterator: Reduction_Iterator, item_ty: string,
    steps: []Transform_Step, sink: Reduction_Consumer,
) -> (string, Compile_Error, bool) {
    captures, capture_err, captured := transform_step_capture_params(e, steps)
    defer delete(captures)
    if !captured { return "", capture_err, false }
    if sink.kind == .Fold {
        extra, err, found := transform_fn_capture_params(e, sink.reducer)
        defer delete(extra)
        if !found { return "", err, false }
        for c in extra { append_capture_param_unique(&captures, c) }
    }
    b := strings.builder_make()
    defer strings.builder_destroy(&b)
    params, args: [dynamic]string
    defer delete(params)
    defer delete(args)
    body := []CST_Form{form}
    name := transform_item_name(e, nil, body, "source")
    out := transform_item_name(e, nil, body, "acc" if sink.kind == .Fold else "out")
    if sink.kind == .Append {
        append(&params, fmt.tprintf("%s: ^%s", out, sink.result_ty))
        append(&args, address_of_expr_text(sink.target))
    }
    for c in captures {
        append(&params, fmt.tprintf("%s: %s", c.name, c.ty))
        append(&args, c.name)
    }
    open_call := reduction_iterator_call(e, iterator, item_ty, body, &params, &args)
    returns, stop, init := "", "return", ""
    switch sink.kind {
    case .Fold:
        init = transform_item_name(e, nil, body, "init")
        append(&params, fmt.tprintf("%s: %s", init, sink.result_ty))
        append(&args, sink.init)
        returns = fmt.tprintf(" -> %s", sink.result_ty)
    case .Collect:
        returns = fmt.tprintf(" -> %s", sink.output.output_ty)
    case .Append:
    }
    if sink.kind != .Append { stop = fmt.tprintf("return %s", out) }
    param_list := strings.join(params[:], ", ", context.allocator)
    defer delete(param_list)
    fmt.sbprintf(&b, "(proc(%s)%s {{\n", param_list, returns)
    emit_reduction_iterator_open(&b, iterator.source, name, open_call)
    if sink.kind == .Fold { fmt.sbprintf(&b, "    %s := %s\n", out, init) }
    if sink.kind == .Collect { fmt.sbprintf(&b, "    %s := make(%s)\n", out, sink.output.output_ty) }
    if err, ok := emit_transform_state_prelude(e, &b, steps, 1, item_ty); !ok { return "", err, false }
    item := transform_item_name(e, nil, body)
    ok := transform_item_name(e, nil, body, "source_ok")
    emit_iterator_pull_loop(&b, iterator.source, name, item, ok, transform_pull_guard(steps))
    fold_ty := sink.result_ty if sink.kind == .Fold else ""
    value, ty, close, issue, emitted := emit_transform_pipeline_body(e, &b, steps, item, item_ty, 2, stop, fold_ty = fold_ty)
    if !emitted { return "", issue, false }
    if sink.kind == .Fold {
        update, err, ok := transform_reduce_update_text(e, sink.reducer, out, sink.result_ty, value, ty)
        if !ok { return "", err, false }
        write_transform_reduce_text(&b, 2+close, update)
    } else {
        expected, ptr, label := sink.output.value_ty, fmt.tprintf("&%s", out), "into transform output"
        if sink.kind == .Append {
            expected, _ = dynamic_array_element_type(sink.result_ty)
            ptr, label = out, "into! transform target"
        }
        if ty != expected {
            return "", {message = fmt.tprintf("%s element type is %s, but pipeline produces %s", label, expected, ty), span = form.items[1].span}, false
        }
        append_indent(&b, 2+close)
        emit_transform_array_append(&b, ptr, value, ty)
    }
    emit_transform_closers(&b, 2+close, close)
    strings.write_string(&b, "    }\n")
    if sink.kind != .Append { fmt.sbprintf(&b, "    %s\n", stop) }
    strings.write_string(&b, "})")
    return emit_call_text(strings.to_string(b), args[:]), {}, true
}
