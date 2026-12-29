package kvist

import "core:os"
import "core:strings"

// Single-file output mixes the library with its callers. Capture exact
// declaration boundaries during emission, including generated procedures.
// Keep checking the complete library before choosing what to link.
Flat_Collections :: struct {
    origins: map[string]string,
    parts: [dynamic]Collection_Part,
    includes_data_collections: bool,
}

Collection_Part :: struct {
    name: string,
    start, end, lines: int,
    map_start, map_end: int,
    needed: bool,
}

// Match the installed directory and check every declaration before
// admitting a library. A local package or import alias named core stays
// intact, as does a library with initialization or other side effects.
add_flat_library :: proc(link: ^Flat_Collections, decls: []IR_Decl, package_name: string) -> bool {
    installed := installed_collection_root(package_name)
    defer delete(installed)
    if installed == "" { return false }
    group: IR_Package_Group
    defer delete(group.decls)
    for decl in decls {
        path, _ := os.split_path(decl.source_path)
        if path == installed { append(&group.decls, decl) }
    }
    if len(group.decls) == 0 || !collection_group_is_pure(group) { return false }
    for decl in group.decls {
        if decl.kind == .Proc { link.origins[decl.proc_decl.name] = decl.source_path }
        if decl.kind == .Const { link.origins[decl.const_decl.name] = decl.source_path }
    }
    return true
}

flat_collection_origins :: proc(link: ^Flat_Collections, decls: []IR_Decl) {
    core, coll := false, false
    for decl in decls {
        dir, _ := os.split_path(decl.source_path)
        _, name := os.split_path(dir)
        if name == "core" { core = true }
        if CORE_COLLECTIONS && name == "coll" { coll = true }
        if core && coll { break }
    }
    if !core && !coll { return }
    link.origins = make(map[string]string)
    // The collection implementation and its Data helpers form a pair.
    // Explicit core procedures can also be imported on their own.
    if coll {
        link.includes_data_collections = add_flat_library(link, decls, "coll") &&
                                         add_flat_library(link, decls, "data/collections")
        if !link.includes_data_collections { clear(&link.origins) }
    }
    if core { add_flat_library(link, decls, "core") }
}

begin_collection_part :: proc(link: ^Flat_Collections, e: ^Emitter, name: string) {
    append(&link.parts, Collection_Part{
        name = name, start = len(strings.to_string(e.builder)), lines = e.line,
        map_start = len(e.source_map^),
    })
}

end_collection_part :: proc(link: ^Flat_Collections, e: ^Emitter) {
    part := &link.parts[len(link.parts)-1]
    part.end = len(strings.to_string(e.builder))
    part.lines = e.line - part.lines
    part.map_end = len(e.source_map^)
}

// Exclude only leading documentation inside a known library declaration.
// A mention of Data there says nothing about the generated signature.
collection_part_code :: proc(output: string, part: Collection_Part) -> string {
    code := output[part.start:part.end]
    for strings.has_prefix(code, "//") {
        newline := strings.index_byte(code, '\n')
        if newline < 0 { break }
        code = code[newline+1:]
    }
    return code
}

collection_uses_data :: proc(names: map[string]bool) -> bool {
    for name in names {
        if name == "Data" || strings.has_prefix(name, "Data_") ||
           strings.has_prefix(name, "kvist_data_") || strings.has_prefix(name, "KVIST_DATA_") { return true }
    }
    return false
}

link_flat_collections :: proc(link: ^Flat_Collections, e: ^Emitter) {
    if len(link.parts) == 0 || parallel_helpers_needed(e.features^) { return }
    output := strings.to_string(e.builder)
    names := make(map[string]bool)
    defer delete(names)
    start := 0
    for part in link.parts {
        collect_odin_names(output[start:part.start], &names)
        start = part.end
    }
    collect_odin_names(output[start:], &names)
    // Follow references from actual callers, including every member of
    // each unresolved Odin overload and nested callback specializations.
    for changed := true; changed; {
        changed = false
        for &part in link.parts {
            if part.needed || !names[part.name] { continue }
            part.needed = true
            collect_odin_names(collection_part_code(output, part), &names)
            changed = true
        }
    }

    // Some wrappers use raw Odin to call the Data runtime. Check actual
    // identifiers too, even when an individual wrapper sets no features.
    if link.includes_data_collections && !e.features.data_decode && len(e.features.data_literals) == 0 && !collection_uses_data(names) {
        e.features.data_type = false
        if !names["keyword"] { e.features.keyword_type = false }
    }

    // Nested source map entries may be out of line order. Their original
    // insertion positions still belong to disjoint declaration ranges.
    builder := strings.builder_make()
    start = 0
    read, write, removed := 0, 0, 0
    entries := e.source_map^[:]
    for i in 0..=len(link.parts) {
        // Use the end of the file as the last boundary.
        part := Collection_Part{start = len(output), end = len(output), map_start = len(entries), map_end = len(entries)}
        if i < len(link.parts) { part = link.parts[i] }
        if part.needed { continue }
        strings.write_string(&builder, output[start:part.start])
        start = part.end
        for read < part.map_start {
            entry := entries[read]
            entry.generated_start_line -= removed
            entry.generated_end_line -= removed
            entries[write] = entry
            read += 1
            write += 1
        }
        for entry in entries[part.map_start:part.map_end] { delete(entry.source_path) }
        read = part.map_end
        removed += part.lines
    }
    resize(e.source_map, write)
    e.line -= removed
    strings.builder_destroy(&e.builder)
    e.builder = builder
}
