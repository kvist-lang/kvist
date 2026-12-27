package kvist

import "core:fmt"
import "core:strings"

// A source macro describes four concrete procedures and one argument.
// The descriptor is private to the extension experiment. No library name
// participates in dispatch, and a run never stores a procedure pointer.
Library_Stage :: struct {
    start, feed, finish, close: string,
    input, output, state: string,
    position: int,
    next: string,
}

has_library_stage :: proc(steps: []Transform_Step) -> bool {
    for step in steps { if step.kind == .Library { return true } }
    return false
}

unsupported_library_source :: proc(span: Span) -> Compile_Error {
    return {message = "library steps require transduce, into or arr.into! over an array, slice or Reducible source", span = span}
}

emit_native_library_reduction :: proc(
    e: ^Emitter, source_ty, item_ty, source_text: string, loop_source: bool,
    transform: CST_Form, sink: Reduction_Consumer, steps: []Transform_Step,
) -> (string, Compile_Error, bool) {
    if loop_source || !(type_text_is_slice_or_fixed_array(source_ty) || type_text_is_dynamic_array(source_ty)) {
        return "", unsupported_library_source(transform.span), false
    }
    return emit_prepared_reduction(e, source_ty, item_ty, source_text, "", transform, sink, steps)
}

library_stage_shape :: proc(form: CST_Form) -> (Compile_Error, bool) {
    if !EXPERIMENTAL_EXTENSIONS {
        return {message = "library transform steps require -define:KVIST_EXPERIMENTAL_EXTENSIONS=true", span = form.span}, false
    }
    if len(form.items) != 2 || form.items[1].kind != .Vector || len(form.items[1].items) != 5 {
        return {message = "library step expects [start feed finish close argument]", span = form.span}, false
    }
    return {}, true
}

library_stage_decl :: proc(e: ^Emitter, step: Transform_Step) -> (stage: Library_Stage, err: Compile_Error) {
    procs: [4]^Proc_Decl
    for symbol, i in step.callback.items[:4] {
        if symbol.kind != .Symbol {
            return {}, {message = "library step expects a named function", span = symbol.span}
        }
        name := map_name(symbol.text)
        fn, ok := find_proc_decl(e, name)
        if !ok {
            return {}, {message = fmt.tprintf("unknown library step function: %s", symbol.text), span = symbol.span}
        }
        if issue, valid := validate_callback_decl(e, fn, symbol.span); !valid { return {}, issue }
        procs[i] = fn
    }
    start, feed, finish, close := procs[0], procs[1], procs[2], procs[3]
    _, struct_state := find_struct_decl(e, start.returns.single_ty)
    if len(start.params) != 1 || start.params[0].ty != "int" || start.returns.kind != .Single ||
       (!struct_state && !type_text_is_plain_value(e, start.returns.single_ty)) {
        return {}, {message = "library step start must take int and return a state value", span = step.callback.items[0].span}
    }
    state := start.returns.single_ty
    ptr := fmt.tprintf("^%s", state)
    if len(feed.params) != 2 || feed.params[0].ty != ptr || feed.returns.kind != .Named ||
       len(feed.returns.named) != 2 || feed.returns.named[1].ty != "bool" {
        return {}, {message = fmt.tprintf("library step feed expects [%s input] -> [value: T emit?: bool]", ptr), span = step.callback.items[1].span}
    }
    input, output := feed.params[1].ty, feed.returns.named[0].ty
    if !type_text_is_plain_value(e, input) || !(type_text_is_plain_value(e, output) || output == "Data") {
        return {}, {message = "library step needs plain input and plain or owned Data output. Copy borrowed fields before buffering", span = step.span}
    }
    if len(finish.params) != 1 || finish.params[0].ty != ptr || finish.returns.kind != .Named ||
       len(finish.returns.named) != 2 || finish.returns.named[0].ty != output || finish.returns.named[1].ty != "bool" {
        return {}, {message = fmt.tprintf("library step finish expects [%s] -> [value: %s emit?: bool]", ptr, output), span = step.callback.items[2].span}
    }
    if len(close.params) != 1 || close.params[0].ty != ptr || close.returns.kind != .None {
        return {}, {message = fmt.tprintf("library step close expects [%s] with no result", ptr), span = step.callback.items[3].span}
    }
    return {start = start.name, feed = feed.name, finish = finish.name, close = close.name,
            input = input, output = output, state = state}, {}
}

// Feed and finish own the same kind of result, including when emit? is
// false. The callback consumes a borrow and must retain any saved Data.
emit_library_offer :: proc(e: ^Emitter, b: ^strings.Builder, stage: Library_Stage, call, ctx: string, depth: int, finishing: bool) {
    value, ready := transform_temp_name(e), transform_temp_name(e)
    append_indent(b, depth)
    fmt.sbprintf(b, "%s, %s := %s\n", value, ready, call)
    if stage.output == "Data" {
        mark_data_type(e)
        append_indent(b, depth)
        fmt.sbprintf(b, "defer kvist_data_release(%s)\n", value)
    }
    append_indent(b, depth)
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
