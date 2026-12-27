package kvist

import "core:fmt"
import "core:strings"

// The installed Reducible protocol is the authority for push-only inputs.
// Keep cursor and native loops ahead of this fallback. Sharing an operation
// with another protocol does not implicitly adopt Reducible.
transform_reduction_member :: proc(e: ^Emitter, ty: string) -> ^Operation_Member {
    when CORE_COLLECTIONS {
        ensure_emitter_indexes(e)
        return installed_core_member(e, e.core_reducible, ty)
    }
    return nil
}

Reduction_Consumer :: struct {
    kind: enum {Fold, Collect, Append},
    reducer: CST_Form,
    init, target, result_ty: string,
    output: Transform_Into_Output,
}

// Keep all mutable storage in the caller of reduce-step. In particular,
// distinct's deferred cleanup must see the final array after any growth.
reduction_state_type :: proc(e: ^Emitter, step: Transform_Step) -> string {
    #partial switch step.kind {
    case .Distinct, .Distinct_By: return "[dynamic]Data"
    case .Drop_While: return "bool"
    case .Take, .Drop:
        if ty, known := obvious_form_type(e, step.callback); known { return ty }
    }
    return "int"
}

// The same step emitter drives iterator loops and reduction callbacks.
// Only the terminal actions differ. A quota reached before a downstream
// rejection still has to signal done to the caller on that very item.
emit_reduction_transform :: proc(
    e: ^Emitter, member: ^Operation_Member, source, transform: CST_Form, sink: Reduction_Consumer,
) -> (string, Compile_Error, bool) {
    source_text, source_err, ok := emit_expr(e, source)
    if !ok { return "", source_err, false }
    steps, steps_err, valid := parse_transform_steps(e, transform)
    if !valid { return "", steps_err, false }
    defer delete(steps)
    captures, capture_err, captured := transform_step_capture_params(e, steps[:])
    if !captured { return "", capture_err, false }
    defer delete(captures)
    if sink.kind == .Fold {
        extra, err, found := transform_fn_capture_params(e, sink.reducer)
        if !found { return "", err, false }
        defer delete(extra)
        for c in extra { append_capture_param_unique(&captures, c) }
    }

    b := strings.builder_make()
    defer strings.builder_destroy(&b)
    args, params, fields, values: [dynamic]string
    defer delete(args)
    defer delete(params)
    defer delete(fields)
    defer delete(values)
    result_ty := sink.result_ty
    storage_ty := result_ty
    // Captured names become parameters of this procedure. A user's
    // kvist-source (or kvist-step, etc.) must keep its lexical binding.
    body := []CST_Form{transform, sink.reducer}
    source_name := transform_item_name(e, nil, body, "source")
    init_name := transform_item_name(e, nil, body, "init")
    state := transform_item_name(e, nil, body, "state")
    state_ty := transform_item_name(e, nil, body, "state_type")
    callback := transform_item_name(e, nil, body, "step")
    out := transform_item_name(e, nil, body, "out")
    if sink.kind == .Append {
        append(&params, fmt.tprintf("%s: ^%s", out, result_ty))
        append(&args, address_of_expr_text(sink.target))
    }
    for c, i in captures {
        append(&params, fmt.tprintf("%s: %s", c.name, c.ty))
        append(&args, c.name)
        append(&fields, fmt.tprintf("capture_%d: %s", i, c.ty))
        append(&values, c.name)
    }
    append(&params, fmt.tprintf("%s: %s", source_name, member.receiver))
    append(&args, source_text)
    switch sink.kind {
    case .Fold:
        append(&params, fmt.tprintf("%s: %s", init_name, result_ty))
        append(&args, sink.init)
        out = transform_item_name(e, nil, body, "acc")
    case .Collect:
        result_ty = sink.output.output_ty
        storage_ty = "[dynamic]Data" if sink.output.kind == .Data_Vector else result_ty
    case .Append:
    }
    returns := "" if sink.kind == .Append else fmt.tprintf(" -> %s", result_ty)
    fmt.sbprintf(&b, "(proc(%s)%s {{\n", strings.join(params[:], ", "), returns)
    if err, ready := emit_transform_state_prelude(e, &b, steps[:], 1); !ready { return "", err, false }
    if sink.kind == .Fold {
        fmt.sbprintf(&b, "    %s := %s\n", out, init_name)
    } else if sink.kind == .Collect {
        fmt.sbprintf(&b, "    %s := %s\n", out, transform_into_make_text(sink.output, "0"))
        if sink.output.kind == .Data_Vector {
            mark_data_type(e)
            fmt.sbprintf(&b, "    defer {{ for kvist_value in %s {{ kvist_data_release(kvist_value) }}; delete(%s) }}\n", out, out)
        }
    }
    append(&fields, fmt.tprintf("result: ^%s", storage_ty))
    append(&values, out if sink.kind == .Append else fmt.tprintf("&%s", out))
    guard := transform_quota_condition(steps[:])
    ctx := transform_item_name(e, nil, body, "context")
    item := transform_item_name(e, {ctx}, body)
    for &step, i in steps {
        if step.state_name == "" { continue }
        append(&fields, fmt.tprintf("step_%d: ^%s", i, reduction_state_type(e, step)))
        append(&values, fmt.tprintf("&%s", step.state_name))
        step.state_name = fmt.tprintf("%s.step_%d^", ctx, i)
    }
    fmt.sbprintf(&b, "    %s :: struct {{ %s }}\n", state_ty, strings.join(fields[:], ", "))
    fmt.sbprintf(&b, "    %s :: proc(%s: ^%s, %s: %s) -> (^%s, bool) {{\n", callback, ctx, state_ty, item, member.item, state_ty)
    for c, i in captures { fmt.sbprintf(&b, "        %s := %s.capture_%d\n", c.name, ctx, i) }
    stop := fmt.tprintf("return %s, true", ctx)
    quota := transform_quota_condition(steps[:])
    next := fmt.tprintf("return %s, %s", ctx, quota if quota != "" else "false")
    value, ty, close, err, emitted := emit_transform_pipeline_body(e, &b, steps[:], item, member.item, 2, stop, next)
    if !emitted { return "", err, false }
    result := fmt.tprintf("%s.result^", ctx)
    if sink.kind == .Fold {
        // A reducer can unconditionally return reduced. With no enclosing
        // filter or inner loop, use one tail return even on that path.
        on_reduced := stop
        if close == 0 && form_contains_reduced(sink.reducer) {
            done := transform_item_name(e, nil, body, "done")
            fmt.sbprintf(&b, "        %s := false\n", done)
            on_reduced = fmt.tprintf("%s = true", done)
            next = fmt.tprintf("return %s, %s", ctx, done)
            if quota != "" { next = fmt.tprintf("%s || (%s)", next, quota) }
        }
        update, issue, reduced := transform_reduce_update_text(e, sink.reducer, result, result_ty, value, ty, on_reduced)
        if !reduced { return "", issue, false }
        write_transform_reduce_text(&b, 2+close, update)
    } else {
        spec := sink.output
        if sink.kind == .Append { spec, _, _ = transform_into_output_spec(result_ty) }
        if !transform_into_output_accepts_value(spec, ty) {
            return "", {message = fmt.tprintf("into transform output value type is %s, but pipeline produces %s", transform_into_output_value_description(spec), ty), span = transform.span}, false
        }
        emit_transform_into_output_write(&b, 2+close, spec, value, result)
    }
    emit_transform_closers(&b, 2+close, close)
    fmt.sbprintf(&b, "        %s\n    }}\n", next)
    fmt.sbprintf(&b, "    %s := %s{{%s}}\n", state, state_ty, strings.join(values[:], ", "))
    if guard != "" { fmt.sbprintf(&b, "    if !(%s) {{\n    ", guard) }
    fmt.sbprintf(&b, "    _ = %s(%s, &%s, %s)\n", member.name, callback, state, source_name)
    if guard != "" { strings.write_string(&b, "    }\n") }
    if sink.kind != .Append {
        if sink.kind == .Collect { out = transform_into_finalize_text(sink.output, out) }
        fmt.sbprintf(&b, "    return %s\n", out)
    }
    strings.write_string(&b, "})")
    return emit_call_text(strings.to_string(b), args[:]), {}, true
}
