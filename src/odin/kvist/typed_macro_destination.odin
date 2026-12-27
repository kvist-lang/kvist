package kvist

import "core:os"
import "core:strings"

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

// Keep the original argument, including its byte span, for declaration
// sites. A missing or non-symbol argument cannot introduce a name.
typed_macro_generated_target :: proc(form: CST_Form, slot: int) -> (CST_Form, bool) {
    when EXPERIMENTAL_TYPED_MACROS {
        if slot > 0 && slot < len(form.items) && form.items[slot].kind == .Symbol {
            return form.items[slot], true
        }
    }
    return {}, false
}

// Resolve only the imports a top-level call can use. The editor, references
// and retained definitions can all operate on unfinished source. Never
// expand or evaluate an imported macro here. The returned keys borrow from
// forms or inherited, never from a package read during this pass.
typed_macro_source_destinations :: proc(
    forms: []CST_Top_Form, inherited: map[string]int = nil,
    indexed: map[string][dynamic]CST_Top_Form = nil,
) -> map[string]int {
    destinations := typed_macro_destinations(forms, inherited)
    when !EXPERIMENTAL_TYPED_MACROS { return destinations }
    locals := collect_local_decl_names(forms)
    defer delete(locals)
    calls: map[string]bool
    defer delete(calls)
    for top in forms {
        head := decl_head_name(top.form)
        if head == "" || head == "package" || head == "import" || head == "@exports" ||
           is_top_level_decl_head(head) || head in destinations || contains_text(locals[:], head) { continue }
        calls[head] = false
    }
    if len(calls) == 0 { return destinations }
    for top in forms {
        if top.source_path == "" || decl_head_name(top.form) != "import" { continue }
        alias, path, imported := source_import_alias_and_path(top.form, top.source_path)
        if !imported { continue }
        defer delete(alias)
        defer delete(path)
        referred := source_import_refer_names(top.form)
        defer delete_string_slice(&referred)
        candidates: map[string]string
        defer delete(candidates)
        for head in calls {
            if contains_text(referred[:], head) {
                candidates[head] = head
            } else if dot := strings.index(head, "."); dot > 0 {
                qualifier := map_source_name(head[:dot])
                defer delete(qualifier)
                if qualifier == alias { candidates[head] = head[dot+1:] }
            }
        }
        if len(candidates) == 0 { continue }
        resolved, _, found := resolve_source_import_path(top.source_path, path)
        if !found { continue }
        defer delete(resolved)
        // Prefer the reference index, including its unsaved overlay. Imports
        // outside the search root still participate in name resolution.
        imported_forms: [dynamic]CST_Top_Form
        if len(indexed) > 0 {
            absolute, err := os.get_absolute_path(resolved, context.allocator)
            if err == nil {
                imported_forms = indexed[absolute]
                delete(absolute)
            }
        }
        files: []Package_File
        if imported_forms == nil {
            loaded, _, read := read_package_files(resolved)
            if !read { continue }
            files = loaded
            imported_forms = flatten_package_forms(files)
        }
        defer if files != nil {
            delete(imported_forms)
            package_file_slice_delete(files)
        }
        for imported_top in imported_forms {
            decl := imported_top.form
            if !is_public_decl_head(decl_head_name(decl)) { continue }
            member, named := decl_symbol_name(decl)
            if !named { continue }
            for head, name in candidates {
                if name != member { continue }
                // A second public candidate makes a bare referral ambiguous,
                // even when only one of the packages exports a generator.
                if calls[head] {
                    if head == name && head in destinations { delete_key(&destinations, head) }
                } else if index, ok := typed_macro_destination(decl); ok {
                    destinations[head] = index
                }
                calls[head] = true
            }
        }
    }
    return destinations
}
