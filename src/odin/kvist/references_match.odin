package kvist

import "core:fmt"
import "core:strings"

// Resolve aliases in their defining package, after imports and globals
// have been collected. Types and aliases may follow their first use.
reference_prepare_constructors :: proc(index: ^Reference_Index, files: []Reference_File) {
    for &file in files {
        index.file = &file
        for top in file.forms {
            form := top.form
            if len(form.items) < 3 || form.items[1].kind != .Symbol { continue }
            switch decl_head_name(form) {
            case "defstruct", "defstruct-", "defunion", "defunion-":
                key := reference_global_key(file.namespace, form.items[1].text)
                index.constructors[key] = key
            case "def", "def-":
                value := form.items[len(form.items)-1]
                if value.kind == .Symbol {
                    index.constructors[reference_global_key(file.namespace, form.items[1].text)] = reference_resolve(index, value.text)
                }
            }
        }
    }
}

reference_member_key :: proc(owner, name: string) -> string {
    return fmt.tprintf("%s\t:%s", owner, name)
}

// A keyword has meaning here only because the constructor is explicit.
// Leave arbitrary keywords and selectors on untyped expressions alone.
reference_walk_members :: proc(index: ^Reference_Index, form: CST_Form) {
    if len(form.items) == 0 || form.items[0].kind != .Symbol { return }
    owner := reference_resolve(index, form.items[0].text)
    for hops := 0; hops < len(index.constructors); hops += 1 {
        next, known := index.constructors[owner]
        if !known { return }
        if next != owner { owner = next; continue }
        for i := 1; i < len(form.items); i += 2 {
            key := form.items[i]
            if key.kind != .Keyword { break }
            append(&index.occurrences, Reference_Occurrence{
                file = index.file, name = key.text, span = key.span,
                key = reference_member_key(owner, strings.trim_prefix(key.text, ":")),
            })
        }
        return
    }
}

reference_walk_pattern :: proc(index: ^Reference_Index, pattern: CST_Form, native: bool, captures: ^[dynamic]CST_Form) {
    if match_pattern_is_catchall(pattern) || match_pattern_is_literal(pattern) { return }
    if pattern.kind == .Symbol {
        if !native || !strings.contains(pattern.text, ".") {
            append(captures, pattern)
        }
        return
    }
    if native {
        if pattern.kind != .List || len(pattern.items) == 0 { return }
        reference_walk(index, pattern.items[0])
        reference_walk_members(index, pattern)
        for i := 2; i < len(pattern.items); i += 2 {
            reference_walk_pattern(index, pattern.items[i], true, captures)
        }
    } else {
        // Data patterns bind values, never literal keys or quoted symbols.
        #partial switch pattern.kind {
        case .Brace:
            for i := 1; i < len(pattern.items); i += 2 {
                reference_walk_pattern(index, pattern.items[i], false, captures)
            }
        case .Vector:
            for item in pattern.items { reference_walk_pattern(index, item, false, captures) }
        case .List:
            if len(pattern.items) != 3 { return }
            if is_symbol(pattern.items[0], "as") { append(captures, pattern.items[1]) }
            reference_walk_pattern(index, pattern.items[2], false, captures)
        }
    }
}

reference_walk_match :: proc(index: ^Reference_Index, form: CST_Form) {
    reference_walk(index, form.items[0])
    reference_walk(index, form.items[1])
    start := len(index.bindings)
    native := constructor_match(form)
    captures: [dynamic]CST_Form
    for i := 2; i < len(form.items); i += 2 {
        // Names are introduced together, after all the type names in
        // this pattern have been resolved in the surrounding scope.
        clear(&captures)
        reference_walk_pattern(index, form.items[i], native, &captures)
        for capture in captures { reference_bind(index, capture) }
        if i+1 < len(form.items) { reference_walk(index, form.items[i+1]) }
        resize(&index.bindings, start)
    }
}
