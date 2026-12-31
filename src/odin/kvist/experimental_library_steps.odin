package kvist

import "core:fmt"
import "core:strings"

// A source macro describes four concrete procedures and one argument.
// The descriptor is private to the xf package. No library name
// participates in dispatch, and a run never stores a procedure pointer.
Library_Stage :: struct {
    start, feed, finish, close: string,
    input, output, state: string,
    position: int,
    next, emit: string,
    error_ty, fail: string,
    pass_acc: bool,
    terminal: int,
}

has_library_stage :: proc(steps: []Transform_Step) -> bool {
    for step in steps { if step.kind == .Library { return true } }
    return false
}

unsupported_library_source :: proc(span: Span) -> Compile_Error {
    return {message = "library steps require transduce, into or arr.into! over an array, slice, iterator or Reducible source", span = span}
}

emit_native_push_reduction :: proc(
    e: ^Emitter, source_ty, item_ty, source_text: string, loop_source: Transform_Loop_Source,
    transform: CST_Form, sink: Reduction_Consumer, steps: []Transform_Step,
) -> (string, Compile_Error, bool) {
    if has_library_stage(steps) && (loop_source.item_text != "" || !(type_text_is_slice_or_fixed_array(source_ty) || type_text_is_dynamic_array(source_ty))) {
        return "", unsupported_library_source(transform.span), false
    }
    return emit_prepared_reduction(e, {item = item_ty, ty = source_ty, text = source_text, loop = loop_source}, transform, sink, steps)
}

// Only the installed xf templates can select these private heads in a
// standard build. Resolve the literal before interpolation so a caller's
// operands and forwarding macros never acquire that privilege.
resolve_library_step_template :: proc(top: CST_Top_Form, body: []CST_Form) {
    if !CORE_COLLECTIONS || top.source_path == "" || len(body) != 1 ||
       !macro_is_symbol_call(body[0], "quasiquote") || len(body[0].items) != 2 { return }
    call := body[0].items[1]
    head := decl_head_name(call)
    if head != "experimental-step" && head != "experimental-checked-reducer" { return }
    library := installed_source_directory(top.source_path, "kvist:xf")
    defer delete(library)
    dir, _, found := source_package_dir(top.source_path)
    defer delete(dir)
    if found && library != "" && dir == library { call.items[0].resolved_transform_head = true }
}

library_stage_shape :: proc(form: CST_Form) -> (Compile_Error, bool) {
    if !CORE_COLLECTIONS {
        return {message = "library transform steps require core collections", span = form.span}, false
    }
    if !EXPERIMENTAL_EXTENSIONS && !form.items[0].resolved_transform_head {
        return {message = "private library step descriptor. Import kvist:xf and use xf.step", span = form.span}, false
    }
    if len(form.items) != 2 || form.items[1].kind != .Vector || len(form.items[1].items) != 5 {
        return {message = "library step expects [start feed finish close argument]", span = form.span}, false
    }
    return {}, true
}

library_stage_function :: proc(e: ^Emitter, symbol: CST_Form) -> (^Proc_Decl, Compile_Error) {
    if symbol.kind != .Symbol {
        return nil, {message = "library step expects a named function", span = symbol.span}
    }
    name := map_name(symbol.text)
    defer delete(name)
    if _, local := lookup_local_type(e, name); local || case_type_shadowed(e, name) {
        return nil, {message = "local binding shadows a library step function", span = symbol.span}
    }
    fn, ok := find_proc_decl(e, name)
    if !ok {
        return nil, {message = fmt.tprintf("unknown library step function: %s", symbol.text), span = symbol.span}
    }
    if issue, valid := validate_callback_decl(e, fn, symbol.span); !valid { return nil, issue }
    return fn, {}
}

// The argument is copied into each fresh state. Keep the same plain-value
// boundary as buffered input, including through nested struct fields.
library_stage_config_type :: proc(e: ^Emitter, descriptor: CST_Form) -> (string, Compile_Error) {
    symbol, arg := descriptor.items[0], descriptor.items[4]
    start, err := library_stage_function(e, symbol)
    if err.message != "" { return "", err }
    if len(start.params) != 1 || !type_text_is_plain_value(e, start.params[0].ty) {
        return "", {message = "library step start must take one plain configuration value", span = symbol.span}
    }
    ty := start.params[0].ty
    actual, known := obvious_form_type(e, arg)
    if !known {
        return "", {message = fmt.tprintf("cannot infer library step argument type. Supply a value of type %s", ty), span = arg.span}
    }
    numeric_literal := arg.kind == .Number && (ty == "f32" || (actual == "int" && is_numeric_scalar_type(ty)))
    if actual != ty && !numeric_literal {
        return "", {message = fmt.tprintf("library step argument must be %s, got %s", ty, actual), span = arg.span}
    }
    return ty, {}
}

library_stage_decl :: proc(e: ^Emitter, step: Transform_Step, suffix: []Transform_Step, sink: Reduction_Consumer, site: Span) -> (stage: Library_Stage, err: Compile_Error) {
    procs: [4]^Proc_Decl
    for symbol, i in step.callback.items[:4] {
        fn, issue := library_stage_function(e, symbol)
        if issue.message != "" { return {}, issue }
        procs[i] = fn
    }
    start, feed, finish, close := procs[0], procs[1], procs[2], procs[3]
    _, struct_state := find_struct_decl(e, start.returns.single_ty)
    if start.returns.kind != .Single ||
       (!struct_state && !type_text_is_plain_value(e, start.returns.single_ty)) {
        return {}, {message = "library step start must return a state value", span = step.callback.items[0].span}
    }
    state := start.returns.single_ty
    ptr := fmt.tprintf("^%s", state)
    if len(close.params) != 1 || close.params[0].ty != ptr || close.returns.kind != .None {
        return {}, {message = fmt.tprintf("library step close expects [%s] with no result", ptr), span = step.callback.items[3].span}
    }
    if len(feed.params) == 4 {
        when !EXPERIMENTAL_EXTENSIONS {
            return {}, {message = "multiple emissions require -define:KVIST_EXPERIMENTAL_EXTENSIONS=true. Use a feed returning [value: T emit?: bool]", span = step.callback.items[1].span}
        }
        checked := feed.returns.kind == .Named && len(feed.returns.named) == 2 && feed.returns.named[0].ty == "bool"
        if feed.params[0].ty != ptr || !type_text_is_plain_value(e, feed.params[1].ty) ||
           (!checked && (feed.returns.kind != .Single || feed.returns.single_ty != "bool")) {
            return {}, {message = "emitting feed needs a state pointer, plain input, context, $emit and a bool stop result", span = step.callback.items[1].span}
        }
        output, ok := library_emission_type(feed.params[2:])
        if !ok || !(type_text_is_plain_value(e, output) || output == "Data") {
            return {}, {message = "feed expects a generic context pointer and a static $emit taking context and a plain value or Data, returning bool", span = step.callback.items[1].span}
        }
        if len(finish.params) != 3 || finish.params[0].ty != ptr || (!checked && finish.returns.kind != .None) {
            return {}, {message = "emitting finish expects a state pointer, context and $emit with no result", span = step.callback.items[2].span}
        }
        error_ty := ""
        if checked {
            error_ty = feed.returns.named[1].ty
            if finish.returns.kind != .Single || !library_error_matches(e, error_ty, finish.returns.single_ty) {
                return {}, {message = "checked emitting feed and finish require the same error enum accepted by try", span = step.span}
            }
        }
        final, valid := library_emission_type(finish.params[1:])
        if !valid || final != output {
            return {}, {message = "finish must emit the same element type as feed", span = step.callback.items[2].span}
        }
        return {start = start.name, feed = feed.name, finish = finish.name, close = close.name,
                input = feed.params[1].ty, output = output, state = state, emit = transform_temp_name(e), error_ty = error_ty}, {}
    }
    if len(feed.params) != 2 || feed.params[0].ty != ptr || feed.returns.kind != .Named ||
       (len(feed.returns.named) != 2 && len(feed.returns.named) != 3) || feed.returns.named[1].ty != "bool" {
        return {}, {message = fmt.tprintf("library step feed expects [%s input] -> [value: T emit?: bool]", ptr), span = step.callback.items[1].span}
    }
    input, output := feed.params[1].ty, feed.returns.named[0].ty
    view := type_text_is_slice(output) && type_text_is_plain_value(e, output[2:])
    if !type_text_is_plain_value(e, input) {
        return {}, {message = "library step needs plain input. Copy borrowed fields before buffering", span = step.span}
    }
    if !(view || type_text_is_plain_value(e, output) || output == "Data") {
        return {}, {message = "library step must return a plain value or owned Data", span = step.span}
    }
    if len(finish.params) != 1 || finish.params[0].ty != ptr || finish.returns.kind != .Named ||
       len(finish.returns.named) != len(feed.returns.named) || finish.returns.named[0].ty != output || finish.returns.named[1].ty != "bool" {
        return {}, {message = fmt.tprintf("library step finish expects [%s] -> [value: %s emit?: bool]", ptr, output), span = step.callback.items[2].span}
    }
    error_ty := ""
    if len(feed.returns.named) == 3 {
        error_ty = feed.returns.named[2].ty
        if !library_error_matches(e, error_ty, finish.returns.named[2].ty) {
            return {}, {message = "checked feed and finish require the same error enum accepted by try", span = step.span}
        }
    }
    if view {
        when !EXPERIMENTAL_EXTENSIONS {
            return {}, {message = "borrowed step outputs require -define:KVIST_EXPERIMENTAL_EXTENSIONS=true. Return a plain value or owned Data", span = step.callback.items[1].span}
        }
        if issue := check_library_view_storage(e, feed, finish, step, site); issue.message != "" { return {}, issue }
        record_view_dependency(e, feed.name)
        record_view_dependency(e, finish.name)
        if len(suffix) == 0 && sink.kind == .Fold {
            if issue := check_library_view_reducer(e, output, sink); issue.message != "" { return {}, issue }
        } else if issue := check_library_projection(e, output, suffix, site); issue.message != "" {
            return {}, issue
        }
    }
    return {start = start.name, feed = feed.name, finish = finish.name, close = close.name,
            input = input, output = output, state = state, error_ty = error_ty}, {}
}

library_error_matches :: proc(e: ^Emitter, feed, finish: string) -> bool {
    _, known := find_enum_decl(e, feed)
    return known && feed == finish && try_error_type(e, feed)
}

// The context fixes the generic type before Odin specializes $emit.
// Only that compile-time procedure can offer a value to the suffix.
library_emission_type :: proc(params: []Param) -> (string, bool) {
    ctx, emit := params[0], params[1]
    if !strings.has_prefix(ctx.ty, "^$") || len(ctx.ty) <= 2 || !static_proc_param(emit) { return "", false }
    inputs, parsed := proc_type_param_types(emit.ty)
    defer delete(inputs)
    output, ok := proc_type_single_return_type(emit.ty)
    if !parsed || len(inputs) != 2 || !ok || output != "bool" ||
       !strings.has_prefix(inputs[0], "^") || inputs[0][1:] != ctx.ty[2:] {
        return "", false
    }
    return inputs[1], true
}

// The continuation returns true when the downstream segment is done.
// Ignore further offers even if a library misses the stop signal. During
// completion, earlier stops still allow the current stage to flush.
emit_library_continuation :: proc(b: ^strings.Builder, stage: Library_Stage, level: int, state_ty: string) {
    fmt.sbprintf(b, "    %s :: proc(ctx: ^%s, value: %s) -> bool {{\n", stage.emit, state_ty, stage.output)
    fmt.sbprintf(b, "        if ctx.stopped > %d {{ return true }}\n", level)
    fmt.sbprintf(b, "        _, done := %s(ctx, value)\n        return done\n    }}\n", stage.next)
}

// The first terminal event wins. An emitting callback may report an
// error after its continuation already stopped or failed downstream.
emit_library_failure :: proc(b: ^strings.Builder, stage: Library_Stage, ctx, status, guard: string, depth: int, finishing: bool) {
    fmt.sbprintf(b, "if %s%s != nil {{\n", guard, status)
    append_indent(b, depth+1)
    fmt.sbprintf(b, "%s.result^ = %s(", ctx, stage.fail)
    if stage.pass_acc { fmt.sbprintf(b, "%s.result^, ", ctx) }
    fmt.sbprintf(b, "%s)\n", status)
    append_indent(b, depth+1)
    fmt.sbprintf(b, "%s.stopped = %d\n", ctx, stage.terminal)
    if !finishing {
        append_indent(b, depth+1)
        fmt.sbprintf(b, "return %s, true\n", ctx)
    }
    append_indent(b, depth)
    strings.write_string(b, "}")
}

// Feed and finish own the same kind of result, including when emit? is
// false. The callback consumes a borrow and must retain any saved Data.
emit_library_offer :: proc(e: ^Emitter, b: ^strings.Builder, stage: Library_Stage, call, ctx: string, depth: int, finishing: bool) {
    value, ready := transform_temp_name(e), transform_temp_name(e)
    append_indent(b, depth)
    status := ""
    if stage.fail != "" {
        status = transform_temp_name(e)
        fmt.sbprintf(b, "%s, %s, %s := %s\n", value, ready, status, call)
    } else {
        fmt.sbprintf(b, "%s, %s := %s\n", value, ready, call)
    }
    if stage.output == "Data" {
        mark_data_type(e)
        append_indent(b, depth)
        fmt.sbprintf(b, "defer kvist_data_release(%s)\n", value)
    }
    append_indent(b, depth)
    if status != "" {
        emit_library_failure(b, stage, ctx, status, "", depth, finishing)
        strings.write_string(b, " else ")
    }
    fmt.sbprintf(b, "if %s {{\n", ready)
    append_indent(b, depth+1)
    if finishing {
        fmt.sbprintf(b, "_, _ = %s(&%s, %s)\n", stage.next, ctx, value)
    } else {
        done := transform_temp_name(e)
        fmt.sbprintf(b, "_, %s := %s(%s, %s)\n", done, stage.next, ctx, value)
        append_indent(b, depth+1)
        fmt.sbprintf(b, "if %s {{ return %s, true }}\n", done, ctx)
    }
    append_indent(b, depth)
    strings.write_string(b, "}\n")
}
