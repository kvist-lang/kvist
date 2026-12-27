package kvist

import "core:fmt"
import "core:strings"

// Preserve the source spelling until after lexical scope checks. Once a
// symbol is mapped, user-id and user_id are indistinguishable to Odin.
Local_Name :: struct {
    spelling, mapped: string,
    span: Span,
}

Local_Name_Scope :: struct {
    source: string,
    names: [dynamic]Local_Name,
}

check_local_name :: proc(scope: ^Local_Name_Scope, spelling, mapped: string, span: Span) -> (Compile_Error, bool) {
    // Every punctuation replacement introduces an underscore.
    if mapped == "_" || !strings.contains(mapped, "_") { return {}, false }
    for previous in scope.names {
        if previous.mapped != mapped || previous.spelling == spelling { continue }
        location := fmt.tprintf("byte %d", previous.span.start)
        if previous.span.start >= 0 && previous.span.start < len(scope.source) {
            line, column, _, _ := source_position(scope.source, previous.span.start)
            location = fmt.tprintf("%d:%d", line, column)
        }
        return Compile_Error{
            message = fmt.tprintf("binding '%s' conflicts with '%s' at %s (both map to Odin name '%s')", spelling, previous.spelling, location, mapped),
            span = span,
        }, true
    }
    append(&scope.names, Local_Name{spelling, mapped, span})
    return {}, false
}

check_local_names :: proc(scope: ^Local_Name_Scope, form: CST_Form) -> (Compile_Error, bool) {
    if len(form.items) == 0 { return {}, false }
    mark := len(scope.names)
    defer resize(&scope.names, mark)
    start := 0
    if form.kind == .List && len(form.items) >= 2 && form.items[0].kind == .Symbol {
        switch form.items[0].text {
        case "quote", "quasiquote", "odin":
            return {}, false
        case "fn":
            params, err, ok := parse_param_vector(form.items[1], scope)
            defer delete(params)
            if !ok { return err, true }
            start = 2
        case "for":
            vector := form.items[1]
            if vector.kind != .Vector { return {}, false }
            source := len(vector.items)-1
            if source >= 3 && vector.items[source-1].text == ":transform" { source -= 2 }
            if source < 1 || source > 2 { return {}, false }
            for input in vector.items[source:] {
                if err, bad := check_local_names(scope, input); bad { return err, true }
            }
            for target in vector.items[:source] {
                if target.kind != .Symbol { continue }
                if err, bad := check_local_name(scope, target.text, map_name(target.text), target.span); bad { return err, true }
            }
            start = 2
        case "let", "loop":
            if form.items[0].local_call { break }
            bindings, _, ok := parse_let_bindings(form.items[1])
            defer delete(bindings)
            if !ok { return {}, false } // Preserve the normal syntax diagnostic.
            for binding in bindings {
                if err, bad := check_local_names(scope, binding.value); bad { return err, true }
                if binding.name != "" && binding.target.kind == .Symbol {
                    spelling := strings.trim_suffix(binding.target.text, ":")
                    if err, bad := check_local_name(scope, spelling, binding.name, binding.target_span); bad { return err, true }
                }
            }
            start = 2
        }
    }
    for item in form.items[start:] {
        if err, bad := check_local_names(scope, item); bad { return err, true }
    }
    return {}, false
}
