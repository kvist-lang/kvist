package kvist

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "core:time"
import "base:runtime"

Package_File :: struct {
    path:         string,
    path_owned:   bool,
    source:       string,
    package_name: string,
    forms:        [dynamic]CST_Top_Form,
}

package_file_slice_delete :: proc(files: []Package_File) {
    for i in 0 ..< len(files) {
        if files[i].path_owned && files[i].path != "" {
            delete(files[i].path)
        }
        if files[i].source != "" {
            delete(files[i].source)
        }
        delete_borrowed_cst_top_form_slice(&files[i].forms)
    }
    delete(files)
}

read_package_files :: proc(
    dir: string, cache: ^Core_Exports_Cache = nil,
    input_path := "", overlay: ^Root_Source = nil,
) -> ([]Package_File, Compile_Error, bool) {
    if overlay == nil && strings.has_suffix(dir, ".kvist") {
        return read_root_package_files(dir, cache)
    }

    entries, err := os.read_directory_by_path(dir, -1, context.allocator)
    if err != nil {
        return nil, Compile_Error{message = fmt.tprintf("could not read package directory: %s", dir)}, false
    }
    defer os.file_info_slice_delete(entries, context.allocator)

    paths: [dynamic]string
    input_name, replacement := "", ""
    if overlay != nil {
        _, input_name = os.split_path(input_path)
        if !strings.has_suffix(input_name, ".kvist") {
            return nil, {message = "directory inspection expects a .kvist file"}, false
        }
        // Sort a new, unsaved buffer with the same spelling as its siblings.
        // Keep the caller's spelling in locations and declarations.
        joined, problem := os.join_path({dir, input_name}, context.allocator)
        if problem != nil { return nil, {message = "could not resolve buffer path"}, false }
        replacement = joined
        append(&paths, replacement)
    }
    for entry in entries {
        if overlay != nil && entry.name == input_name { continue }
        if entry.type != .Regular {
            continue
        }
        if !strings.has_suffix(entry.name, ".kvist") {
            continue
        }
        path, join_err := os.join_path({dir, entry.name}, context.allocator)
        if join_err != nil {
            return nil, Compile_Error{message = fmt.tprintf("could not read package directory: %s", dir)}, false
        }
        append(&paths, path)
    }
    if len(paths) == 0 {
        return nil, Compile_Error{message = fmt.tprintf("source package directory contains no .kvist files: %s", dir)}, false
    }
    sorted := sorted_unique_texts(paths[:])
    defer delete(paths)
    defer delete(sorted)

    files: [dynamic]Package_File
    for candidate in sorted {
        path := candidate
        source: string
        if overlay != nil && candidate == replacement {
            path = input_path
            source = overlay.text
        } else {
            data, read_err := os.read_entire_file_from_path(path, context.allocator)
            if read_err != nil {
                return nil, Compile_Error{message = fmt.tprintf("could not read file: %s", path)}, false
            }
            source = string(data)
        }
        forms, err_forms, ok_forms := read_kvist_top_forms(source, path)
        if !ok_forms {
            return nil, err_forms, false
        }
        package_name := ""
        package_count := 0
        for top in forms {
            if decl_head_name(top.form) != "package" {
                continue
            }
            package_count += 1
            if len(top.form.items) != 2 || top.form.items[1].kind != .Symbol {
                return nil, Compile_Error{message = "package expects one symbol name", span = top.form.span}, false
            }
            package_name = top.form.items[1].text
        }
        if package_count == 0 {
            return nil, Compile_Error{message = fmt.tprintf("source package file is missing package declaration: %s", path)}, false
        }
        if package_count > 1 {
            return nil, Compile_Error{message = fmt.tprintf("source package file has duplicate package declarations: %s", path)}, false
        }
        append(&files, Package_File{path = path, path_owned = candidate != replacement, source = source, package_name = package_name, forms = forms})
    }
    return files[:], Compile_Error{}, true
}

append_source_dependency_path :: proc(paths: ^[dynamic]string, seen: ^map[string]bool, path: string) -> bool {
    absolute, absolute_err := os.get_absolute_path(path, context.allocator)
    if absolute_err != nil {
        return false
    }
    if seen[absolute] {
        delete(absolute)
        return true
    }
    seen[absolute] = true
    append(paths, strings.clone(absolute))
    return true
}

// Keep the common import spelling cheap. If an import might use comments,
// commas or whitespace after the opening parenthesis, ask the reader for
// the actual top-level paths. Missing a transitive package here would also
// hide its implicit collection dependencies from the static cache.
source_dependency_imports :: proc(source: string) -> (paths: [dynamic]string) {
    cursor := 0
    for cursor < len(source) {
        offset := strings.index(source[cursor:], "import")
        if offset < 0 { return paths }
        start := cursor + offset
        after := start + len("import")
        if start == 0 || after >= len(source) || !is_delimiter(source[after]) {
            cursor = after
            continue
        }
        if source[start-1] != '(' {
            // Skip ordinary prose and identifier suffixes. A line comment
            // or a discarded form can separate a list head.
            before := strings.trim_right(source[:start], " \t,")
            if len(before) > 0 && !strings.contains_any(before[len(before)-1:], "(\r\n") &&
               !strings.contains(before, "#_") {
                cursor = after
                continue
            }
            break
        }
        if !is_whitespace(source[after]) { break }
        quote := strings.index_any(source[after:], "\";#()\\")
        if quote < 0 || source[after+quote] != '"' { break }
        first := after + quote
        // Ambiguous or escaped paths go through the reader too. A quote
        // in a comment must never absorb a subsequent real import.
        end := strings.index_any(source[first+1:], "\"(\\\r\n")
        if end < 0 || source[first+1+end] != '"' { break }
        last := first + 1 + end
        append(&paths, unquote_string(source[first:last+1]))
        cursor = last+1
    }
    if cursor >= len(source) { return paths }

    delete_string_slice(&paths)
    forms, _, ok := read_top_forms(source)
    if !ok { return nil }
    defer delete_borrowed_cst_top_form_slice(&forms)
    for top in forms {
        if decl_head_name(top.form) != "import" { continue }
        for item in top.form.items[1:] {
            if item.kind == .String {
                append(&paths, import_path_text(item))
                break
            }
        }
    }
    return paths
}

// Keep the spelling as well as the target when resolving a link. Two
// imports can trade targets without changing the set of canonical files.
Source_Dependency_Link :: struct {
    path, target: string,
}

record_source_dependency_link :: proc(links: ^[dynamic]Source_Dependency_Link, path, target: string) {
    if links == nil || path == target { return }
    for link in links^ {
        if link.path == path { return }
    }
    append(links, Source_Dependency_Link{strings.clone(path), strings.clone(target)})
}

Dependency_Packages :: struct {
    visited: map[string]bool,
    active: [dynamic]string,
    links: ^[dynamic]Source_Dependency_Link,
}

collect_source_dependency_paths_recursive :: proc(
    package_path: string,
    packages: ^Dependency_Packages,
    seen_paths: ^map[string]bool,
    paths: ^[dynamic]string,
    coll_dir: string,
    needs_coll: ^bool,
) -> (Compile_Error, bool) {
    if packages.visited[package_path] { return {}, true }
    canonical, canonical_err := os.get_absolute_path(package_path, context.allocator)
    if canonical_err != nil {
        return Compile_Error{message = fmt.tprintf("could not resolve source dependency: %s", package_path)}, false
    }
    // The resolver joins relative imports to the path as spelled. Following
    // a link first would change the meaning of "../sibling". Traverse each
    // spelling once and deduplicate the actual files by canonical path.
    defer delete(canonical)
    // A link to an ancestor can produce endlessly growing spellings.
    // Leave diagnostics to the compiler if the walk cannot finish safely.
    if contains_text(packages.active[:], canonical) {
        return Compile_Error{message = fmt.tprintf("cyclic source dependency: %s", package_path)}, false
    }
    append(&packages.active, canonical)
    defer resize(&packages.active, len(packages.active)-1)
    packages.visited[strings.clone(package_path)] = true
    record_source_dependency_link(packages.links, package_path, canonical)

    package_files: [dynamic]string
    defer delete_string_slice(&package_files)
    package_dir := package_path
    anchor_name := ""
    if !os.is_dir(package_path) {
        package_dir, anchor_name = os.split_path(package_path)
        if package_dir == "" {
            package_dir = "."
        }
    }
    entries, entries_err := os.read_directory_by_path(package_dir, -1, context.allocator)
    if entries_err != nil {
        return Compile_Error{message = fmt.tprintf("could not read source dependency directory: %s", package_dir)}, false
    }
    defer os.file_info_slice_delete(entries, context.allocator)
    for entry in entries {
        // An explicit file import can itself be a link. Directory
        // imports select only regular files, as read_package_files does.
        if entry.type != .Regular && !(entry.type == .Symlink && entry.name == anchor_name) {
            continue
        }
        if !strings.has_suffix(entry.name, ".kvist") { continue }
        file_path, join_err := os.join_path({package_dir, entry.name}, context.allocator)
        if join_err == nil {
            append(&package_files, file_path)
            // An explicit file import scans every regular Kvist sibling
            // below, even across package names. Queue their spellings now
            // so imports between siblings do not rescan the directory.
            // Keep linked anchors separate for link recording and relative
            // resolution. A symlink file is only read if named explicitly.
            if package_path == canonical && entry.type == .Regular && !packages.visited[file_path] {
                packages.visited[strings.clone(file_path)] = true
            }
        }
    }
    if len(package_files) == 0 {
        return Compile_Error{message = fmt.tprintf("source dependency directory contains no .kvist files: %s", package_dir)}, false
    }

    odin_source_dirs: [dynamic]string
    defer {
        for dir in odin_source_dirs {
            delete(dir)
        }
        delete(odin_source_dirs)
    }
    for file_path in package_files {
        if !append_source_dependency_path(paths, seen_paths, file_path) {
            return Compile_Error{message = fmt.tprintf("could not resolve source dependency: %s", file_path)}, false
        }
        odin_source_dir, _ := os.split_path(file_path)
        if odin_source_dir == "" {
            odin_source_dir = "."
        }
        odin_source_abs, odin_source_err := os.get_absolute_path(odin_source_dir, context.allocator)
        if odin_source_err == nil && !contains_text(odin_source_dirs[:], odin_source_abs) {
            append(&odin_source_dirs, odin_source_abs)
        } else if odin_source_err == nil {
            delete(odin_source_abs)
        }

        source_data, read_err := os.read_entire_file_from_path(file_path, context.allocator)
        if read_err != nil {
            return Compile_Error{message = fmt.tprintf("could not read source dependency: %s", file_path)}, false
        }
        source := string(source_data)
        when CORE_COLLECTIONS {
            if !needs_coll^ && coll_dir != "" && !core_collection_bootstrap_package(file_path, coll_dir) {
                needs_coll^ = source_may_use_core_collections(source, len(package_files) > 1)
            }
        }
        imports := source_dependency_imports(source)
        defer delete_string_slice(&imports)
        for import_path in imports {
            if import_path != "" && is_source_import_path_from(file_path, import_path) {
                resolved, resolve_err, resolve_ok := resolve_source_import_path(file_path, import_path)
                if !resolve_ok {
                    delete(source_data)
                    return resolve_err, false
                }
                dependency_err, dependency_ok := collect_source_dependency_paths_recursive(
                    resolved,
                    packages,
                    seen_paths,
                    paths,
                    coll_dir,
                    needs_coll,
                )
                delete(resolved)
                if !dependency_ok {
                    delete(source_data)
                    return dependency_err, false
                }
            } else if import_path != "" &&
                      (os.is_absolute_path(import_path) ||
                       is_relative_odin_import_path(import_path)) {
                odin_dir := import_path
                odin_dir_owned := false
                if !os.is_absolute_path(import_path) {
                    source_dir, _ := os.split_path(file_path)
                    if source_dir == "" {
                        source_dir = "."
                    }
                    joined, join_err := os.join_path(
                        {source_dir, import_path},
                        context.allocator,
                    )
                    if join_err == nil {
                        odin_dir = joined
                        odin_dir_owned = true
                    }
                }
                if os.exists(odin_dir) && os.is_dir(odin_dir) {
                    odin_source_abs, odin_source_err := os.get_absolute_path(
                        odin_dir,
                        context.allocator,
                    )
                    if odin_source_err == nil {
                        record_source_dependency_link(packages.links, odin_dir, odin_source_abs)
                    }
                    if odin_source_err == nil &&
                       !contains_text(odin_source_dirs[:], odin_source_abs) {
                        append(&odin_source_dirs, odin_source_abs)
                    } else if odin_source_err == nil {
                        delete(odin_source_abs)
                    }
                }
                if odin_dir_owned {
                    delete(odin_dir)
                }
            }
        }
        delete(source_data)
    }

    for dir in odin_source_dirs {
        entries, entries_err := os.read_directory_by_path(dir, -1, context.allocator)
        if entries_err != nil {
            continue
        }
        for entry in entries {
            if entry.type != .Regular || !strings.has_suffix(entry.name, ".odin") {
                continue
            }
            odin_path, join_err := os.join_path({dir, entry.name}, context.allocator)
            if join_err == nil {
                _ = append_source_dependency_path(paths, seen_paths, odin_path)
                delete(odin_path)
            }
        }
        os.file_info_slice_delete(entries, context.allocator)
    }
    return Compile_Error{}, true
}

source_dependency_paths :: proc(
    path: string,
    interactive := false,
    links: ^[dynamic]Source_Dependency_Link = nil,
) -> (paths: [dynamic]string, err: Compile_Error, ok: bool) {
    packages := Dependency_Packages{visited = make(map[string]bool), links = links}
    seen_paths := make(map[string]bool)
    defer {
        for key in packages.visited {
            delete(key)
        }
        delete(packages.visited)
        delete(packages.active)
        for key in seen_paths {
            delete(key)
        }
        delete(seen_paths)
    }
    // Interactive contexts can introduce a fresh collection call at any
    // time. Static inputs can narrow the dependency graph on a cold scan.
    needs_coll := interactive
    coll_dir := ""
    when CORE_COLLECTIONS {
        coll_dir, _, _ = resolve_kvist_source_import_path(path, "kvist:coll")
    }
    defer delete(coll_dir)
    err, ok = collect_source_dependency_paths_recursive(path, &packages, &seen_paths, &paths, coll_dir, &needs_coll)
    if !ok {
        delete_string_slice(&paths)
        return nil, err, false
    }
    // Core macros participate in every file compilation, even if no
    // source file explicitly imports the library.
    core_dir, _, have_core := resolve_kvist_source_import_path(path, "kvist:core")
    defer delete(core_dir)
    if have_core {
        err, ok = collect_source_dependency_paths_recursive(core_dir, &packages, &seen_paths, &paths, coll_dir, &needs_coll)
        if !ok {
            delete_string_slice(&paths)
            return nil, err, false
        }
    }
    when CORE_COLLECTIONS {
        if needs_coll && coll_dir != "" {
            err, ok = collect_source_dependency_paths_recursive(coll_dir, &packages, &seen_paths, &paths, coll_dir, &needs_coll)
            if !ok {
                delete_string_slice(&paths)
                return nil, err, false
            }
        }
    }
    sorted := sorted_unique_texts(paths[:])
    delete(paths)
    return sorted, Compile_Error{}, true
}

validate_package_files :: proc(dir: string, files: []Package_File) -> (package_name: string, err: Compile_Error, ok: bool) {
    package_name = files[0].package_name
    for file in files[1:] {
        if file.package_name != package_name {
            return "", Compile_Error{message = fmt.tprintf("source package files must declare the same package in %s", dir)}, false
        }
    }
    return package_name, Compile_Error{}, true
}

// Sibling files share an import base. Resolve only competing spellings,
// including the implicit .kvist suffix on single-file packages.
same_source_import :: proc(importer, left, right: string) -> bool {
    if left == right { return true }
    a, _, found_a := resolve_source_import_path(importer, left)
    if !found_a { return false }
    defer delete(a)
    b, _, found_b := resolve_source_import_path(importer, right)
    if !found_b { return false }
    defer delete(b)
    return a == b
}

collect_package_import_aliases :: proc(files: []Package_File) -> (aliases: [dynamic]string, paths: [dynamic]string, err: Compile_Error, ok: bool) {
    for file in files {
        for top in file.forms {
            alias, path, ok_import := source_import_alias_and_path(top.form, file.path)
            if !ok_import {
                continue
            }
            if index, found := text_index(aliases[:], alias); found {
                if same_source_import(file.path, paths[index], path) {
                    delete(alias)
                    delete(path)
                    continue
                }
                return nil, nil, Compile_Error{message = fmt.tprintf("import alias refers to different paths in package: %s", alias), span = top.form.span}, false
            }
            append(&aliases, alias)
            append(&paths, path)
        }
        for top in file.forms {
            form := top.form
            if decl_head_name(form) != "import" {
                continue
            }
            source_alias, path, is_source_import := source_import_alias_and_path(form, file.path)
            if is_source_import {
                delete(source_alias)
                delete(path)
                continue
            }
            if len(form.items) == 3 && form.items[1].kind == .Symbol {
                alias := map_name(form.items[1].text)
                import_path := import_path_text(form.items[2])
                if index, found := text_index(aliases[:], alias); found {
                    if paths[index] == import_path {
                        delete(import_path)
                        continue
                    }
                    delete(import_path)
                    return nil, nil, Compile_Error{message = fmt.tprintf("import alias refers to different paths in package: %s", alias), span = form.items[1].span}, false
                }
                append(&aliases, alias)
                append(&paths, import_path)
            }
            if len(form.items) == 2 && form.items[1].kind == .String {
                path = import_path_text(form.items[1])
                if is_source_import_path(path) {
                    delete(path)
                    continue
                }
                alias := import_default_alias(path)
                if alias != "" {
                    if index, found := text_index(aliases[:], alias); found {
                        if paths[index] == path {
                            delete(path)
                            continue
                        }
                        delete(path)
                        return nil, nil, Compile_Error{message = fmt.tprintf("import alias refers to different paths in package: %s", alias), span = form.items[1].span}, false
                    }
                    append(&aliases, alias)
                    append(&paths, path)
                } else {
                    delete(path)
                }
            }
        }
    }
    return aliases, paths, Compile_Error{}, true
}

validate_package_conflicts :: proc(files: []Package_File) -> (Compile_Error, bool) {
    names: [dynamic]string
    defer delete(names)
    for file in files {
        for top in file.forms {
            form := top.form
            if form.kind != .List || len(form.items) < 2 || form.items[1].kind != .Symbol {
                continue
            }
            head := decl_head_name(form)
            slot := 1
            if derivation_request(form) && derivation_shape(form) {
                slot = 3
            } else if !is_top_level_decl_head(head) {
                continue
            }
            name := form.items[slot].text
            if contains_text(names[:], name) {
                return Compile_Error{
                    message = fmt.tprintf("duplicate top-level declaration in package: %s", name),
                    span = form.items[slot].span,
                    source_path = strings.clone(file.path),
                }, false
            }
            append(&names, name)
        }
    }
    aliases, paths, err_aliases, ok_aliases := collect_package_import_aliases(files)
    defer delete_string_slice(&aliases)
    defer delete_string_slice(&paths)
    if !ok_aliases {
        return err_aliases, false
    }
    for alias in aliases {
        if contains_text(names[:], alias) {
            return Compile_Error{message = fmt.tprintf("import alias conflicts with top-level declaration in package: %s", alias)}, false
        }
    }
    return Compile_Error{}, true
}

Loaded_Source_Package :: struct {
    generators: map[string]int,
    protocols: [dynamic]string,
    enum_types: [dynamic]string,
    dir: string,
    prefix: string,
    exports: [dynamic]string,
    raw_exports: [dynamic]string,
    source_aliases: [dynamic]string,
}

loaded_source_package_slice_delete :: proc(packages: ^[dynamic]Loaded_Source_Package) {
    for idx in 0 ..< len(packages^) {
        for name in packages^[idx].generators { delete(name) }
        delete(packages^[idx].generators)
        delete_string_slice(&packages^[idx].protocols)
        delete_string_slice(&packages^[idx].enum_types)
        delete(packages^[idx].dir)
        delete(packages^[idx].prefix)
        delete_string_slice(&packages^[idx].exports)
        delete_string_slice(&packages^[idx].raw_exports)
        delete_string_slice(&packages^[idx].source_aliases)
    }
    delete(packages^)
    packages^ = nil
}

loaded_source_package_forms :: proc(packages: []Loaded_Source_Package, dir: string) -> (Loaded_Forms, bool) {
    for loaded_package in packages {
        if loaded_package.dir != dir {
            continue
        }
        return Loaded_Forms{
            canonical_prefix = strings.clone(loaded_package.prefix),
            exports = clone_string_slice(loaded_package.exports[:]),
            raw_exports = clone_string_slice(loaded_package.raw_exports[:]),
            source_aliases = clone_string_slice(loaded_package.source_aliases[:]),
        }, true
    }
    return Loaded_Forms{}, false
}

// A resolved package contributes declarations only on its first load.
// Transfer the rewritten trees through each import boundary. Later loads
// use the independently stored export lists and canonical prefix.
append_loaded_declarations :: proc(result, nested: ^Loaded_Forms) {
    if len(nested.decls) == 0 do return
    if len(result.decls) == 0 {
        delete(result.decls)
        result.decls = nested.decls
    } else {
        append(&result.decls, ..nested.decls[:])
        delete(nested.decls)
    }
    nested.decls = nil
}

load_source_forms :: proc(dir, prefix: string, loaded_packages: ^[dynamic]Loaded_Source_Package, import_keys: ^[dynamic]string, visiting: ^[dynamic]string, core_exports_cache: ^Core_Exports_Cache = nil) -> (Loaded_Forms, Compile_Error, bool) {
    // One resolved source directory must produce one set of Odin declarations.
    // Re-emitting it under another import-chain prefix would split nominal type
    // identity for structs, enums, unions, and especially distinct types.
    if loaded, ok_loaded := loaded_source_package_forms(loaded_packages[:], dir); ok_loaded {
        return loaded, Compile_Error{}, true
    }
    if contains_text(visiting[:], dir) {
        cycle_start := 0
        for item, i in visiting[:] {
            if item == dir {
                cycle_start = i
                break
            }
        }
        chain: [dynamic]string
        for item in visiting[cycle_start:] {
            append(&chain, item)
        }
        append(&chain, dir)
        return Loaded_Forms{}, Compile_Error{message = fmt.tprintf("cyclic source import: %s", strings.join(chain[:], " -> ", context.allocator))}, false
    }
    append(visiting, dir)
    defer resize(visiting, len(visiting)-1)

    files, err_files, ok_files := read_package_files(dir, core_exports_cache)
    if !ok_files {
        return Loaded_Forms{}, err_files, false
    }
    defer package_file_slice_delete(files)
    err_surface, ok_surface := validate_package_files_surface_internal_call_names(files[:])
    if !ok_surface {
        return Loaded_Forms{}, err_surface, false
    }
    package_name, err_package, ok_package := validate_package_files(dir, files[:])
    if !ok_package {
        return Loaded_Forms{}, err_package, false
    }
    err_conflicts, ok_conflicts := validate_package_conflicts(files[:])
    if !ok_conflicts {
        return Loaded_Forms{}, err_conflicts, false
    }
    all_forms: [dynamic]CST_Top_Form
    defer delete(all_forms)
    for file in files {
        for top in file.forms {
            append(&all_forms, top)
        }
    }
    locals := collect_local_decl_names(all_forms[:])
    defer delete(locals)
    private_macros := collect_private_macro_decl_names(all_forms[:])
    defer delete(private_macros)
    exported := collect_public_decl_names(all_forms[:])
    defer delete(exported)
    raw_dir, err_raw_dir, ok_raw_dir := source_package_dir(dir)
    if !ok_raw_dir {
        return Loaded_Forms{}, err_raw_dir, false
    }
    defer delete(raw_dir)
    raw_exported := collect_raw_odin_decl_names_from_dir(raw_dir)
    defer delete_string_slice(&raw_exported)
    aliases: [dynamic]Alias_Prefix
    defer alias_prefix_slice_delete(&aliases)
    err_core_alias, ok_core_alias := append_core_bare_symbol_alias(&aliases, dir, core_exports_cache)
    if !ok_core_alias {
        return Loaded_Forms{}, err_core_alias, false
    }
    canonical_prefix := prefix
    if canonical_prefix == "" {
        canonical_prefix = package_name
    }
    record_member_scope(all_forms[:], canonical_prefix)
    result := Loaded_Forms{canonical_prefix = strings.clone(canonical_prefix)}
    for name in exported {
        append(&result.exports, strings.clone(name))
    }
    for name in raw_exported {
        append(&result.raw_exports, strings.clone(name))
    }
    if package_name != "" {
        self_prefix := canonical_prefix
        append_unique_string_clone(&result.source_aliases, package_name)
        if len(raw_exported) > 0 {
            raw_prefix := odin_package_import_alias(self_prefix)
            append_import_form_unique(&result.imports, import_keys, synthetic_import_decl(raw_prefix, raw_dir))
        }
        alias_exports := clone_string_slice(exported[:])
        alias_raw_exports := clone_string_slice(raw_exported[:])
        append(&aliases, Alias_Prefix{
            alias = strings.clone(package_name),
            prefix = strings.clone(self_prefix),
            raw_prefix = odin_package_import_alias(self_prefix),
            exports = alias_exports,
            raw_exports = alias_raw_exports,
            allow_unqualified_exports = false,
        })
    }

    for file in files {
        for top in file.forms {
            alias, import_path, ok_import := source_import_alias_and_path(top.form, file.path)
            if !ok_import {
                continue
            }
            resolved, err_resolve, ok_resolve := resolve_source_import_form(top, file.path, import_path, core_exports_cache)
            if !ok_resolve {
                delete(alias)
                delete(import_path)
                return result, err_resolve, false
            }
            nested_prefix := alias
            if canonical_prefix != "" {
                nested_prefix = fmt.tprintf("%s__%s", canonical_prefix, alias)
            }
            nested_import_keys: [dynamic]string
            nested, err_nested, ok_nested := load_source_forms(resolved, nested_prefix, loaded_packages, &nested_import_keys, visiting, core_exports_cache)
            delete_string_slice(&nested_import_keys)
            delete(resolved)
            if !ok_nested {
                delete(alias)
                delete(import_path)
                return result, err_nested, false
            }
            nested_exports := clone_string_slice(nested.exports[:])
            nested_raw_exports := clone_string_slice(nested.raw_exports[:])
            imported_prefix := nested.canonical_prefix
            if imported_prefix == "" {
                imported_prefix = nested_prefix
            }
            append(&aliases, Alias_Prefix{
                alias = alias,
                prefix = strings.clone(imported_prefix),
                raw_prefix = odin_package_import_alias(imported_prefix),
                exports = nested_exports,
                raw_exports = nested_raw_exports,
                core_import = import_path == "kvist:core",
                refer_names = source_import_refer_names(top.form),
                allow_unqualified_exports = source_import_form_has_refer(top.form),
            })
            append_unique_string_clone(&result.source_aliases, alias)
            for nested_alias in nested.source_aliases {
                append_unique_string_clone(&result.source_aliases, nested_alias)
            }
            for form in nested.imports {
                append_import_form_unique(&result.imports, import_keys, clone_cst_top_form(form))
            }
            append_loaded_declarations(&result, &nested)
            loaded_forms_delete(&nested)
            delete(import_path)
        }
    }

    generators: map[string]int
    when EXPERIMENTAL_TYPED_MACROS {
        generators = typed_macro_destinations(all_forms[:])
        record_generated_defns(all_forms[:], generators, loaded_packages[:], aliases[:], package_name, &locals, &result.exports)
    }
    defer delete(generators)
    when CORE_COLLECTIONS {
        if err, ok := append_core_collections(dir, all_forms[:], locals[:], &aliases, loaded_packages, visiting, import_keys, core_exports_cache, &result); !ok {
            return result, err, false
        }
        collect_referred_protocols(aliases[:], loaded_packages[:])
        if core_exports_cache != nil {
            record_collection_scope(core_exports_cache.generated, all_forms[:], locals[:], aliases[:], canonical_prefix)
        }
    }
    if core_exports_cache != nil && len(files) == 1 {
        record_import_scope(core_exports_cache.imports, files[0], canonical_prefix, aliases[:])
    }
    index := index_rewrite_locals(locals[:], all_forms[:])
    defer delete(index.declarations)
    for file in files {
        for top in file.forms {
            form := top.form
            head := decl_head_name(form)
            if head == "package" {
                if prefix == "" {
                    result.has_package = true
                    result.package_decl = synthetic_package_decl(package_name)
                }
                continue
            }
            alias, import_path, is_source_import := source_import_alias_and_path(form, file.path)
            if is_source_import {
                delete(alias)
                delete(import_path)
                continue
            }
            if head == "import" {
                append_import_form_unique(&result.imports, import_keys, rewrite_relative_odin_import_form(file.path, top))
                continue
            }
            rewritten, err_rewrite, ok_rewrite := rewrite_package_top_form(top, &index, private_macros[:], aliases[:], canonical_prefix)
            if !ok_rewrite {
                if err_rewrite.source_path == "" { err_rewrite.source_path = strings.clone(file.path) }
                return result, err_rewrite, false
            }
            append(&result.decls, rewritten)
        }
    }

    protocols: [dynamic]string
    when CORE_COLLECTIONS {
        for top in all_forms {
            form := top.form
            if decl_head_name(form) != "def" || len(form.items) < 3 { continue }
            if decl_head_name(form.items[len(form.items)-1]) == "experimental-protocol" {
                append(&protocols, strings.clone(form.items[1].text))
            }
        }
    }
    public_generators: map[string]int
    for name, slot in generators {
        if contains_text(result.exports[:], name) {
            public_generators[fmt.aprintf("%s__%s", canonical_prefix, name)] = slot
        }
    }
    enum_types := collect_exported_enum_types(all_forms[:], aliases[:], loaded_packages[:], &result.exports)
    append(loaded_packages, Loaded_Source_Package{
        generators = public_generators,
        enum_types = enum_types,
        protocols = protocols,
        dir = strings.clone(dir),
        prefix = strings.clone(canonical_prefix),
        exports = clone_string_slice(result.exports[:]),
        raw_exports = clone_string_slice(result.raw_exports[:]),
        source_aliases = clone_string_slice(result.source_aliases[:]),
    })
    return result, Compile_Error{}, true
}

load_root_file_forms :: proc(
    path: string,
    extra_imports: []CST_Top_Form = nil,
    direct_imports: ^[dynamic]string = nil,
    eval_aliases: ^[]Alias_Prefix = nil,
    eval_uses_collections := false,
    imports: ^Root_Imports = nil,
    generated: ^Generated_Collections = nil,
    root_source: ^Root_Source = nil,
) -> (Loaded_Forms, Compile_Error, bool) {
    core_exports_cache := Core_Exports_Cache{generated = generated, imports = imports}
    defer core_exports_cache_delete(&core_exports_cache)
    files, err_files, ok_files := read_root_package_files(path, &core_exports_cache, root_source)
    if !ok_files {
        return Loaded_Forms{}, err_files, false
    }
    if len(files) == 0 {
        return Loaded_Forms{}, Compile_Error{message = fmt.tprintf("could not read file: %s", path)}, false
    }
    err_surface, ok_surface := validate_package_files_surface_internal_call_names(files[:])
    if !ok_surface {
        return Loaded_Forms{}, err_surface, false
    }

    if files[0].package_name != "" {
        dir, _ := os.split_path(path)
        if dir == "" {
            dir = "."
        }
        _, err_package, ok_package := validate_package_files(dir, files[:])
        if !ok_package {
            return Loaded_Forms{}, err_package, false
        }
        err_conflicts, ok_conflicts := validate_package_conflicts(files[:])
        if !ok_conflicts {
            return Loaded_Forms{}, err_conflicts, false
        }
    }

    aliases: [dynamic]Alias_Prefix
    import_keys: [dynamic]string
    loaded_packages: [dynamic]Loaded_Source_Package
    defer loaded_source_package_slice_delete(&loaded_packages)
    visiting: [dynamic]string
    result := Loaded_Forms{}
    all_forms := flatten_package_forms(files[:])
    for top in extra_imports {
        append(&all_forms, top)
    }
    locals := collect_local_decl_names(all_forms[:])
    defer delete(locals)
    private_macros := collect_private_macro_decl_names(all_forms[:])
    defer delete(private_macros)
    first_source_alias, explicit_end := 0, 0
    if imports != nil {
        imports.files = files
        load_import_snapshot(imports, path, all_forms[:], locals[:], generated)
    }
    if imports != nil && imports.reused {
        aliases = imports.index.aliases
        import_keys = imports.index.import_keys
        result = imports.loaded
        if direct_imports != nil { direct_imports^ = imports.index.direct_imports }
        first_source_alias, explicit_end = imports.index.first_alias, imports.index.explicit_end
    } else {
        err_core_alias, ok_core_alias := append_core_bare_symbol_alias(&aliases, path, &core_exports_cache)
        if !ok_core_alias {
            return result, err_core_alias, false
        }

        first_source_alias = len(aliases)
        for file in files {
            // The entry package opts into its own registrations. Use exactly
            // the selected files, since one folder may hold several packages.
            if direct_imports != nil { append(direct_imports, file.path) }
            for top in file.forms {
                alias, import_path, ok_import := source_import_alias_and_path(top.form, file.path)
                if !ok_import {
                    continue
                }
                resolved, err_resolve, ok_resolve := resolve_source_import_form(top, file.path, import_path, &core_exports_cache)
                if !ok_resolve {
                    return result, err_resolve, false
                }
                nested_import_keys: [dynamic]string
                if direct_imports != nil { append(direct_imports, resolved) }
                nested, err_nested, ok_nested := load_source_forms(resolved, alias, &loaded_packages, &nested_import_keys, &visiting, &core_exports_cache)
                if !ok_nested {
                    return result, err_nested, false
                }
                nested_exports := nested.exports
                nested_raw_exports := nested.raw_exports
                imported_prefix := nested.canonical_prefix
                if imported_prefix == "" {
                    imported_prefix = alias
                }
                append(&aliases, Alias_Prefix{
                    alias = alias,
                    prefix = strings.clone(imported_prefix),
                    raw_prefix = odin_package_import_alias(imported_prefix),
                    exports = nested_exports,
                    raw_exports = nested_raw_exports,
                    core_import = import_path == "kvist:core",
                    refer_names = source_import_refer_names(top.form),
                    allow_unqualified_exports = source_import_form_has_refer(top.form),
                })
                append_unique_string_clone(&result.source_aliases, alias)
                for nested_alias in nested.source_aliases {
                    append_unique_string_clone(&result.source_aliases, nested_alias)
                }
                for form in nested.imports {
                    append_import_form_unique(&result.imports, &import_keys, clone_cst_top_form(form))
                }
                append_loaded_declarations(&result, &nested)
            }
        }
        explicit_end = len(aliases)
        for top in extra_imports {
            alias, import_path, ok_import := source_import_alias_and_path(top.form, path)
            if !ok_import {
                continue
            }
            resolved, err_resolve, ok_resolve := resolve_source_import_form(top, path, import_path, &core_exports_cache)
            if !ok_resolve {
                return result, err_resolve, false
            }
            nested_import_keys: [dynamic]string
            if direct_imports != nil { append(direct_imports, resolved) }
            nested, err_nested, ok_nested := load_source_forms(resolved, alias, &loaded_packages, &nested_import_keys, &visiting, &core_exports_cache)
            if !ok_nested {
                return result, err_nested, false
            }
            nested_exports := nested.exports
            nested_raw_exports := nested.raw_exports
            imported_prefix := nested.canonical_prefix
            if imported_prefix == "" {
                imported_prefix = alias
            }
            append(&aliases, Alias_Prefix{
                alias = alias,
                prefix = strings.clone(imported_prefix),
                raw_prefix = odin_package_import_alias(imported_prefix),
                exports = nested_exports,
                raw_exports = nested_raw_exports,
                core_import = import_path == "kvist:core",
                refer_names = source_import_refer_names(top.form),
                allow_unqualified_exports = source_import_form_has_refer(top.form),
            })
            append_unique_string_clone(&result.source_aliases, alias)
            for nested_alias in nested.source_aliases {
                append_unique_string_clone(&result.source_aliases, nested_alias)
            }
            for form in nested.imports {
                append_import_form_unique(&result.imports, &import_keys, clone_cst_top_form(form))
            }
            append_loaded_declarations(&result, &nested)
        }

        when CORE_COLLECTIONS {
            eval_macros := eval_aliases != nil && (has_macro_definition(all_forms[:]) || has_imported_collection_macro(path, result.decls[:]))
            if err, ok := append_core_collections(path, all_forms[:], locals[:], &aliases, &loaded_packages, &visiting, &import_keys, &core_exports_cache, &result, eval_uses_collections || eval_macros); !ok {
                return result, err, false
            }
            collect_referred_protocols(aliases[:], loaded_packages[:])
        }
        if imports != nil && imports.path != "" {
            imports.index.aliases = aliases
            imports.index.first_alias, imports.index.explicit_end = first_source_alias, explicit_end
            imports.index.import_keys = import_keys
            imports.index.source_aliases = result.source_aliases
            if direct_imports != nil { imports.index.direct_imports = direct_imports^ }
            imports.loaded = result
        }
    }
    when CORE_COLLECTIONS {
        record_collection_scope(generated, all_forms[:], locals[:], aliases[:])
    }
    if imports != nil {
        imports.explicit = aliases[first_source_alias:explicit_end]
        imports.core_exports = aliases[0].exports
    }
    root := index_rewrite_locals(locals[:], all_forms[:])
    defer delete(root.declarations)
    for file in files {
        for top in file.forms {
            form := top.form
            head := decl_head_name(form)
            if head == "package" {
                result.has_package = true
                result.package_decl = top
                continue
            }
            source_alias, source_path, is_source_import := source_import_alias_and_path(form, file.path)
            if is_source_import {
                delete(source_alias)
                delete(source_path)
                continue
            }
            if head == "import" {
                append_import_form_unique(&result.imports, &import_keys, rewrite_relative_odin_import_form(file.path, top))
                continue
            }
            rewritten, err_rewrite, ok_rewrite := rewrite_package_top_form(top, &root, private_macros[:], aliases[:], "")
            if !ok_rewrite {
                if err_rewrite.source_path == "" { err_rewrite.source_path = strings.clone(file.path) }
                return result, err_rewrite, false
            }
            append(&result.decls, rewritten)
        }
    }
    for top in extra_imports {
        source_alias, source_path, is_source_import :=
            source_import_alias_and_path(top.form, path)
        if is_source_import {
            delete(source_alias)
            delete(source_path)
            continue
        }
        if decl_head_name(top.form) == "import" {
            append_import_form_unique(
                &result.imports,
                &import_keys,
                rewrite_relative_odin_import_form(path, top),
            )
        }
    }
    // A transitive import may have assigned the canonical prefix before
    // the root imported the same package. REPL forms must use that prefix.
    if eval_aliases != nil { eval_aliases^ = aliases[first_source_alias:] }
    if discovering_members != nil { discovering_members.aliases = aliases[first_source_alias:] }
    return result, Compile_Error{}, true
}

load_root_source_forms :: proc(forms: []CST_Top_Form, generated: ^Generated_Collections = nil, eval: ^CST_Form = nil, anchor_path := ".") -> (Loaded_Forms, Compile_Error, bool) {
    core_exports_cache := Core_Exports_Cache{generated = generated}
    defer core_exports_cache_delete(&core_exports_cache)
    aliases: [dynamic]Alias_Prefix
    import_keys: [dynamic]string
    loaded_packages: [dynamic]Loaded_Source_Package
    defer loaded_source_package_slice_delete(&loaded_packages)
    visiting: [dynamic]string
    result := Loaded_Forms{}
    locals := collect_local_decl_names(forms)
    defer delete(locals)
    private_macros := collect_private_macro_decl_names(forms)
    defer delete(private_macros)
    err_core_alias, ok_core_alias := append_core_bare_symbol_alias(&aliases, anchor_path, &core_exports_cache)
    if !ok_core_alias {
        return result, err_core_alias, false
    }

    for top in forms {
        alias, import_path, ok_import := source_import_alias_and_path(top.form, anchor_path)
        if !ok_import {
            continue
        }
        resolved, err_resolve, ok_resolve := resolve_source_import_form(top, anchor_path, import_path, &core_exports_cache)
        if !ok_resolve {
            return result, err_resolve, false
        }
        nested_import_keys: [dynamic]string
        nested, err_nested, ok_nested := load_source_forms(resolved, alias, &loaded_packages, &nested_import_keys, &visiting, &core_exports_cache)
        if !ok_nested {
            return result, err_nested, false
        }
        nested_exports := nested.exports
        nested_raw_exports := nested.raw_exports
        imported_prefix := nested.canonical_prefix
        if imported_prefix == "" {
            imported_prefix = alias
        }
        append(&aliases, Alias_Prefix{
            alias = alias,
            prefix = strings.clone(imported_prefix),
            raw_prefix = odin_package_import_alias(imported_prefix),
            exports = nested_exports,
            raw_exports = nested_raw_exports,
            core_import = import_path == "kvist:core",
            refer_names = source_import_refer_names(top.form),
            allow_unqualified_exports = source_import_form_has_refer(top.form),
        })
        append_unique_string_clone(&result.source_aliases, alias)
        for nested_alias in nested.source_aliases {
            append_unique_string_clone(&result.source_aliases, nested_alias)
        }
        for form in nested.imports {
            append_import_form_unique(&result.imports, &import_keys, clone_cst_top_form(form))
        }
        append_loaded_declarations(&result, &nested)
    }

    when CORE_COLLECTIONS {
        eval_uses_collections := eval != nil && (core_collection_call(eval^) || has_macro_definition(forms) || has_imported_collection_macro(anchor_path, result.decls[:]))
        if err, ok := append_core_collections(anchor_path, forms, locals[:], &aliases, &loaded_packages, &visiting, &import_keys, &core_exports_cache, &result, eval_uses_collections); !ok {
            return result, err, false
        }
        collect_referred_protocols(aliases[:], loaded_packages[:])
        record_collection_scope(generated, forms, locals[:], aliases[:])
        if eval != nil { result.eval_aliases = aliases[:] }
        if discovering_members != nil { discovering_members.aliases = aliases[:] }
    }
    root := index_rewrite_locals(locals[:], forms)
    defer delete(root.declarations)
    for top in forms {
        form := top.form
        head := decl_head_name(form)
        if head == "package" {
            result.has_package = true
            result.package_decl = top
            continue
        }
        source_alias, source_path, is_source_import := source_import_alias_and_path(form, anchor_path)
        if is_source_import {
            delete(source_alias)
            delete(source_path)
            continue
        }
        if head == "import" {
            append_import_form_unique(&result.imports, &import_keys, top)
            continue
        }
        rewritten, err_rewrite, ok_rewrite := rewrite_package_top_form(top, &root, private_macros[:], aliases[:], "")
        if !ok_rewrite {
            return result, err_rewrite, false
        }
        append(&result.decls, rewritten)
    }
    return result, Compile_Error{}, true
}
