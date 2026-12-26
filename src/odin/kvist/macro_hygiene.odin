package kvist

import "core:fmt"
import "core:strconv"
import "core:strings"

EXPERIMENTAL_HYGIENE :: #config(KVIST_EXPERIMENTAL_HYGIENE, false)

// Each evaluation owns a new scope. A nested template gets its own
// scope when evaluated. Names are assigned after interpolation so even
// a later splice can supply a name that would otherwise be captured.
macro_quasiquote_form :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (CST_Form, Compile_Error, bool) {
    when EXPERIMENTAL_HYGIENE {
        marks: Macro_Auto_Marks
        defer delete(marks)
        out, err, ok := macro_quasiquote_walk(form, macros, bindings, 0, &marks)
        if ok && len(marks) > 0 { macro_freshen_symbols(&out, marks) }
        return out, err, ok
    } else {
        return macro_quasiquote_walk(form, macros, bindings, 0, nil)
    }
}

// Each cloned token owns a distinct, stable text allocation even when
// appending a splice moves the enclosing array. Use it as a temporary
// identity until the tree is assembled. Stems borrow the input template.
Macro_Auto_Marks :: map[rawptr]string

macro_auto_stem :: proc(text: string) -> string {
    mark := strings.index(text, "#")
    if mark <= 0 { return "" }
    stem, suffix := text[:mark], text[mark+1:]
    // A parameter marker or field path shares the token with its base.
    if suffix != "" && suffix != ":" && !strings.has_prefix(suffix, ".") { return "" }
    if strings.contains_any(stem, "./:[]^&") { return "" }
    return stem
}

MACRO_AUTO_PREFIX :: "__kvist_auto_"

macro_collect_auto_symbols :: proc(form: ^CST_Form, marks: Macro_Auto_Marks, targets: ^[dynamic]^CST_Form, taken: ^map[int]bool) {
    if form.kind == .Symbol {
        if _, marked := marks[raw_data(form.text)]; marked {
            append(targets, form)
        } else if strings.contains(form.text, "kvist") {
            // Account for equivalent Odin spellings such as x-y and x_y.
            text := map_source_name(form.text)
            defer delete(text)
            if strings.has_prefix(text, MACRO_AUTO_PREFIX) {
                tail := text[len(MACRO_AUTO_PREFIX):]
                if end := strings.index(tail, "_"); end > 0 {
                    if id, ok := strconv.parse_int(tail[:end]); ok { taken^[id] = true }
                }
            }
        }
    }
    for &item in form.items { macro_collect_auto_symbols(&item, marks, targets, taken) }
}

macro_freshen_symbols :: proc(form: ^CST_Form, marks: Macro_Auto_Marks) {
    targets: [dynamic]^CST_Form
    taken: map[int]bool
    ids: map[string]int
    defer delete(targets)
    defer delete(taken)
    defer delete(ids)
    macro_collect_auto_symbols(form, marks, &targets, &taken)
    // Allocate in source order, never in hash table iteration order.
    for target in targets {
        stem := marks[raw_data(target.text)]
        id, found := ids[stem]
        if !found {
            id = next_macro_gensym_id()
            for taken[id] { id = next_macro_gensym_id() }
            ids[stem] = id
        }
        text := target.text
        target.text = fmt.aprintf("%s%d_%s%s", MACRO_AUTO_PREFIX, id, stem, text[len(stem)+1:])
        delete(text)
    }
}
