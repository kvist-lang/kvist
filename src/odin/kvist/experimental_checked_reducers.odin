package kvist

import "core:fmt"

// Resolve the error arm before selecting a traversal. A checked sink can
// also consume an infallible built-in rule without emitting a handler.
checked_reduction_consumer :: proc(e: ^Emitter, marker: CST_Form, acc, init: string) -> (Reduction_Consumer, Compile_Error) {
    sink := Reduction_Consumer{kind = .Fold, reducer = marker, init = init, result_ty = acc}
    if !CORE_COLLECTIONS || decl_head_name(marker) != "experimental-checked-reducer" {
        return sink, {}
    }
    if !EXPERIMENTAL_EXTENSIONS && !marker.items[0].resolved_transform_head {
        return {}, {message = "private checked reducer descriptor. Import kvist:xf and use xf.checked", span = marker.span}
    }
    if len(marker.items) != 3 || marker.items[2].kind != .Symbol {
        return {}, {message = "checked reducer expects a reducer and a named error handler", span = marker.span}
    }
    symbol := marker.items[2]
    name := map_name(symbol.text)
    defer delete(name)
    if _, local := lookup_local_type(e, name); local {
        return {}, {message = "checked reducer needs a static error handler, but a local shadows this name", span = symbol.span}
    }
    members := []string{name}
    if group, found := find_overload_decl(e, name); found {
        members = group.overload_members[:]
    }
    sink.reducer = marker.items[1]
    if !type_text_is_plain_value(e, acc) || len(members) == 0 {
        return {}, {message = "checked reducer needs a plain accumulator type and a named handler", span = symbol.span}
    }
    handlers := make([]^Proc_Decl, len(members), context.temp_allocator)
    for member, i in members {
        handler, known := find_proc_decl(e, member)
        if !known || handler.returns.kind != .Single || handler.returns.single_ty != acc ||
           !(len(handler.params) == 1 || (len(handler.params) == 2 && handler.params[0].ty == acc)) {
            return {}, {message = "error handler must accept an optional accumulator followed by one error and return the plain accumulator type", span = symbol.span}
        }
        if _, local := lookup_local_type(e, handler.name); local {
            return {}, {message = fmt.tprintf("a local shadows error handler %s", member), span = symbol.span}
        }
        error_ty := handler.params[len(handler.params)-1].ty
        for prev in handlers[:i] {
            if prev.params[len(prev.params)-1].ty == error_ty {
                return {}, {message = fmt.tprintf("ambiguous checked reducer handlers for %s", error_ty), span = symbol.span}
            }
        }
        handlers[i] = handler
    }
    sink.failures = handlers
    return sink, {}
}

// A stage needs exactly one concrete handler. A conversion may use the
// prefix already accepted by the reducer, including during completion.
resolve_library_failure :: proc(stage: ^Library_Stage, handlers: []^Proc_Decl, terminal: int, site: Span) -> Compile_Error {
    for handler in handlers {
        if handler.params[len(handler.params)-1].ty == stage.error_ty {
            stage.fail, stage.terminal = handler.name, terminal
            stage.pass_acc = len(handler.params) == 2
            return {}
        }
    }
    return {message = fmt.tprintf("fallible library step needs a checked transduce reducer handling %s. Use (xf.checked reducer handler)", stage.error_ty), span = site}
}
