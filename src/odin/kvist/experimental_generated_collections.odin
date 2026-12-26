package kvist

import "core:strings"

// A macro can construct a symbol without spelling the operation anywhere
// in the source. Bind such calls in the caller's lexical scope, after
// ordinary expansion. Keep the discovery state in the compilation arena.
Generated_Collections :: struct {
    scopes: map[string]Generated_Collection_Scope,
    missing: map[string]bool,
}

Generated_Collection_Scope :: struct {
    aliases: [dynamic]Alias_Prefix,
    names, qualified: [dynamic]string,
    loaded: bool,
}

record_collection_scope :: proc(
    state: ^Generated_Collections, forms: []CST_Top_Form, locals: []string, aliases: []Alias_Prefix,
) {
    if state == nil || len(forms) == 0 { return }
    scope: Generated_Collection_Scope
    for alias in aliases {
        if alias.alias == CORE_COLLECTION_ALIAS {
            scope.loaded = true
            for name in alias.refer_names { append(&scope.names, strings.clone(name)) }
        } else if alias.core_import {
            append(&scope.qualified, strings.clone(alias.alias))
            for name in alias.refer_names {
                if contains_text(core_collection_names, name) { append(&scope.names, strings.clone(name)) }
            }
        } else {
            continue
        }
        append(&scope.aliases, clone_alias_prefix(alias))
    }
    if !scope.loaded {
        names, _ := core_collection_referrals(nil, locals, aliases)
        append(&scope.names, ..names[:])
        // A provisional binding lets the normal rewriter distinguish
        // a real core reference from a lexical variable with that name.
        append(&scope.aliases, Alias_Prefix{
            alias = CORE_COLLECTION_ALIAS, prefix = CORE_COLLECTION_ALIAS,
            exports = clone_string_slice(core_collection_names), refer_names = names,
            allow_unqualified_exports = true,
        })
    }
    if state.scopes == nil { state.scopes = make(map[string]Generated_Collection_Scope) }
    for top in forms {
        if _, known := state.scopes[top.source_path]; !known {
            state.scopes[strings.clone(top.source_path)] = scope
        }
    }
}

generated_call_changed :: proc(before, after: CST_Form) -> bool {
    if before.kind == .List && len(before.items) > 0 && len(after.items) > 0 &&
       before.items[0].text != after.items[0].text { return true }
    if len(before.items) != len(after.items) { return false }
    for item, i in before.items {
        if len(item.items) > 0 && generated_call_changed(item, after.items[i]) { return true }
    }
    return false
}

resolve_generated_collections :: proc(
    state: ^Generated_Collections, path: string, form: ^CST_Form, macros: []User_Macro,
) -> (Compile_Error, bool) {
    if state == nil { return {}, true }
    scope, known := state.scopes[path]
    if !known || !core_collection_call(form^, false, scope.names[:], scope.qualified[:], false) {
        return {}, true
    }
    resolved, err, ok := rewrite_top_form({form = form^}, nil, nil, scope.aliases[:], "")
    if !ok { return err, false }
    if !generated_call_changed(form^, resolved.form) { return {}, true }
    if !scope.loaded {
        if state.missing == nil { state.missing = make(map[string]bool) }
        state.missing[path] = true
        return {}, true
    }
    // reduce, distinct and into are themselves library macros. Their
    // arguments have already expanded, including any user macros.
    expanded, expansion_err, expanded_ok := macroexpand_cst_form_with_macros(resolved.form, macros)
    if !expanded_ok { return expansion_err, false }
    form^ = expanded
    return {}, true
}

has_macro_definition :: proc(forms: []CST_Top_Form) -> bool {
    for top in forms {
        if is_defmacro_form(top.form) { return true }
    }
    return false
}

expand_interactive_form :: proc(
    form: CST_Form, macros: []User_Macro, aliases: []Alias_Prefix,
) -> (CST_Form, Compile_Error, bool) {
    expanded, err, ok := macroexpand_cst_form_with_macros(form, macros)
    when EXPERIMENTAL_EXTENSIONS {
        if ok && len(aliases) > 0 && aliases[len(aliases)-1].alias == CORE_COLLECTION_ALIAS && core_collection_call(expanded) {
            state: Generated_Collections
            record_collection_scope(&state, []CST_Top_Form{{form = form}}, nil, aliases)
            err, ok = resolve_generated_collections(&state, "", &expanded, macros)
        }
    }
    return expanded, err, ok
}
