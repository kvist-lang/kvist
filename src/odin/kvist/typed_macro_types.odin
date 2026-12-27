package kvist

import "core:fmt"

// A Type is still syntax when inserted into a template. Keep the caller's
// spelling, package qualification and span, and carry the resolved declaration
// separately. A reconstructed symbol with identical text cannot inspect it.
bind_typed_macro_types :: proc(decl: User_Macro, bindings: []Macro_Binding) -> (Compile_Error, bool) {
    for kind, i in decl.params.kinds {
        if kind != .Type { continue }
        arg := &bindings[i].value
        if arg.kind == .Form && arg.form.kind == .Symbol {
            if id, ok := typed_macro_resolve_type(arg.form); ok {
                arg.form.typed_declaration = id
                continue
            }
        }
        span := arg.form.span
        if active_compile_helpers != nil && active_compile_helpers.imported_macro {
            span = macro_generated_span(span)
        }
        return {
            message = fmt.tprintf("Type parameter %s requires a visible type declaration or builtin scalar", decl.params.names[i]),
            span = span,
        }, false
    }
    return {}, true
}

typed_macro_resolve_type :: proc(ref: CST_Form) -> (u32, bool) {
    // An imported macro may pass a caller's bound Type through helpers.
    // It cannot use a constructed name to look up an unrelated caller type.
    imported := active_compile_helpers != nil && active_compile_helpers.imported_macro &&
                (ref.typed_declaration == 0 || ref.member_origin != .None)
    declarations := typed_macro_declarations()
    current := ref
    // Session declarations may replace an earlier declaration. Follow
    // simple aliases only. Every link must have package visibility.
    for _ in 0..<64 {
        if type_text_is_builtin_odin_scalar(current.text) || current.text == "Data" {
            return max(u32), true
        }
        if imported && current.source_text == "" { return 0, false }
        alias := false
        for i := len(declarations)-1; i >= 0; i -= 1 {
            decl := declarations[i].form
            if len(decl.items) < 2 || !is_symbol(decl.items[1], current.text) ||
               !is_top_level_decl_head(decl_head_name(decl)) { continue }
            if unresolved_package_name(decl, current) { return 0, false }
            switch decl_head_name(decl) {
            case "defstruct", "defstruct-", "defenum", "defenum-", "defunion", "defunion-":
                return u32(i+1), true
            case "def", "def-":
                if len(decl.items) != 3 { return 0, false }
                imported = decl.items[1].source_text != ""
                current = decl.items[2]
                if decl_head_name(current) == "distinct" && len(current.items) == 2 {
                    current = current.items[1]
                }
                if current.kind != .Symbol { return 0, false }
                alias = true
            case: return 0, false
            }
            break
        }
        if !alias { break }
    }
    return 0, false
}

typed_macro_origin :: proc(form: CST_Form) -> (CST_Top_Form, bool) {
    if form.typed_declaration == 0 || form.typed_declaration == max(u32) { return {}, false }
    declarations := typed_macro_declarations()
    i := int(form.typed_declaration - 1)
    if i < 0 || i >= len(declarations) { return {}, false }
    return declarations[i], true
}
