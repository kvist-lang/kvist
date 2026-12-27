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
        marks: Macro_Template_Marks
        defer delete(marks.automatic)
        defer delete(marks.local_candidates)
        out, err, ok := macro_quasiquote_walk(form, macros, bindings, 0, &marks)
        if ok && marks.pending_member {
            if member, found := macro_pending_member(out, marks.local_candidates); found {
                message := fmt.tprintf("source package member is private or undefined: %s", member.text)
                delete_cst_form(&out)
                return {}, {message = message, span = member.span}, false
            }
        }
        if ok && len(marks.automatic) > 0 { macro_freshen_symbols(&out, marks.automatic) }
        return out, err, ok
    } else {
        return macro_quasiquote_walk(form, macros, bindings, 0, nil)
    }
}

// Each cloned token owns a distinct, stable text allocation even when
// appending a splice moves the enclosing array. Use it as a temporary
// identity until the tree is assembled. Stems borrow the input template.
Macro_Auto_Marks :: map[rawptr]string

Macro_Template_Marks :: struct {
    automatic: Macro_Auto_Marks,
    local_candidates: map[rawptr]bool,
    interpolated_scopes: int,
    pending_member: bool,
}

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

// The package rewrite can see static binders. A splice, an unquoted
// target or a replacement vector can introduce additional names only
// once this particular template has been evaluated.
macro_interpolated_binding_index :: proc(form: CST_Form) -> int {
    index := 1
    switch decl_head_name(form) {
    case "loop":
        if form.items[0].local_call { return 0 }
    case "let", "for", "fn":
    case "defn", "defn-", "defmacro", "defmacro-":
        index = 2
        if len(form.items) > index && form.items[index].kind == .String { index += 1 }
    case: return 0
    }
    if index >= len(form.items) { return 0 }
    vector := form.items[index]
    if macro_is_symbol_call(vector, "unquote") || macro_is_symbol_call(vector, "splice") { return index }
    if vector.kind != .Vector { return 0 }
    if macro_binding_has_interpolation(vector) { return index }
    return 0
}

macro_binding_has_interpolation :: proc(form: CST_Form) -> bool {
    if form.kind == .List { return macro_is_symbol_call(form, "unquote") || macro_is_symbol_call(form, "splice") }
    for item in form.items {
        if macro_binding_has_interpolation(item) { return true }
    }
    return false
}

macro_pending_member :: proc(form: CST_Form, candidates: map[rawptr]bool) -> (CST_Form, bool) {
    if form.pending_template_member && candidates[raw_data(form.text)] { return form, true }
    for item in form.items {
        if member, found := macro_pending_member(item, candidates); found { return member, true }
    }
    return {}, false
}

// Only literal symbols copied from this template can be rebound. Caller
// syntax and results of other templates keep their original identities.
macro_restore_local_symbols :: proc(
    form: ^CST_Form, candidates: ^map[rawptr]bool, scope: ^Refer_Scope, target := false, call := false,
) {
    if form.kind == .Symbol && candidates^[raw_data(form.text)] {
        name := form.source_text if form.source_text != "" else form.text
        base := strings.trim_left(name, "^&")
        if dot := strings.index(base, "."); dot >= 0 { base = base[:dot] }
        if target || (base != "" && scope_contains_name(scope, base)) {
            if !target { form.pending_template_member = false }
            if form.source_text != "" {
                // Transfer the original token. Retire its old address before
                // another expansion can allocate a caller token there.
                delete_key(candidates, raw_data(form.text))
                delete(form.text)
                form.text, form.source_text = form.source_text, ""
            }
            if call && !target { form.local_call = true }
        }
    }
    for &item, i in form.items {
        macro_restore_local_symbols(&item, candidates, scope, target, form.kind == .List && i == 0)
    }
}

macro_bind_interpolated_scope :: proc(form: ^CST_Form, index: int, candidates: ^map[rawptr]bool) {
    if len(form.items) <= index || form.items[index].kind != .Vector { return }
    vector := &form.items[index]
    names: [dynamic]string
    defer delete(names)
    scope := Refer_Scope{}
    switch decl_head_name(form^) {
    case "let", "loop":
        // Every token written by the template has the same invocation
        // span. Parse a shallow view with positional spans so initializers
        // can reliably be paired with their targets, even after a splice.
        view := vector^
        view.items = nil
        defer delete(view.items)
        for item, i in vector.items {
            copy := item
            copy.span = {start = i, end = i+1}
            append(&view.items, copy)
        }
        bindings, _, ok := parse_let_bindings(view)
        defer delete(bindings)
        if !ok { return } // The ordinary let checker reports malformed bindings.
        scope.mapped = true
        for binding in bindings {
            target := &vector.items[binding.target_span.start]
            macro_restore_local_symbols(target, candidates, nil, target = true)
            if len(names) > 0 {
                macro_restore_local_symbols(&vector.items[binding.value.span.start], candidates, &scope)
            }
            if target.kind == .Symbol {
                append_pattern_shadow_names(target^, &names)
            } else {
                _, _ = validate_data_pattern_names(target^, &names, true)
            }
            scope.names = names[:]
        }
    case "for":
        for i in 0..<for_source_index(vector^) {
            macro_restore_local_symbols(&vector.items[i], candidates, nil, target = true)
        }
        append_for_shadow_names(vector^, &names)
        scope.mapped = true
    case "fn", "defn", "defn-":
        names, _, _ = param_names_from_signature_vector(vector^)
    case "defmacro", "defmacro-":
        names, _, _ = macro_param_names_from_vector(vector^)
    case: return
    }
    if len(names) == 0 { return }
    scope.names = names[:]
    for &body in form.items[index+1:] {
        macro_restore_local_symbols(&body, candidates, &scope)
    }
}
