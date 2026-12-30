package kvist

import "core:fmt"
import "core:strings"

// A top-level source macro can emit constants and procedures after several expansions.
// Keep the caller's original package and any unresolved member references
// until the actual declarations are available. Never evaluate a generator
// a second time merely to discover its output.
Generated_Members :: struct {
    owners: map[string]string,
    candidates: map[string]bool,
    packages: map[string]Generated_Package,
    pending: [dynamic]Pending_Member,
    current_path: string,
    aliases: []Alias_Prefix,
    finished: bool,
}

Generated_Package :: struct {
    names, exports, bindings: [dynamic]string,
}

Pending_Member :: struct {
    prefix, alias, name, path: string,
    span: Span,
}

@(thread_local)
discovering_members: ^Generated_Members

record_member_scope :: proc(forms: []CST_Top_Form, prefix: string) {
    state := discovering_members
    if state == nil { return }
    for top in forms {
        head := decl_head_name(top.form)
        if head == "" || head == "package" || head == "import" || head == "odin" ||
           head == "@exports" || is_top_level_decl_head(head) || derivation_request(top.form) { continue }
        owner := strings.clone(prefix)
        state.candidates[owner] = true
        for item in forms {
            if item.source_path not_in state.owners { state.owners[strings.clone(item.source_path)] = owner }
        }
        return
    }
}

// Checking a package without a potential generator remains immediate.
// For a candidate, bind the canonical name now and require proof of a
// public declaration before publishing a snapshot or emitting any code.
defer_member_lookup :: proc(alias: Alias_Prefix, name: string, span: Span) -> bool {
    state := discovering_members
    if state == nil || state.finished || !state.candidates[alias.prefix] { return false }
    append(&state.pending, Pending_Member{
        prefix = strings.clone(alias.prefix), alias = strings.clone(alias.alias),
        name = strings.clone(name), span = span, path = strings.clone(state.current_path),
    })
    return true
}

discover_expanded_members :: proc(top: CST_Top_Form, forms: []CST_Form) {
    state := discovering_members
    if state == nil || state.finished || is_top_level_decl_head(decl_head_name(top.form)) { return }
    owner, found := state.owners[top.source_path]
    if !found || owner == "" { return }
    pkg := state.packages[owner]
    for form in forms {
        head := decl_head_name(form)
        if head != "defn" && head != "defn-" && head != "def" && head != "def-" { continue }
        name, ok := decl_symbol_name(form)
        if !ok || member_already_qualified(owner, name) { continue }
        append_unique_string_clone(&pkg.names, name)
        if head == "def" || head == "def-" { append_unique_string_clone(&pkg.bindings, name) }
        if is_public_decl_head(head) { append_unique_string_clone(&pkg.exports, name) }
    }
    if len(pkg.names) > 0 { state.packages[owner] = pkg }
}

member_already_qualified :: proc(owner, name: string) -> bool {
    return strings.has_prefix(name, owner) && strings.has_prefix(name[len(owner):], "__")
}

publish_generated_exports :: proc(state: ^Generated_Members, aliases: []Alias_Prefix) {
    for &alias in aliases {
        if pkg, ok := state.packages[alias.prefix]; ok {
            for name in pkg.exports { append_unique_string_clone(&alias.exports, name) }
        }
    }
}

finish_generated_members :: proc(expanded: []CST_Top_Form, imports: ^Root_Imports) -> (Compile_Error, bool) {
    state := discovering_members
    if state == nil || state.finished { return {}, true }
    state.finished = true
    for ref in state.pending {
        pkg := state.packages[ref.prefix]
        if !contains_text(pkg.exports[:], ref.name) {
            return {
                message = fmt.tprintf("source package member is private or undefined: %s.%s", ref.alias, ref.name),
                span = ref.span, source_path = ref.path,
            }, false
        }
    }
    if len(state.packages) == 0 { return {}, true }
    publish_generated_exports(state, state.aliases)
    if imports != nil {
        for &scope in imports.index.scopes { publish_generated_exports(state, scope.aliases[:]) }
    }
    // Resolve newly introduced names in declarations in the originating
    // package, including forward references in sibling files. Reuse normal
    // lexical shadowing rules. Pre-existing package names stay canonical.
    for owner, pkg in state.packages {
        index := index_rewrite_locals(pkg.names[:])
        defer delete(index.declarations)
        // Expanded declarations may be rewritten in any order. Remember
        // their binding roots before adding any package prefixes.
        for name in pkg.bindings { index.declarations[name] = true }
        for &top in expanded {
            if state.owners[top.source_path] != owner { continue }
            head := decl_head_name(top.form)
            // A declaration can also be consumed by a sibling registration
            // (e.g. reducible-from), an overload or a named transform.
            if is_extension_registration(head) {
                form, err, valid := rewrite_form_symbols(top.form, &index, nil, owner)
                if !valid {
                    err.source_path, err.source_file = top.source_path, top.source_file
                    return err, false
                }
                top.form = form
                continue
            }
            if head != "defn" && head != "defn-" && head != "def" && head != "def-" &&
               head != "defvar" && head != "defvar-" && head != "deftransform" && head != "deftransform-" { continue }
            if _, ok := decl_symbol_name(top.form); !ok { continue }
            // Strip only the package prefix. The colon in a typed binding
            // such as rank: is syntax and must survive the second pass.
            original := top.form.items[1].text
            if member_already_qualified(owner, original) { top.form.items[1].text = original[len(owner)+2:] }
            resolved, err, valid := rewrite_package_top_form(top, &index, nil, nil, owner)
            top.form.items[1].text = original
            if !valid {
                err.source_path, err.source_file = top.source_path, top.source_file
                return err, false
            }
            top = resolved
        }
    }
    return {}, true
}
