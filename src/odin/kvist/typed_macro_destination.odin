package kvist

// Package rewriting and editor navigation need a destination before expansion.
// Accept only a direct substitution of a Symbol parameter in a public defn.
// Return its index in the call's items (including the head at position zero).
typed_macro_destination :: proc(definition: CST_Form) -> (int, bool) {
    when !EXPERIMENTAL_TYPED_MACROS { return 0, false }
    if !is_defmacro_form(definition) || len(definition.items) < 4 ||
       definition.items[1].kind != .Symbol { return 0, false }
    body := definition.items[len(definition.items)-1]
    shadowed: [dynamic]string
    defer delete(shadowed)
    unwrap: for {
        switch decl_head_name(body) {
        case "do":
            if len(body.items) < 2 { return 0, false }
        case "let":
            if len(body.items) < 3 || body.items[1].kind != .Vector { return 0, false }
            bindings := body.items[1].items
            if len(bindings)%2 != 0 { return 0, false }
            for i := 0; i < len(bindings); i += 2 {
                if bindings[i].kind != .Symbol { return 0, false }
                append(&shadowed, bindings[i].text)
            }
        case: break unwrap
        }
        if len(body.items) < 2 { return 0, false }
        body = body.items[len(body.items)-1]
    }
    if !macro_is_symbol_call(body, "quasiquote") || len(body.items) != 2 { return 0, false }
    template := body.items[1]
    if decl_head_name(template) != "defn" || len(template.items) < 4 { return 0, false }
    target := template.items[1]
    if !macro_is_symbol_call(target, "unquote") || len(target.items) != 2 ||
       target.items[1].kind != .Symbol { return 0, false }
    name := target.items[1].text
    for local in shadowed {
        if local == name { return 0, false }
    }

    index := 3 if definition.items[2].kind == .String else 2
    params, _, ok := parse_macro_param_vector(definition.items[index])
    if !ok { return 0, false }
    defer delete(params.names)
    defer delete(params.kinds)
    if params.has_rest && params.rest_name == name { return 0, false }
    destination := 0
    for param, i in params.names {
        if param != name { continue }
        if destination != 0 || params.kinds[i] != .Symbol { return 0, false }
        destination = i+1
    }
    return destination, destination != 0
}

// Keys borrow the unqualified declaration names in forms. Later macro
// definitions replace earlier ones, including definitions with no destination.
typed_macro_destinations :: proc(
    forms: []CST_Top_Form, inherited: map[string]int = nil,
) -> map[string]int {
    destinations: map[string]int
    when EXPERIMENTAL_TYPED_MACROS {
        for name, index in inherited { destinations[name] = index }
        for top in forms {
            form := top.form
            if !is_defmacro_form(form) || len(form.items) < 2 || form.items[1].kind != .Symbol { continue }
            name := form.items[1].text
            if index, found := typed_macro_destination(form); found {
                destinations[name] = index
            } else if name in destinations {
                delete_key(&destinations, name)
            }
        }
    }
    return destinations
}
