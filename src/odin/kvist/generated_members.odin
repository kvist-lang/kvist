package kvist

import "core:fmt"
import "core:strings"

// A top-level source macro can emit declarations after several expansions.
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
    declarations: [dynamic]CST_Top_Form, // Borrow expanded forms until package resolution.
    exports: [dynamic]string,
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

// A public binding can use a constructor from another package, possibly
// revealed by expanding its initializer. Require proof of the exact field
// before publishing a snapshot, even when the package has no generator.
defer_member_lookup :: proc(alias: Alias_Prefix, name: string, span: Span) -> bool {
    state := discovering_members
    if state == nil || state.finished { return false }
    if !state.candidates[alias.prefix] {
        dot := strings.index(name, ".")
        if dot <= 0 || !contains_text(alias.exports[:], name[:dot]) { return false }
    }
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
        if !is_top_level_decl_head(head) || is_macro_decl_head(head) { continue }
        name, ok := decl_symbol_name(form)
        if !ok || member_already_qualified(owner, name) { continue }
        append(&pkg.declarations, CST_Top_Form{form = form})
    }
    if len(pkg.declarations) > 0 { state.packages[owner] = pkg }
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

// An initializer can now name a record from a different package. Use the
// canonical names on both declarations and the same field checks as for
// local constructors. Index only when a dotted reference needs proof.
expanded_binding_fields :: proc(expanded: []CST_Top_Form, pending: []Pending_Member) -> (paths: map[string]bool) {
    requested: map[string]bool
    defer delete(requested)
    for ref in pending {
        if dot := strings.index(ref.name, "."); dot > 0 {
            requested[fmt.tprintf("%s__%s", ref.prefix, ref.name[:dot])] = true
        }
    }
    if len(requested) == 0 { return }
    records: map[string]CST_Form
    defer delete(records)
    bindings: [dynamic]CST_Form
    defer delete(bindings)
    for top in expanded {
        form := top.form
        if i, ok := symbols_defstruct_field_index(form); ok {
            records[form.items[1].text] = form.items[i]
            continue
        }
        head := decl_head_name(form)
        if head != "def" && head != "defvar" { continue }
        if name, ok := decl_symbol_name(form); ok && requested[name] { append(&bindings, form) }
    }
    names: [dynamic]string
    defer delete(names)
    for form in bindings {
        name, _ := decl_symbol_name(form)
        append_binding_field_paths(&names, records, form, name)
    }
    for name in names { paths[name] = true }
    return
}

finish_generated_members :: proc(expanded: []CST_Top_Form, imports: ^Root_Imports) -> (Compile_Error, bool) {
    state := discovering_members
    if state == nil || state.finished { return {}, true }
    state.finished = true
    // Resolve newly introduced names in declarations in the originating
    // package, including forward references in sibling files. Reuse normal
    // lexical shadowing rules. Pre-existing package names stay canonical.
    for owner, &pkg in state.packages {
        // Index the entire expansion before rewriting any declaration.
        // Generated types, bindings and functions follow the same scope
        // and visibility rules as their handwritten counterparts.
        declarations := pkg.declarations[:]
        names := collect_local_decl_names(declarations)
        defer delete(names)
        pkg.exports = collect_public_decl_names(declarations)
        index := index_rewrite_locals(names[:], declarations)
        defer delete(index.declarations)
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
            // Reuse normal package resolution for all declarations that
            // can refer to a generated member. Macros already expanded.
            if !is_top_level_decl_head(head) || is_macro_decl_head(head) { continue }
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
    // Generated bindings acquire their canonical prefix in the pass above.
    // Check their field paths before publishing any exports to the cache.
    fields := expanded_binding_fields(expanded, state.pending[:])
    defer delete(fields)
    for ref in state.pending {
        pkg := state.packages[ref.prefix]
        if !contains_text(pkg.exports[:], ref.name) &&
           (len(fields) == 0 || !fields[fmt.tprintf("%s__%s", ref.prefix, ref.name)]) {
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
    return {}, true
}
