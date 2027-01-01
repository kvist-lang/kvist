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

check_pattern_names :: proc(scope: ^Local_Name_Scope, pattern: CST_Form, mode: Pattern_Context = .Binding) -> (Compile_Error, bool) {
    sites: [dynamic]CST_Form
    defer delete(sites)
    append_binding_sites(&sites, pattern, mode)
    for site in sites {
        if err, bad := check_local_name(scope, site.text, map_name(site.text), site.span); bad { return err, true }
    }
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
        case "match":
            if form.items[0].local_call || form.items[0].resolved_transform_head { break }
            if err, bad := check_local_names(scope, form.items[1]); bad { return err, true }
            mode := match_pattern_context(form)
            for i := 2; i+1 < len(form.items); i += 2 {
                if err, bad := check_pattern_names(scope, form.items[i], mode); bad { return err, true }
                if err, bad := check_local_names(scope, form.items[i+1]); bad { return err, true }
                resize(&scope.names, mark)
            }
            return {}, false
        case "for":
            vector := form.items[1]
            if vector.kind != .Vector { return {}, false }
            source := for_source_index(vector)
            if source < 1 || source > 2 { return {}, false }
            for input in vector.items[source:] {
                if err, bad := check_local_names(scope, input); bad { return err, true }
            }
            for target in vector.items[:source] {
                if err, bad := check_pattern_names(scope, target); bad { return err, true }
            }
            start = 2
        case "let", "loop":
            if form.items[0].local_call { break }
            bindings, _, ok := parse_let_bindings(form.items[1])
            defer delete(bindings)
            if !ok { return {}, false } // Preserve the normal syntax diagnostic.
            for binding in bindings {
                if err, bad := check_local_names(scope, binding.value); bad { return err, true }
                if binding.target.kind != .Symbol {
                    if err, bad := check_pattern_names(scope, binding.target); bad { return err, true }
                } else if binding.name != "" {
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
