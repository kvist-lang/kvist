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

// A native input or push adapter takes one typed value. A cursor
// instead opens from its own list of typed arguments inside the run.
Reduction_Source :: struct {
    item: string,
    ty, text, adapter: string,
    iterator: Reduction_Iterator,
    loop: Transform_Loop_Source,
}

Reduction_Consumer :: struct {
    kind: enum {Fold, Collect, Append},
    reducer: CST_Form,
    failures: []^Proc_Decl,
    init, target, result_ty: string,
    output: Transform_Into_Output,
}

transform_consumer_captures :: proc(
    e: ^Emitter, steps: []Transform_Step, sink: Reduction_Consumer,
) -> (captures: [dynamic]Param, err: Compile_Error, ok: bool) {
    captures, err, ok = transform_step_capture_params(e, steps)
    if !ok || sink.kind != .Fold { return }
    extra, issue, valid := transform_fn_capture_params(e, sink.reducer)
    defer delete(extra)
    if !valid { return captures, issue, false }
    for c in extra { append_capture_param_unique(&captures, c) }
    return
}

// Keep all mutable storage in the caller of reduce-step. In particular,
// distinct's deferred cleanup must see the final array after any growth.
reduction_state_type :: proc(e: ^Emitter, step: Transform_Step) -> string {
    #partial switch step.kind {
    case .Distinct, .Distinct_By:
        if step.key_ty != "" { return native_distinct_map_type(step.key_ty) }
        return "[dynamic]Data"
    case .Drop_While: return "bool"
    case .Take_Nth: return "[2]int"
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
    if err := scratch_transform_error(e, member, steps[:], sink, transform); err.message != "" { return "", err, false }
    input := Reduction_Source{item = member.item, ty = member.receiver, text = source_text, adapter = member.name}
    return emit_prepared_reduction(e, input, transform, sink, steps[:])
}

emit_prepared_reduction :: proc(
    e: ^Emitter, src: Reduction_Source, transform: CST_Form, consumer: Reduction_Consumer, steps: []Transform_Step,
) -> (string, Compile_Error, bool) {
    sink := consumer
    captures, capture_err, captured := transform_consumer_captures(e, steps[:], sink)
    defer delete(captures)
    if !captured { return "", capture_err, false }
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
    // Odin 2026-08 can conflate same-named local structs passed through
    // generic calls, even across packages. Give each layout its own name.
    e.temp_counter += 1
    // The literal prefix is the emitted package ID, empty for flat output.
    stem := fmt.tprintf("state_type_%d", e.temp_counter)
    if e.data_literal_prefix != "" {
        stem = fmt.tprintf("%s_%s", stem, e.data_literal_prefix)
    }
    state_ty := transform_item_name(e, nil, body, stem)
    callback := transform_item_name(e, nil, body, "step")
    out := transform_item_name(e, nil, body, "out")
    seed_name := transform_seed_parameter(e, sink.output, &params, &args)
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
    open_call := ""
    if src.iterator.source != nil {
        open_call = reduction_iterator_call(e, src.iterator, src.item, body, &params, &args)
    } else {
        append(&params, fmt.tprintf("%s: %s", source_name, src.ty))
        append(&args, src.text)
    }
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
    // Open before the demand guard. Stage defers registered below run
    // first, so the cursor is still alive through finish and close.
    if source := src.iterator.source; source != nil {
        emit_reduction_iterator_open(&b, source, source_name, open_call)
    }
    if err, ready := emit_transform_state_prelude(e, &b, steps[:], 1, src.item); !ready { return "", err, false }
    if sink.kind == .Fold {
        fmt.sbprintf(&b, "    %s := %s\n", out, init_name)
    } else if sink.kind == .Collect {
        emit_transform_output_init(e, &b, sink.output, out, seed_name, "0")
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
    stages: [dynamic]Library_Stage
    defer delete(stages)
    for &step, i in steps {
        if step.kind == .Library {
            stage, err := library_stage_decl(e, step, steps[i+1:], sink, transform.span)
            if err.message != "" { return "", err, false }
            stage.position = i
            stage.next = transform_temp_name(e)
            append(&stages, stage)
            append(&fields, fmt.tprintf("stage_%d: %s", i, stage.state))
            append(&values, "{}")
            continue
        }
        if step.state_name == "" { continue }
        append(&fields, fmt.tprintf("step_%d: ^%s", i, reduction_state_type(e, step)))
        append(&values, fmt.tprintf("&%s", step.state_name))
        step.state_name = fmt.tprintf("%s.step_%d^", ctx, i)
    }
    for &stage in stages {
        if stage.error_ty == "" { continue }
        if issue := resolve_library_failure(&stage, sink.failures, len(stages)+1, steps[stage.position].span); issue.message != "" {
            return "", issue, false
        }
    }
    track_stop := len(stages) > 0 || has_mapcat(steps)
    if track_stop {
        append(&fields, "stopped: int")
        append(&values, "0")
    }
    fmt.sbprintf(&b, "    %s :: struct {{ %s }}\n", state_ty, strings.join(fields[:], ", "))
    // Each library boundary splits the built-in pipeline into two typed
    // callbacks. A final offer enters exactly the same suffix as a full one.
    // Declare each callee before its caller. Odin can otherwise see an
    // incomplete signature when checking nested procedures in parallel.
    for index := len(stages); index >= 0; index -= 1 {
        first, last := 0, len(steps)
        input, name := src.item, callback
        if index > 0 {
            prev := stages[index-1]
            first, input, name = prev.position+1, prev.output, prev.next
        }
        boundary: ^Library_Stage
        if index < len(stages) {
            boundary = &stages[index]
            last = boundary.position
            if boundary.emit != "" { emit_library_continuation(&b, boundary^, index+1, state_ty) }
        }
        level := index+1 if track_stop else 0
        if problem := emit_reduction_segment(e, &b, steps[first:last], name, ctx, state_ty, item, input, captures[:],
                                              sink, result_ty, transform, boundary, level); problem.message != "" {
            return "", problem, false
        }
    }
    fmt.sbprintf(&b, "    %s := %s{{%s}}\n", state, state_ty, strings.join(values[:], ", "))
    if guard != "" { fmt.sbprintf(&b, "    if !(%s) {{\n    ", guard) }
    for stage in stages {
        slot := fmt.tprintf("%s.stage_%d", state, stage.position)
        fmt.sbprintf(&b, "    %s = %s(%s)\n    defer %s(&%s)\n", slot, stage.start,
                     steps[stage.position].state_name, stage.close, slot)
    }
    if src.adapter == "" {
        if source := src.iterator.source; source != nil {
            ok := transform_item_name(e, nil, body, "source_ok")
            emit_iterator_pull_loop(&b, source, source_name, item, ok)
        } else if src.loop.item_text != "" {
            fmt.sbprintf(&b, "    for %s, %s in %s {{\n", src.loop.key_name, src.loop.value_name, source_name)
            fmt.sbprintf(&b, "        %s := %s\n", item, src.loop.item_text)
        } else {
            fmt.sbprintf(&b, "    %s\n", transform_source_loop_header(src.ty, source_name, "", item))
        }
        done := transform_temp_name(e)
        fmt.sbprintf(&b, "        _, %s := %s(&%s, %s)\n        if %s {{ break }}\n    }}\n", done, callback, state, item, done)
    } else {
        fmt.sbprintf(&b, "    _ = %s(%s, &%s, %s)\n", src.adapter, callback, state, source_name)
    }
    // A stop in segment k cancels offers from earlier stages. Stages at
    // and after k can still hold partial results. Their final offers may
    // move the stop downstream again. Deferred closes run in reverse.
    for stage, index in stages {
        fmt.sbprintf(&b, "    if %s.stopped <= %d {{\n", state, index+1)
        if stage.emit != "" {
            status := ""
            if stage.fail != "" { status = transform_temp_name(e) }
            strings.write_string(&b, "        ")
            if status != "" { fmt.sbprintf(&b, "%s := ", status) }
            fmt.sbprintf(&b, "%s(&%s.stage_%d, &%s, %s)\n", stage.finish, state, stage.position, state, stage.emit)
            if status != "" {
                append_indent(&b, 2)
                guard := fmt.tprintf("%s.stopped <= %d && ", state, index+1)
                emit_library_failure(&b, stage, state, status, guard, 2, true)
                strings.write_byte(&b, '\n')
            }
        } else {
            call := fmt.tprintf("%s(&%s.stage_%d)", stage.finish, state, stage.position)
            emit_library_offer(e, &b, stage, call, state, 2, true)
        }
        strings.write_string(&b, "    }\n")
    }
    if guard != "" { strings.write_string(&b, "    }\n") }
    if sink.kind != .Append {
        if sink.kind == .Collect { out = transform_into_finalize_text(sink.output, out) }
        fmt.sbprintf(&b, "    return %s\n", out)
    }
    strings.write_string(&b, "})")
    return emit_call_text(strings.to_string(b), args[:]), {}, true
}

reduction_segment_return :: proc(ctx, condition, stop: string, level: int) -> string {
    if condition == "" { return fmt.tprintf("return %s, false", ctx) }
    if level == 0 { return fmt.tprintf("return %s, %s", ctx, condition) }
    return fmt.tprintf("if %s {{ %s }}; return %s, false", condition, stop, ctx)
}

emit_reduction_segment :: proc(
    e: ^Emitter, target: ^strings.Builder, steps: []Transform_Step,
    callback, ctx, state_ty, item, input: string, captures: []Param,
    sink: Reduction_Consumer, result_ty: string, transform: CST_Form,
    boundary: ^Library_Stage, level: int,
) -> Compile_Error {
    // Emit an inner callback before the enclosing procedure that uses it.
    prefix := strings.builder_make()
    defer strings.builder_destroy(&prefix)
    b := &prefix
    fmt.sbprintf(b, "    %s :: proc(%s: ^%s, %s: %s) -> (^%s, bool) {{\n", callback, ctx, state_ty, item, input, state_ty)
    for c, i in captures { fmt.sbprintf(b, "        %s := %s.capture_%d\n", c.name, ctx, i) }
    stop := fmt.tprintf("return %s, true", ctx)
    if level > 0 { stop = fmt.tprintf("%s.stopped = %d; %s", ctx, level, stop) }
    quota := transform_quota_condition(steps[:])
    next := reduction_segment_return(ctx, quota, stop, level)
    fold := sink if boundary == nil else Reduction_Consumer{}
    expansion: Mapcat_Expansion
    value, ty, close, err, emitted := emit_transform_pipeline_body(e, b, steps[:], item, input, 2, stop, next, fold, expansion = &expansion)
    if !emitted { return err }
    result := fmt.tprintf("%s.result^", ctx)
    if inner := expansion.member; inner != nil {
        step := steps[expansion.position]
        rest := steps[expansion.position+1:]
        if issue := scratch_transform_error(e, inner, rest, sink, step.callback); issue.message != "" { return issue }
        if e.call_inspection != nil { inspect_call_use(e, step.span, "implementation", inner.name, "Reducible") }
        offer := transform_temp_name(e)
        if issue := emit_reduction_segment(e, target, rest, offer, ctx, state_ty, item, inner.item, captures,
                                           sink, result_ty, transform, boundary, level); issue.message != "" { return issue }
        append_indent(b, 2+close)
        fmt.sbprintf(b, "_ = %s(%s, %s, %s)\n", inner.name, offer, ctx, value)
        append_indent(b, 2+close)
        fmt.sbprintf(b, "if %s.stopped >= %d {{ return %s, true }}\n", ctx, level, ctx)
    } else if boundary != nil {
        if ty != boundary.input {
            return {message = fmt.tprintf("library step expects %s but pipeline produces %s", boundary.input, ty), span = transform.span}
        }
        if boundary.emit != "" {
            // A stage that requests its own stop seals itself. Keep a
            // later downstream stop if the final offer also stopped.
            sealed := transform_temp_name(e)
            append_indent(b, 2+close)
            status := ""
            strings.write_string(b, sealed)
            if boundary.fail != "" {
                status = transform_temp_name(e)
                fmt.sbprintf(b, ", %s", status)
            }
            fmt.sbprintf(b, " := %s(&%s.stage_%d, %s, %s, %s)\n", boundary.feed, ctx, boundary.position, value, ctx, boundary.emit)
            append_indent(b, 2+close)
            fmt.sbprintf(b, "if %s.stopped > %d {{ return %s, true }}\n", ctx, level, ctx)
            append_indent(b, 2+close)
            if status != "" {
                emit_library_failure(b, boundary^, ctx, status, "", 2+close, false)
                strings.write_byte(b, '\n')
                append_indent(b, 2+close)
            }
            fmt.sbprintf(b, "if %s {{ %s.stopped = %d; return %s, true }}\n", sealed, ctx, level+1, ctx)
        } else {
            call := fmt.tprintf("%s(&%s.stage_%d, %s)", boundary.feed, ctx, boundary.position, value)
            emit_library_offer(e, b, boundary^, call, ctx, 2+close, false)
        }
    } else if sink.kind == .Fold {
        // A reducer can unconditionally return reduced. With no enclosing
        // filter or inner loop, use one tail return even on that path.
        on_reduced := stop
        if close == 0 && form_contains_reduced(sink.reducer) {
            done := transform_item_name(e, nil, {transform, sink.reducer}, "done")
            fmt.sbprintf(b, "        %s := false\n", done)
            on_reduced = fmt.tprintf("%s = true", done)
            condition := done if quota == "" else fmt.tprintf("%s || (%s)", done, quota)
            next = reduction_segment_return(ctx, condition, stop, level)
        }
        update, issue, reduced := transform_reduce_update_text(e, sink.reducer, result, result_ty, value, ty, on_reduced)
        if !reduced { return issue }
        write_transform_reduce_text(b, 2+close, update)
    } else {
        spec := sink.output
        if sink.kind == .Append { spec, _, _ = transform_into_output_spec(result_ty) }
        if !transform_into_output_accepts_value(spec, ty) {
            return {message = fmt.tprintf("into transform output value type is %s, but pipeline produces %s", transform_into_output_value_description(spec), ty), span = transform.span}
        }
        emit_transform_into_output_write(b, 2+close, spec, value, result)
    }
    emit_transform_closers(b, 2+close, close)
    fmt.sbprintf(b, "        %s\n    }}\n", next)
    strings.write_string(target, strings.to_string(prefix))
    return {}
}
