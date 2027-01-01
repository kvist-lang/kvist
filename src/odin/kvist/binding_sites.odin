package kvist

import "core:strings"

// Retain the source nodes until the consumer chooses a spelling (references)
// or an Odin identifier (shadowing and collision checks). A let map binds
// its left sides, while a match map binds its values.
Pattern_Context :: enum { Binding, Data_Match, Constructor_Match }

append_binding_sites :: proc(
    sites: ^[dynamic]CST_Form, form: CST_Form, mode: Pattern_Context = .Binding,
    constructors: ^[dynamic]CST_Form = nil,
) {
    if form.kind == .Symbol {
        if form.text == "" || form.text == "_" || form.text == "&" { return }
        if mode == .Constructor_Match && strings.contains(form.text, ".") { return }
        append(sites, form)
        return
    }
    if mode == .Constructor_Match {
        if form.kind != .List || len(form.items) == 0 { return }
        if constructors != nil { append(constructors, form) }
        for i := 2; i < len(form.items); i += 2 {
            append_binding_sites(sites, form.items[i], mode, constructors)
        }
        return
    }
    #partial switch form.kind {
    case .Vector:
        for item in form.items { append_binding_sites(sites, item, mode) }
    case .Brace:
        for i := 0; i+1 < len(form.items); i += 2 {
            key, value := form.items[i], form.items[i+1]
            if mode == .Data_Match {
                append_binding_sites(sites, value, mode)
            } else if key.kind != .Keyword {
                append_binding_sites(sites, key)
            } else if key.text == ":as" || data_pattern_shorthand(key.text) {
                append_binding_sites(sites, value)
            }
            // :or supplies default expressions, never declarations.
        }
    case .List:
        if mode != .Data_Match || len(form.items) != 3 { return }
        if is_symbol(form.items[0], "as") {
            append_binding_sites(sites, form.items[1], mode)
        } else if !is_symbol(form.items[0], "kind") { return }
        append_binding_sites(sites, form.items[2], mode)
    }
}

data_pattern_shorthand :: proc(key: string) -> bool {
    return key == ":keys" || key == ":strs" || key == ":syms" || strings.has_suffix(key, "/keys")
}

match_pattern_context :: proc(form: CST_Form) -> Pattern_Context {
    return .Constructor_Match if constructor_match(form) else .Data_Match
}
