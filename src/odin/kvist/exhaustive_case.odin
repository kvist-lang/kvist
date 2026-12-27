package kvist

import "core:fmt"
import "core:strings"

// Keep the original switch so a compiler build can require explicit defaults.
EXHAUSTIVE_CASE :: #config(KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE, true)

enum_case_label :: proc(label: CST_Form) -> bool {
    return label.kind == .Symbol && len(label.text) > 1 && label.text[0] == '.'
}

// This predicate only selects a syntax path. Resolve the subject after
// expansion, with the same local types and imports as the rest of the body.
macro_enum_case_candidate :: proc(
    form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 2 {
        return {}, {message = "expected case clauses", span = form.span}, false
    }
    clauses, err, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, err, false }
    defer macro_value_delete_backing(&clauses)
    items, failure, valid := macro_list_from_value(clauses, form.span)
    if !valid { return {}, failure, false }
    candidate := len(items) >= 2 && len(items)%2 == 0 &&
                 items[0].kind == .Symbol && strings.has_prefix(items[0].text, ".")
    if candidate {
        // The final label only appears in the guard, unlike earlier labels
        // in the equality chain. Check the raw forms before a macro in that
        // position can expand into a seemingly literal variant.
        for i := 0; i < len(items); i += 2 {
            if !enum_case_label(items[i]) {
                return {}, {message = "case without a default expects .Variant labels", span = items[i].span}, false
            }
        }
    }
    return macro_bool_value(candidate), {}, true
}

// Borrow each enclosing body only for the duration of its emission. Nested
// callbacks have their own emitter but retain the parent's lexical scope.
Enum_Case_Scope :: struct {
    outer: ^Enum_Case_Scope,
    body: []CST_Form,
    emitter: ^Emitter,
}

case_type_shadowed :: proc(e: ^Emitter, ty: string) -> bool {
    generic := fmt.tprintf("$%s", ty)
    for scope := e.enum_case_scope; scope != nil; scope = scope.outer {
        for form in scope.body {
            if len(form.items) < 2 || !is_local_decl_head(decl_head_name(form)) { continue }
            name := map_name(form.items[1].text)
            defer delete(name)
            if name == ty { return true }
        }
        if scope.outer == nil || scope.outer.emitter != scope.emitter {
            for local in scope.emitter.local_types {
                if local.name == generic || repl_type_mentions_name(local.ty, generic) { return true }
            }
        }
    }
    return false
}

// Both a plain alias and a distinct alias inherit the enum variants.
// Keep the subject's type spelling in diagnostics.
case_enum_decl :: proc(e: ^Emitter, ty: string) -> (^Enum_Decl, bool) {
    return find_enum_decl(e, resolved_zero_type_text(e, ty))
}

emit_exhaustive_enum_tail :: proc(e: ^Emitter, form: CST_Form) -> (Compile_Error, bool) {
    if len(form.items) < 3 || form.items[1].kind != .Symbol {
        return {message = "expected case subject and enum variants", span = form.span}, false
    }
    subject := map_name(form.items[1].text)
    defer delete(subject)
    ty, known := lookup_local_type(e, subject)
    decl, found := case_enum_decl(e, ty)
    if !known || !found {
        return {message = "case without a default requires a known Kvist enum", span = form.span}, false
    }
    display, _ := strings.replace_all(ty, "__", ".", context.temp_allocator)
    if case_type_shadowed(e, ty) {
        return {message = fmt.tprintf("case needs a default because a local declaration shadows %s", display), span = form.span}, false
    }
    labels := form.items[2:]
    names := make(map[string]int)
    defer delete(names)
    values: map[int]string
    defer delete(values)
    for variant, i in decl.variants {
        names[variant.source_name] = i
        if !variant.has_value { continue }
        // Odin permits aliases. Equal discriminants make one arm
        // unreachable even when the syntax names every variant.
        n, valid := repl_plan_parse_int(variant.value.text)
        if variant.value.kind != .Number || !valid {
            return {
                message = fmt.tprintf("case for %s needs a default because .%s has no known integer literal value", display, variant.source_name),
                span = form.span,
            }, false
        }
        if previous, repeated := values[n]; repeated {
            return {
                message = fmt.tprintf("case for %s needs a default because .%s and .%s share value %d", display, previous, variant.source_name, n),
                span = form.span,
            }, false
        }
        values[n] = variant.source_name
    }
    seen := make([]bool, len(decl.variants))
    defer delete(seen)
    last := ""
    for label in labels {
        if !enum_case_label(label) {
            return {message = "case without a default expects .Variant labels", span = label.span}, false
        }
        i, exists := names[label.text[1:]]
        if !exists {
            return {message = fmt.tprintf("unknown case variant %s for %s", label.text, display), span = label.span}, false
        }
        if seen[i] {
            return {message = fmt.tprintf("duplicate case variant %s for %s", label.text, display), span = label.span}, false
        }
        seen[i] = true
        last = decl.variants[i].name
    }
    if len(labels) != len(decl.variants) {
        missing: [dynamic]string
        defer delete(missing)
        for variant, i in decl.variants {
            if !seen[i] { append(&missing, fmt.tprintf(".%s", variant.source_name)) }
        }
        return {
            message = fmt.tprintf("non-exhaustive case for %s, missing %s", display, strings.join(missing[:], ", ", context.temp_allocator)),
            span = form.span,
        }, false
    }

    // Verify the cardinality again after Odin has substituted any remaining
    // generic types. This check has no runtime cost.
    emit_line_mapped(e, fmt.tprintf(
        `#assert(len(type_of(%s)) == %d, "case coverage changed after type resolution")`, subject, len(labels),
    ), form.span)
    // Every earlier test failed. Only the final discriminant can enter
    // the last body. An invalid Odin value must not silently select it.
    emit_line_mapped(e, fmt.tprintf(
        "if %s != .%s {{ panic(\"invalid enum value in exhaustive case\") }}", subject, last,
    ), labels[len(labels)-1].span)
    return {}, true
}
