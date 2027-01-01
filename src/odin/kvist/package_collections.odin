package kvist

import "core:os"
import "core:strings"

// The library still goes through ordinary resolution, lifetime analysis
// and emission. Link a smaller view only after seeing the actual callers,
// including specialized procedures and calls copied from other packages.
// Retain the full package for cache publication and dependency tracking.
Collection_Link :: struct {
    active: bool,
    coll, data: int,
    complete: Emit_Result,
    selected: Emitter_Features,
}

installed_collection_root :: proc(package_name: string) -> string {
    dir, ok := resolve_kvist_source_package_from_installed(".", package_name)
    if !ok { return "" }
    defer delete(dir)
    absolute, err := os.get_absolute_path(dir, context.allocator)
    if err != nil { return "" }
    return absolute
}

collection_group_is_pure :: proc(group: IR_Package_Group) -> bool {
    if group.is_root || len(group.emitted.warnings) > 0 || group.features.runtime_defs ||
       len(group.features.data_literals) > 0 { return false }
    for decl in group.decls {
        #partial switch decl.kind {
        case .Import:
            // An arbitrary Odin import could install package initializers.
            if unquote_string(decl.import_decl.path) != "base:intrinsics" { return false }
        case .Proc:
            for directive in decl.proc_decl.prefix_directives {
                if directive != "#force_inline" { return false }
            }
            if len(decl.proc_decl.suffix_directives) != 0 { return false }
        case .Enum:
            // A named enum has no initializer. Keep it when a signature or body refers to it.
            continue
        case .Const:
            if !decl.const_decl.is_overload { return false }
        case:
            return false
        }
    }
    return true
}

// Strings, raw Odin and comments may keep a declaration conservatively.
// A specialized name containing the original name is a different token.
collect_odin_names :: proc(text: string, names: ^map[string]bool) {
    for i := 0; i < len(text); {
        if !odin_identifier_start(text[i]) { i += 1; continue }
        end := i+1
        for end < len(text) && odin_identifier_continue(text[end]) { end += 1 }
        names[text[i:end]] = true
        i = end
    }
}

// Follow the actual calls in the complete, unqualified package, including
// helpers called by other helpers and every candidate of unresolved overloads.
// The same text is available on a cache hit and a fresh compilation.
follow_collection_references :: proc(output: string, needed: ^map[string]bool) {
    lines := strings.split_lines(output, context.allocator)
    defer delete(lines)
    visited := make(map[string]bool)
    defer delete(visited)
    for changed := true; changed; {
        changed = false
        active := false
        for line in lines {
            if name := top_level_odin_symbol(line); name != "" {
                active = needed^[name] && !visited[name]
                if active {
                    visited[name] = true
                    changed = true
                }
            }
            if active { collect_odin_names(line, needed) }
        }
    }
}

collection_link_view :: proc(
    groups: []IR_Package_Group, program: IR_Program, import_cache: ^Emitter_Import_Cache,
) -> Collection_Link {
    coll, data := -1, -1
    for group, i in groups {
        _, name := os.split_path(group.source_root)
        if name == "coll" { coll = i }
        if name == "collections" { data = i }
    }
    if coll < 0 || data < 0 { return {} }
    for idx, i in ([2]int{coll, data}) {
        package_name := "coll" if i == 0 else "data/collections"
        absolute := installed_collection_root(package_name)
        defer delete(absolute)
        if absolute == "" || groups[idx].source_root != absolute || !collection_group_is_pure(groups[idx]) { return {} }
    }

    needed := make(map[string]bool)
    defer delete(needed)
    for group, i in groups {
        if i == coll || i == data { continue }
        collect_odin_names(group.emitted.output, &needed)
    }
    follow_collection_references(groups[coll].emitted.output, &needed)
    for name in groups[data].symbols {
        if needed[name] { return {} }
    }
    selected: [dynamic]IR_Decl
    defer delete(selected)
    append(&selected, IR_Decl{kind = .Package, package_name = groups[coll].id})
    for decl in groups[coll].decls {
        if name := decl_name(decl); name != "" && !needed[name] { continue }
        append(&selected, decl)
    }
    view := Collection_Link{coll = coll, data = data}
    emitted, _, ok := emit_selected_decls_with_source_map(
        program.decls[:], selected[:], suppress_shared_helpers = true,
        aggregate_features = &view.selected, data_literal_prefix = groups[coll].id,
        analysis_prepared = true, shared_import_cache = import_cache,
        direct_returns = program.direct_returns,
    )
    if !ok || len(emitted.warnings) > 0 || view.selected.data_type ||
       view.selected.runtime_defs || len(view.selected.data_literals) > 0 { return {} }
    // Check the emitted result, including indirect references, against
    // the original symbol tables. Fall back if any dependency is missing.
    referenced := make(map[string]bool)
    defer delete(referenced)
    collect_odin_names(emitted.output, &referenced)
    for name in groups[coll].symbols {
        if referenced[name] && !needed[name] { return {} }
    }
    for name in groups[data].symbols {
        if referenced[name] { return {} }
    }
    view.active = true
    view.complete = groups[coll].emitted
    groups[coll].emitted = emitted
    return view
}
