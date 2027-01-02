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

// A scope with no Type arguments never needs this index. Include non-type
// declarations too. A later binding can hide an earlier type in the REPL.
// Positions are one-based, as in CST_Form.typed_declaration.
typed_macro_position :: proc(name: string) -> u32 {
    scope := active_compile_scope
    if scope == nil { return 0 }
    if scope.positions == nil {
        scope.positions = make(map[string]u32)
        for top, i in scope.imported_declarations {
            if name, declared := decl_symbol_name(top.form); declared {
                scope.positions[name] = u32(len(scope.declarations)+i+1)
            }
        }
        for top, i in scope.declarations {
            decl := top.form
            if len(decl.items) >= 2 && decl.items[1].kind == .Symbol &&
               is_top_level_decl_head(decl_head_name(decl)) {
                scope.positions[decl.items[1].text] = u32(i+1)
            }
        }
    }
    if id := scope.positions[name]; id != 0 { return id }
    // Only a pending generator can see additional declarations. They
    // introduce no package exports and never replace a source binding.
    for top, i in scope.generated_types {
        if top.source_path != scope.generator_path { continue }
        switch decl_head_name(top.form) {
        case "defstruct", "defstruct-", "defenum", "defenum-", "defunion", "defunion-":
            if declared, ok := decl_symbol_name(top.form); ok && declared == name {
                return u32(len(scope.declarations)+len(scope.imported_declarations)+i+1)
            }
        }
    }
    return 0
}

typed_macro_declaration :: proc(id: u32) -> (CST_Top_Form, bool) {
    scope := active_compile_scope
    if scope == nil || id == 0 || id == max(u32) { return {}, false }
    i := int(id-1)
    if i < len(scope.declarations) { return scope.declarations[i], true }
    i -= len(scope.declarations)
    if i < len(scope.imported_declarations) { return scope.imported_declarations[i], true }
    i -= len(scope.imported_declarations)
    if i >= len(scope.generated_types) { return {}, false }
    return scope.generated_types[i], true
}

// Only member binding may look through a pointer for visibility. A
// successful lookup with ID zero permits binding the original type but
// grants no access to the pointee's fields or variants.
typed_macro_resolve_type :: proc(ref: CST_Form, member := false) -> (u32, bool) {
    // An imported macro may pass a caller's bound Type through helpers.
    // It cannot use a constructed name to look up an unrelated caller type.
    imported := active_compile_helpers != nil && active_compile_helpers.imported_macro &&
                (ref.typed_declaration == 0 || ref.member_origin != .None)
    current := ref
    indirect := false
    // Session declarations may replace an earlier declaration. Follow
    // simple aliases only. Every link must have package visibility.
    for _ in 0..<64 {
        if member {
            // Aliases can introduce a pointer at any link. Only the
            // original syntax has the spelling and import provenance
            // needed to check visibility in the declaring package.
            base, pointer := native_match_pointee(current)
            current = base
            indirect = indirect || pointer
        }
        if indirect && native_match_builtin_target(current) { return 0, true }
        if current.kind != .Symbol || current.text == "" { return 0, false }
        if !indirect && (type_text_is_builtin_odin_scalar(current.text) || current.text == "Data") {
            return max(u32), true
        }
        if imported && current.source_text == "" { return 0, false }
        id := typed_macro_position(current.text)
        if id == 0 { return 0, false }
        top, found := typed_macro_declaration(id)
        if !found { return 0, false }
        decl := top.form
        if unresolved_package_name(decl, current) { return 0, false }
        if planning_native_match() && !native_match_visible(top) { return 0, false }
        switch decl_head_name(decl) {
        case "defstruct", "defstruct-", "defenum", "defenum-", "defunion", "defunion-":
            if indirect { return 0, true }
            return id, true
        case "def", "def-":
            if len(decl.items) != 3 { return 0, false }
            imported = decl.items[1].source_text != ""
            current = decl.items[2]
            if decl_head_name(current) == "distinct" && len(current.items) == 2 {
                current = current.items[1]
            }
        case: return 0, false
        }
    }
    return 0, false
}

typed_macro_origin :: proc(form: CST_Form) -> (CST_Top_Form, bool) {
    return typed_macro_declaration(form.typed_declaration)
}

// Delay only a discoverable top-level defn whose Type argument is missing.
// Never evaluate a macro or its scalar arguments speculatively.
pending_type_generator :: proc(form: CST_Form, macros: []User_Macro) -> bool {
    if len(form.items) < 2 { return false }
    decl, ok := find_call_macro(macros, form.items[0])
    if !ok || len(form.items)-1 < len(decl.params.kinds) { return false }
    for kind, i in decl.params.kinds {
        if kind != .Type { continue }
        arg := form.items[i+1]
        if arg.kind != .Symbol { continue }
        if _, visible := typed_macro_resolve_type(arg); !visible { return true }
    }
    return false
}

Pending_Type_Generator :: struct {
    position, macro_count: int,
}

// Finish each import prefix before publishing it. Keep output order,
// lexical macro visibility and the original (unexpanded) scalar helpers.
finish_type_generators :: proc(
    pending: []Pending_Type_Generator, expanded: []CST_Top_Form,
    macros: []User_Macro, generated: ^Generated_Collections,
) -> (Compile_Error, bool) {
    if len(pending) == 0 { return {}, true }
    scope := active_compile_scope
    scope.generated_types = expanded
    defer {
        scope.generated_types = nil
        scope.generator_path = ""
    }
    for request in pending {
        top := &expanded[request.position]
        scope.generator_path = top.source_path
        visible := macros[:request.macro_count]
        result, issue, ok := macroexpand_cst_form_with_macros(top.form, visible)
        when CORE_COLLECTIONS {
            if ok { issue, ok = resolve_generated_collections(generated, top.source_path, &result, visible) }
        }
        if !ok {
            issue.source_path, issue.source_file = top.source_path, top.source_file
            return issue, false
        }
        top.form = result
    }
    return {}, true
}
