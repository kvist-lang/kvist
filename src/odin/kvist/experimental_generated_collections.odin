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
    package_prefix := "",
) {
    if state == nil || len(forms) == 0 { return }
    scope: Generated_Collection_Scope
    // Use the same precedence as ordinary calls. An imported package's
    // own procedures have already acquired their canonical prefix.
    if package_prefix != "" {
        local := Alias_Prefix{alias = "__kvist_generated_local"}
        for name in core_collection_names {
            if contains_text(locals, name) { append(&local.refer_names, name) }
        }
        if len(local.refer_names) > 0 {
            local.exports = local.refer_names
            local.prefix = strings.clone(package_prefix)
            local.allow_unqualified_exports = true
            append(&scope.names, ..local.refer_names[:])
            append(&scope.aliases, local)
        }
    }
    for alias in aliases {
        if !alias.core_import && !alias.allow_unqualified_exports { continue }
        selected := Alias_Prefix{
            alias = strings.clone(alias.alias),
            prefix = strings.clone(alias.prefix),
            core_import = alias.core_import,
            allow_unqualified_exports = alias.allow_unqualified_exports,
        }
        for name in alias.refer_names {
            if !contains_text(core_collection_names, name) || contains_text(locals, name) { continue }
            if !alias.core_import && !contains_text(alias.exports[:], name) { continue }
            append(&selected.refer_names, strings.clone(name))
        }
        if alias.alias == CORE_COLLECTION_ALIAS {
            scope.loaded = true
            selected.exports = clone_string_slice(alias.exports[:])
        } else if alias.core_import {
            // A :refer name can precede discovery of its implementation.
            selected.exports = clone_string_slice(alias.exports[:])
            for name in selected.refer_names { append_unique_string_clone(&selected.exports, name) }
            append(&scope.qualified, selected.alias)
        } else {
            if len(selected.refer_names) == 0 { continue }
            selected.exports = clone_string_slice(alias.exports[:])
        }
        append(&scope.names, ..selected.refer_names[:])
        append(&scope.aliases, selected)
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

generated_call_changed :: proc(before, after: CST_Form, pending := false) -> bool {
    if before.kind == .List && len(before.items) > 0 && len(after.items) > 0 &&
       before.items[0].text != after.items[0].text &&
       (!pending || strings.has_prefix(after.items[0].text, CORE_COLLECTION_ALIAS + "__")) { return true }
    if len(before.items) != len(after.items) { return false }
    for item, i in before.items {
        if i > 0 && item.kind == .Symbol && core_callback_name(item.text) &&
           after.items[i].text != item.text &&
           (!pending || strings.has_prefix(after.items[i].text, CORE_COLLECTION_ALIAS + "__")) { return true }
        if len(item.items) > 0 && generated_call_changed(item, after.items[i], pending) { return true }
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
    if !scope.loaded && generated_call_changed(form^, resolved.form, true) {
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

// Interactive forms expand after loading their context. Imported user
// macros can synthesize a call, but bootstrap macros are already resolved
// without the library and must not pull it into every arr or Data session.
has_imported_collection_macro :: proc(anchor: string, forms: []CST_Top_Form) -> bool {
    if !has_macro_definition(forms) { return false }
    dir, ok := resolve_kvist_source_package_from_installed(anchor, "coll")
    if !ok { return false }
    defer delete(dir)
    for top in forms {
        if is_defmacro_form(top.form) && !core_collection_bootstrap_package(top.source_path, dir) {
            return true
        }
    }
    return false
}

// Re-expansion resolves generated calls a second time. Hide any
// weak referrals shadowed by the session in both passes. Leave cached
// aliases and the explicitly qualified package intact.
repl_collection_aliases :: proc(aliases: []Alias_Prefix, locals: ^Rewrite_Locals) -> []Alias_Prefix {
    if len(aliases) == 0 || aliases[len(aliases)-1].alias != CORE_COLLECTION_ALIAS { return aliases }
    core := aliases[len(aliases)-1]
    for name in core.refer_names {
        if !rewrite_has_local(locals, name) { continue }
        scoped := make([]Alias_Prefix, len(aliases), context.temp_allocator)
        copy(scoped, aliases)
        core.refer_names = nil
        for candidate in aliases[len(aliases)-1].refer_names {
            if !rewrite_has_local(locals, candidate) { append(&core.refer_names, candidate) }
        }
        scoped[len(scoped)-1] = core
        return scoped
    }
    return aliases
}

expand_interactive_form :: proc(
    form: CST_Form, macros: []User_Macro, aliases: []Alias_Prefix, declarations: []CST_Top_Form = nil,
) -> (CST_Form, Compile_Error, bool) {
    // Interactive definitions see the expanded package and this generation's
    // preceding definitions. Do not retain their forms across submissions.
    previous := active_macro_lookup_index
    defer active_macro_lookup_index = previous
    lookup: Macro_Lookup_Index
    if has_function_macros(macros) {
        lookup = Macro_Lookup_Index{has_functions = true, expanded = declarations, initializer = function_initializer_span(form)}
        active_macro_lookup_index = &lookup
    }
    expanded, err, ok := macroexpand_cst_form_with_macros(form, macros)
    when CORE_COLLECTIONS {
        if ok && len(aliases) > 0 && aliases[len(aliases)-1].alias == CORE_COLLECTION_ALIAS && core_collection_call(expanded) {
            state: Generated_Collections
            record_collection_scope(&state, []CST_Top_Form{{form = form}}, nil, aliases)
            err, ok = resolve_generated_collections(&state, "", &expanded, macros)
        }
    }
    return expanded, err, ok
}
