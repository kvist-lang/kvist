package kvist

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "core:time"
import "base:runtime"

decl_head_name :: proc(form: CST_Form) -> string {
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return ""
    }
    return form.items[0].text
}

is_private_decl_head :: proc(head: string) -> bool {
    switch head {
    case "def-", "defvar-", "defstruct-", "defenum-", "defunion-", "defn-", "defmacro-", "deftransform-", "defiter-":
        return true
    case:
        return false
    }
}

is_top_level_decl_head :: proc(head: string) -> bool {
    switch head {
    case "def", "def-", "defvar", "defvar-", "defstruct", "defstruct-", "defenum", "defenum-", "defunion", "defunion-", "defn", "defn-", "defmacro", "defmacro-", "deftransform", "deftransform-", "defiter", "defiter-":
        return true
    case:
        return false
    }
}

is_public_decl_head :: proc(head: string) -> bool {
    return is_top_level_decl_head(head) && !is_private_decl_head(head)
}

is_macro_decl_head :: proc(head: string) -> bool {
    return head == "defmacro" || head == "defmacro-"
}

is_private_macro_decl_head :: proc(head: string) -> bool {
    return head == "defmacro-"
}

decl_symbol_name :: proc(form: CST_Form) -> (string, bool) {
    if form.kind != .List || len(form.items) < 2 || form.items[1].kind != .Symbol {
        return "", false
    }
    if derivation_request(form) {
        if !derivation_shape(form) { return "", false }
        return form.items[3].text, true
    }
    text := form.items[1].text
    if len(text) > 0 && text[len(text)-1] == ':' {
        text = text[:len(text)-1]
    }
    return text, true
}

// Index complete enum paths alongside their type. Resolving a public
// Type.Member must never grant access to arbitrary package field paths.
append_enum_member_paths :: proc(names: ^[dynamic]string, form: CST_Form, name: string) {
    if len(form.items) < 3 { return }
    members := form.items[len(form.items)-1]
    if members.kind == .Vector {
        for item in members.items {
            if item.kind == .Symbol { append(names, fmt.tprintf("%s.%s", name, item.text)) }
        }
    } else if members.kind == .Brace {
        for i := 0; i+1 < len(members.items); i += 2 {
            key := members.items[i]
            if key.kind == .Keyword { append(names, fmt.tprintf("%s.%s", name, key.text[1:])) }
        }
    }
}

// Remember which exported paths belong to an enum. A public record
// binding can have dotted exports too, but it is not a type alias.
collect_exported_enum_types :: proc(
    forms: []CST_Top_Form, aliases: []Alias_Prefix, packages: []Loaded_Source_Package, exports: ^[dynamic]string,
) -> (types: [dynamic]string) {
    for top in forms {
        form := top.form
        head := decl_head_name(form)
        if head != "defenum" && head != "def" { continue }
        name, valid := decl_symbol_name(form)
        if !valid { continue }
        if head == "defenum" {
            append(&types, strings.clone(name))
            continue
        }
        if len(form.items) != 3 && !(len(form.items) == 4 && form.items[2].kind == .String) { continue }
        target := form.items[len(form.items)-1]
        if target.kind != .Symbol { continue }
        dot := strings.index(target.text, ".")
        if dot <= 0 { continue }
        source := target.text[dot+1:]
        for alias in aliases {
            if alias.alias != target.text[:dot] { continue }
            for pkg in packages {
                if pkg.prefix != alias.prefix || !contains_text(pkg.enum_types[:], source) { continue }
                append(&types, strings.clone(name))
                for path in pkg.exports {
                    if len(path) > len(source) && path[len(source)] == '.' && strings.has_prefix(path, source) {
                        append(exports, fmt.aprintf("%s%s", name, path[len(source):]))
                    }
                }
                break
            }
            break
        }
    }
    return
}

// Keep export checks exact. A public binding can select the declared
// fields of a known record. Its type itself grants no such access.
append_binding_field_paths :: proc(
    names: ^[dynamic]string, records: map[string]CST_Form, form: CST_Form, name: string,
) {
    if len(records) == 0 || len(form.items) < 3 { return }
    i := 2
    if len(form.items) > 3 && form.items[i].kind == .String { i += 1 }
    ty := ""
    if strings.has_suffix(form.items[1].text, ":") {
        ty = form.items[i].text
    } else if is_type_separator_form(form.items[i]) && i+1 < len(form.items) {
        ty = form.items[i+1].text
    } else {
        ty = decl_head_name(form.items[i])
    }
    vector, known := records[ty]
    if !known { return }
    fields, _, valid := parse_defstruct_fields(vector)
    defer delete(fields)
    if !valid { return }
    for field in fields {
        append(names, fmt.tprintf("%s.%s", name, field.source_name))
    }
}

collect_local_decl_names :: proc(forms: []CST_Top_Form) -> (names: [dynamic]string) {
    for top in forms {
        form := top.form
        name, ok_name := decl_symbol_name(form)
        if !ok_name {
            continue
        }
        head := decl_head_name(form)
        if is_top_level_decl_head(head) || derivation_request(form) {
            append(&names, name)
            if head == "defenum" || head == "defenum-" { append_enum_member_paths(&names, form, name) }
        }
    }
    return names
}

collect_private_macro_decl_names :: proc(forms: []CST_Top_Form) -> (names: [dynamic]string) {
    for top in forms {
        form := top.form
        name, ok_name := decl_symbol_name(form)
        if !ok_name {
            continue
        }
        if is_private_macro_decl_head(decl_head_name(form)) {
            append(&names, name)
        }
    }
    return names
}

collect_public_decl_names :: proc(forms: []CST_Top_Form) -> (names: [dynamic]string) {
    // A binding may precede its record declaration or live in a sibling file.
    records: map[string]CST_Form
    defer delete(records)
    for top in forms {
        if i, ok := symbols_defstruct_field_index(top.form); ok {
            if records == nil { records = make(map[string]CST_Form) }
            records[top.form.items[1].text] = top.form.items[i]
        }
    }
    for top in forms {
        form := top.form
        if form.kind != .List || len(form.items) == 0 {
            continue
        }
        if is_symbol(form.items[0], "@exports") {
            if len(form.items) == 2 && form.items[1].kind == .Vector {
                for item in form.items[1].items {
                    if item.kind == .Symbol && !contains_text(names[:], item.text) {
                        append(&names, item.text)
                    }
                }
            }
            continue
        }
        name, ok_name := decl_symbol_name(form)
        if !ok_name {
            continue
        }
        head := decl_head_name(form)
        if is_public_decl_head(head) || derivation_request(form) {
            append(&names, name)
            if head == "defenum" { append_enum_member_paths(&names, form, name) }
            if head == "def" || head == "defvar" { append_binding_field_paths(&names, records, form, name) }
        }
    }
    return names
}

// Scoped to one root load, not shared across compilations or REPL reloads.
// Keys and values are owned; callers receive independent copies of exports.
Core_Exports_Cache :: struct {
    extension_dirs: Extension_Directories,
    generated: ^Generated_Collections,
    imports: ^Root_Imports,
    entries: map[string][dynamic]string,
    // A directory may contain dozens of separately imported packages.
    // Only cache the header hint. Always parse matching files in full.
    sibling_packages: map[string]string,
}

core_exports_cache_delete :: proc(cache: ^Core_Exports_Cache) {
    extension_directories_delete(&cache.extension_dirs)
    for path, exports in cache.entries {
        delete(path)
        owned := exports
        delete_string_slice(&owned)
    }
    delete(cache.entries)
    for path, name in cache.sibling_packages {
        delete(path)
        delete(name)
    }
    delete(cache.sibling_packages)
    cache^ = {}
}

read_core_exports :: proc(core_dir: string, cache: ^Core_Exports_Cache = nil) -> (exports: [dynamic]string, err: Compile_Error, ok: bool) {
    if cache != nil {
        if cached, found := cache.entries[core_dir]; found {
            return clone_string_slice(cached[:]), {}, true
        }
    }
    core_files, err_files, ok_files := read_package_files(core_dir)
    if !ok_files {
        return nil, err_files, false
    }
    defer package_file_slice_delete(core_files)

    core_forms := flatten_package_forms(core_files)
    defer delete(core_forms)
    collected_exports := collect_public_decl_names(core_forms[:])
    defer delete(collected_exports)
    exports = clone_string_slice(collected_exports[:])
    if cache != nil {
        if cache.entries == nil {
            cache.entries = make(map[string][dynamic]string)
        }
        cache.entries[strings.clone(core_dir)] = clone_string_slice(exports[:])
    }
    return exports, {}, true
}

append_core_bare_symbol_alias :: proc(aliases: ^[dynamic]Alias_Prefix, anchor_path: string = ".", cache: ^Core_Exports_Cache = nil) -> (Compile_Error, bool) {
    core_dir, err_core, ok_core := resolve_kvist_source_import_path(anchor_path, "kvist:core")
    if !ok_core {
        if err_core.message != "" {
            return err_core, false
        }
        return Compile_Error{message = "could not resolve core package for source introspection"}, false
    }
    defer delete(core_dir)

    exports, err_exports, ok_exports := read_core_exports(core_dir, cache)
    if !ok_exports {
        return err_exports, false
    }
    append(aliases, Alias_Prefix{
        alias = strings.clone("__kvist_core_bare"),
        exports = exports,
        preserve_qualified_calls = true,
    })
    return Compile_Error{}, true
}

directive_list_form :: proc(head: string, span: Span, rest: []CST_Form = nil) -> CST_Form {
    items: [dynamic]CST_Form
    append(&items, CST_Form{kind = .Symbol, text = head, span = span})
    for item in rest {
        append(&items, item)
    }
    return CST_Form{kind = .List, items = items, span = span}
}

normalize_top_level_directives :: proc(forms: ^[dynamic]CST_Top_Form) -> (Compile_Error, bool) {
    write := 0
    i := 0
    for i < len(forms^) {
        top := forms^[i]
        form := top.form
        if form.kind == .Symbol && form.text == "@exports" {
            if i+1 >= len(forms^) || forms^[i+1].form.kind != .Vector {
                return Compile_Error{message = "@exports expects one vector of symbol names", span = form.span}, false
            }
            vector := forms^[i+1].form
            for item in vector.items {
                if item.kind != .Symbol {
                    return Compile_Error{message = "@exports expects symbol names", span = item.span}, false
                }
            }
            rest := [?]CST_Form{vector}
            top.form = directive_list_form("@exports", form.span, rest[:])
            forms^[write] = top
            write += 1
            i += 2
            continue
        }
        forms^[write] = top
        write += 1
        i += 1
    }
    resize(forms, write)
    return Compile_Error{}, true
}

read_kvist_top_forms :: proc(source: string, source_path: string = "") -> ([dynamic]CST_Top_Form, Compile_Error, bool) {
    forms, err_forms, ok_forms := read_top_forms(source, source_path)
    if !ok_forms {
        return nil, err_forms, false
    }
    err_directives, ok_directives := normalize_top_level_directives(&forms)
    if !ok_directives {
        return nil, err_directives, false
    }
    when CORE_COLLECTIONS {
        if err, ok := normalize_protocol_forms(&forms); !ok { return nil, err, false }
    }
    return forms, Compile_Error{}, true
}

valid_odin_decl_name :: proc(text: string) -> bool {
    if text == "" {
        return false
    }
    for ch, idx in text {
        if idx == 0 {
            if (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || ch == '_' {
                continue
            }
            return false
        }
        if (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_' {
            continue
        }
        return false
    }
    return true
}

collect_raw_odin_decl_names_from_source :: proc(source: string) -> (names: [dynamic]string) {
    lines := strings.split_lines(source, context.allocator)
    defer delete(lines)
    for line in lines {
        if line == "" || strings.trim_left(line, " \t") != line {
            continue
        }
        trimmed := strings.trim_space(line)
        if trimmed == "" || strings.has_prefix(trimmed, "//") {
            continue
        }
        separator := strings.index(trimmed, "::")
        if separator < 0 {
            separator = strings.index(trimmed, ":")
        }
        if separator <= 0 {
            continue
        }
        name := strings.trim_space(trimmed[:separator])
        if valid_odin_decl_name(name) && !contains_text(names[:], name) {
            append(&names, strings.clone(name))
        }
    }
    return names
}

collect_raw_odin_decl_names_from_dir :: proc(dir: string) -> (names: [dynamic]string) {
    if !os.exists(dir) || !os.is_dir(dir) {
        return names
    }
    entries, err := os.read_directory_by_path(dir, -1, context.allocator)
    if err != nil {
        return names
    }
    defer os.file_info_slice_delete(entries, context.allocator)

    for entry in entries {
        if entry.type != .Regular || !strings.has_suffix(entry.name, ".odin") {
            continue
        }
        path, join_err := os.join_path({dir, entry.name}, context.allocator)
        if join_err != nil {
            continue
        }
        data, read_err := os.read_entire_file_from_path(path, context.allocator)
        delete(path)
        if read_err != nil {
            continue
        }
        file_names := collect_raw_odin_decl_names_from_source(string(data))
        delete(data)
        for name in file_names {
            if !contains_text(names[:], name) {
                append(&names, strings.clone(name))
            }
        }
        delete_string_slice(&file_names)
    }
    return names
}

source_package_dir :: proc(path: string) -> (string, Compile_Error, bool) {
    dir := path
    if os.exists(path) && os.is_dir(path) {
        dir = path
    } else {
        dir, _ = os.split_path(path)
    }
    if dir == "" {
        dir = "."
    }
    canonical, canonical_err := os.get_absolute_path(dir, context.allocator)
    if canonical_err != nil {
        return "", Compile_Error{message = fmt.tprintf("could not canonicalize source package directory: %s", dir)}, false
    }
    return canonical, Compile_Error{}, true
}

source_import_alias_and_path :: proc(form: CST_Form, importer_path: string = ".") -> (alias, path: string, ok: bool) {
    if form.kind != .List || len(form.items) == 0 || !is_symbol(form.items[0], "import") {
        return "", "", false
    }
    if len(form.items) == 2 && form.items[1].kind == .String {
        return "", "", false
    }
    if source_import_form_has_refer(form) {
        path = import_path_text(form.items[1])
        if !is_source_import_path_from(importer_path, path) {
            delete(path)
            return "", "", false
        }
        if as_index, has_as := source_import_as_index(form); has_as {
            return map_source_name(form.items[as_index].text), path, true
        }
        return import_default_alias(path), path, true
    }
    if import_form_has_as(form) {
        path = import_path_text(form.items[1])
        if !is_source_import_path_from(importer_path, path) {
            delete(path)
            return "", "", false
        }
        as_index, _ := source_import_as_index(form)
        return map_source_name(form.items[as_index].text), path, true
    }
    if len(form.items) == 3 && form.items[1].kind == .Symbol && form.items[2].kind == .String {
        path = import_path_text(form.items[2])
        if !is_source_import_path_from(importer_path, path) {
            delete(path)
            return "", "", false
        }
        return map_source_name(form.items[1].text), path, true
    }
    return "", "", false
}

rewrite_relative_odin_import_form :: proc(importer_path: string, top: CST_Top_Form) -> CST_Top_Form {
    rewritten := clone_cst_top_form(top)
    form := &rewritten.form
    if form.kind != .List || len(form.items) < 2 || !is_symbol(form.items[0], "import") {
        return rewritten
    }

    path_index := -1
    if len(form.items) == 2 && form.items[1].kind == .String {
        path_index = 1
    }
    if len(form.items) == 3 && form.items[1].kind == .Symbol && form.items[2].kind == .String {
        path_index = 2
    }
    if import_form_has_as(form^) {
        path_index = 1
    }
    if path_index < 0 {
        return rewritten
    }

    raw_path := import_path_text(form.items[path_index])
    defer delete(raw_path)
    if !is_relative_odin_import_path(raw_path) {
        return rewritten
    }
    source_alias, source_path, is_source_import := source_import_alias_and_path(top.form, importer_path)
    if is_source_import {
        delete(source_alias)
        delete(source_path)
        return rewritten
    }

    base_dir, _ := os.split_path(importer_path)
    if base_dir == "" {
        resolved, abs_err := os.get_absolute_path(raw_path, context.allocator)
        if abs_err != nil {
            return rewritten
        }
        defer delete(resolved)
        delete(form.items[path_index].text)
        form.items[path_index].text = fmt.tprintf("%q", resolved)
        return rewritten
    }
    joined, join_err := os.join_path({base_dir, raw_path}, context.allocator)
    if join_err != nil {
        return rewritten
    }
    defer delete(joined)
    if !os.exists(joined) {
        return rewritten
    }
    resolved, abs_err := os.get_absolute_path(joined, context.allocator)
    if abs_err != nil {
        return rewritten
    }
    defer delete(resolved)
    delete(form.items[path_index].text)
    form.items[path_index].text = fmt.tprintf("%q", resolved)
    return rewritten
}

flatten_package_forms :: proc(files: []Package_File) -> (forms: [dynamic]CST_Top_Form) {
    for file in files {
        for top in file.forms {
            append(&forms, top)
        }
    }
    return forms
}

source_package_name_hint :: proc(source: string) -> (name: string, ok: bool) {
    prefix := "(package"
    i := 0
    for i < len(source) {
        if source[i] == ';' {
            for i < len(source) && source[i] != '\n' {
                i += 1
            }
            continue
        }
        if source[i] == '/' && i+1 < len(source) && source[i+1] == '/' {
            i += 2
            for i < len(source) && source[i] != '\n' {
                i += 1
            }
            continue
        }
        if source[i] == '/' && i+1 < len(source) && source[i+1] == '*' {
            i += 2
            for i+1 < len(source) && !(source[i] == '*' && source[i+1] == '/') {
                i += 1
            }
            if i+1 >= len(source) {
                return "", false
            }
            i += 2
            continue
        }
        if source[i] == '"' {
            i += 1
            escaped := false
            for i < len(source) {
                ch := source[i]
                if escaped {
                    escaped = false
                } else if ch == '\\' {
                    escaped = true
                } else if ch == '"' {
                    i += 1
                    break
                }
                i += 1
            }
            continue
        }
        if i+len(prefix) <= len(source) && source[i:i+len(prefix)] == prefix {
            j := i + len(prefix)
            if j >= len(source) || !is_whitespace(source[j]) {
                i += 1
                continue
            }
            for j < len(source) && is_whitespace(source[j]) {
                j += 1
            }
            start := j
            for j < len(source) && !is_delimiter(source[j]) {
                j += 1
            }
            if start < j {
                return source[start:j], true
            }
            return "", false
        }
        i += 1
    }
    return "", false
}

// Inspection substitutes one buffer at its real path. A directory request
// must use the same file set and order as a source directory import.
Root_Source :: struct {
    text: string,
    directory: bool,
    // Symbol discovery can still offer names from a valid buffer while a
    // sibling is incomplete. Builds and semantic inspections stay strict.
    skip_broken_siblings: bool,
    // Selection facts for package-context, borrowed from the inspection arena.
    anchored: bool,
    excluded: []Package_File,
}

read_root_package_files :: proc(
    path: string, cache: ^Core_Exports_Cache = nil, root_source: ^Root_Source = nil,
) -> ([]Package_File, Compile_Error, bool) {
    if root_source != nil && root_source.directory {
        dir, _ := os.split_path(path)
        if dir == "" { dir = "." }
        files, issue, ok := read_package_files(dir, cache, path, root_source)
        if !ok { return nil, issue, false }
        _, invalid, valid := validate_package_files(dir, files)
        if !valid { return nil, invalid, false }
        return files, {}, true
    }
    source := ""
    if root_source != nil {
        source = root_source.text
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

    has_package := false
    package_name := ""
    for top in forms {
        if decl_head_name(top.form) != "package" {
            continue
        }
        has_package = true
        if len(top.form.items) == 2 && top.form.items[1].kind == .Symbol {
            package_name = top.form.items[1].text
        }
        break
    }
    skip_broken := root_source != nil && root_source.skip_broken_siblings
    if !has_package || (skip_broken && path == "") {
        files: [dynamic]Package_File
        append(&files, Package_File{path = path, source = source, package_name = package_name, forms = forms})
        return files[:], Compile_Error{}, true
    }

    dir, _ := os.split_path(path)
    if dir == "" {
        dir = "."
    }
    entries, dir_err := os.read_directory_by_path(dir, -1, context.allocator)
    if dir_err != nil && !skip_broken {
        return nil, Compile_Error{message = fmt.tprintf("could not read package directory: %s", dir)}, false
    }
    defer os.file_info_slice_delete(entries, context.allocator)

    has_anchor := false
    matched: [dynamic]Package_File
    // A buffer replaces just the requested file, including in anchored
    // packages. Imports and siblings still resolve relative to its real path.
    _, input_name := os.split_path(path)
    if root_source != nil {
        has_anchor = is_package_anchor_filename(dir, input_name)
        append(&matched, Package_File{path = path, source = source, package_name = package_name, forms = forms})
    }
    siblings: for entry in entries {
        if root_source != nil && entry.name == input_name { continue }
        if entry.type != .Regular || !strings.has_suffix(entry.name, ".kvist") {
            continue
        }
        file_path, join_err := os.join_path({dir, entry.name}, context.allocator)
        if join_err != nil {
            if skip_broken { continue }
            return nil, Compile_Error{message = fmt.tprintf("could not read package directory: %s", dir)}, false
        }
        if cache != nil {
            if hint, found := cache.sibling_packages[file_path]; found && hint != package_name {
                delete(file_path)
                continue
            }
        }
        data, read_entry_err := os.read_entire_file_from_path(file_path, context.allocator)
        if read_entry_err != nil {
            if skip_broken { continue }
            return nil, Compile_Error{message = fmt.tprintf("could not read file: %s", file_path)}, false
        }
        file_source := string(data)
        file_package_hint, ok_package_hint := source_package_name_hint(file_source)
        if cache != nil && file_path not_in cache.sibling_packages {
            if cache.sibling_packages == nil { cache.sibling_packages = make(map[string]string) }
            cache.sibling_packages[strings.clone(file_path)] = strings.clone(file_package_hint)
        }
        if !ok_package_hint || file_package_hint != package_name {
            delete(data)
            delete(file_path)
            continue
        }
        file_forms, err_file_forms, ok_file_forms := read_kvist_top_forms(file_source, file_path)
        if !ok_file_forms {
            if skip_broken { continue }
            return nil, err_file_forms, false
        }
        file_package_name := ""
        package_count := 0
        for top in file_forms {
            if decl_head_name(top.form) != "package" {
                continue
            }
            package_count += 1
            if len(top.form.items) != 2 || top.form.items[1].kind != .Symbol {
                if skip_broken { continue siblings }
                return nil, Compile_Error{message = "package expects one symbol name", span = top.form.span}, false
            }
            file_package_name = top.form.items[1].text
        }
        if package_count == 0 {
            continue
        }
        if package_count > 1 {
            if skip_broken { continue }
            return nil, Compile_Error{message = fmt.tprintf("source package file has duplicate package declarations: %s", file_path)}, false
        }
        if file_package_name == package_name {
            if is_package_anchor_filename(dir, entry.name) {
                has_anchor = true
            }
            append(&matched, Package_File{path = file_path, path_owned = true, source = file_source, package_name = file_package_name, forms = file_forms})
        }
    }
    if len(matched) == 0 {
        return nil, Compile_Error{message = fmt.tprintf("source package file is missing package declaration: %s", path)}, false
    }
    if root_source != nil {
        root_source.anchored = has_anchor
        if !has_anchor {
            root_source.excluded = matched[1:]
            return matched[:1], {}, true
        }
    }
    if !has_anchor {
        files: [dynamic]Package_File
        append(&files, Package_File{path = path, source = source, package_name = package_name, forms = forms})
        return files[:], Compile_Error{}, true
    }
    return matched[:], Compile_Error{}, true
}
