package kvist

// Package members need a canonical name before macro expansion. Recognize
// only proven defn templates, including macros reached through a second
// import of a package whose syntax trees have already been transferred.
record_generated_defns :: proc(
    forms: []CST_Top_Form, local: map[string]int, packages: []Loaded_Source_Package,
    aliases: []Alias_Prefix, package_name: string, locals, exports: ^[dynamic]string,
) {
    for top in forms {
        form := top.form
        head := decl_head_name(form)
        if head == "" || is_top_level_decl_head(head) { continue }
        slot := local[head]
        if slot == 0 && !contains_text(locals[:], head) {
            resolved, _, ok := rewrite_symbol_text(head, nil, aliases, "", form.span, true)
            if !ok || resolved == head { continue }
            for pkg in packages {
                if index, found := pkg.generators[resolved]; found {
                    slot = index
                    break
                }
            }
        }
        if slot < 1 || slot >= len(form.items) || form.items[slot].kind != .Symbol { continue }
        name := form.items[slot].text
        if !contains_text(locals[:], name) { append(locals, name) }
        append_unique_string_clone(exports, name)
        for &alias in aliases {
            if alias.alias == package_name { append_unique_string_clone(&alias.exports, name) }
        }
    }
}
