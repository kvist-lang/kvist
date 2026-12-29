package kvist

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "core:time"
import "base:runtime"

resolve_kvist_source_package_from_root :: proc(root, package_name: string) -> (string, bool) {
    if root == "" || package_name == "" {
        return "", false
    }
    candidate, join_err := os.join_path({root, package_name}, context.allocator)
    if join_err != nil {
        return "", false
    }
    if os.exists(candidate) && os.is_dir(candidate) && directory_has_kvist_files(candidate) {
        return candidate, true
    }
    delete(candidate)
    return "", false
}

resolve_kvist_source_package_from_installed :: proc(anchor_path, package_name: string) -> (string, bool) {
    roots := kvist_source_package_roots(anchor_path)
    defer delete_string_slice(&roots)
    for root in roots {
        if candidate, ok := resolve_kvist_source_package_from_root(root, package_name); ok {
            return candidate, true
        }
    }
    return "", false
}

is_source_import_path :: proc(path: string) -> bool {
    return is_source_import_path_from(".", path)
}

directory_has_kvist_files :: proc(dir: string) -> bool {
    entries, err := os.read_directory_by_path(dir, -1, context.allocator)
    if err != nil {
        return false
    }
    defer os.file_info_slice_delete(entries, context.allocator)

    for entry in entries {
        if entry.type == .Regular && strings.has_suffix(entry.name, ".kvist") {
            return true
        }
    }
    return false
}

// Give a source package one lexical path for both direct and transitive
// imports. Resolving symlinks here would change the meaning of ../sibling
// inside a linked package. Keep the link spelling for dependency tracking.
resolve_import_base_path :: proc(importer_path, import_path: string) -> (base: string, ok: bool) {
    if import_path == "" { return "", false }
    if os.is_absolute_path(import_path) {
        cleaned, err := os.clean_path(import_path, context.allocator)
        return cleaned, err == nil
    }
    base_dir, _ := os.split_path(importer_path)
    cwd := ""
    if !os.is_absolute_path(base_dir) {
        working_dir, err := os.get_working_directory(context.allocator)
        if err != nil { return "", false }
        cwd = working_dir
    }
    defer delete(cwd)
    joined, err := os.join_path({cwd, base_dir, import_path}, context.allocator)
    return joined, err == nil
}

is_source_import_path_from :: proc(importer_path, path: string) -> bool {
    if strings.has_prefix(path, "kvist:") {
        return true
    }
    for ch in path {
        if ch == ':' {
            return false
        }
    }

    base, ok := resolve_import_base_path(importer_path, path)
    if !ok { return false }
    defer delete(base)
    if os.exists(base) {
        if os.is_dir(base) {
            return directory_has_kvist_files(base)
        }
        return strings.has_suffix(base, ".kvist")
    }

    file_path := fmt.tprintf("%s.kvist", base)
    return os.exists(file_path) && !os.is_dir(file_path)
}

is_relative_odin_import_path :: proc(path: string) -> bool {
    if path == "" || os.is_absolute_path(path) || strings.contains(path, ":") {
        return false
    }
    return true
}

is_package_anchor_filename :: proc(dir_path, file_name: string) -> bool {
    if file_name == "main.kvist" {
        return true
    }
    if !strings.has_suffix(file_name, ".kvist") {
        return false
    }
    _, dir_name := os.split_path(dir_path)
    if dir_name == "" {
        return false
    }
    suffix := ".kvist"
    return len(file_name) == len(dir_name)+len(suffix) &&
           strings.has_prefix(file_name, dir_name) &&
           strings.has_suffix(file_name, suffix)
}

resolve_kvist_source_import_path :: proc(importer_path, import_path: string) -> (string, Compile_Error, bool) {
    if !strings.has_prefix(import_path, "kvist:") {
        return "", Compile_Error{}, false
    }
    package_name := import_path[len("kvist:"):]
    if package_name == "" {
        return "", Compile_Error{message = fmt.tprintf("could not resolve source package import: %s", import_path)}, false
    }
    if candidate, ok := resolve_kvist_source_package_from_installed(importer_path, package_name); ok {
        return candidate, Compile_Error{}, true
    }
    return "", Compile_Error{message = fmt.tprintf("could not resolve source package import: %s", import_path)}, false
}

// Cache the installed directories for one compilation. Explicit imports may
// use a relative path, a symlink or a single file from either package.
Extension_Directories :: struct {
    loaded: bool,
    coll, protocols: string,
}

extension_directories_delete :: proc(dirs: ^Extension_Directories) {
    delete(dirs.coll)
    delete(dirs.protocols)
    dirs^ = {}
}

installed_source_directory :: proc(anchor, name: string) -> string {
    dir, _, found := resolve_kvist_source_import_path(anchor, name)
    if !found { return "" }
    defer delete(dir)
    canonical, err := os.get_absolute_path(dir, context.allocator)
    if err != nil { return "" }
    return canonical
}

explicit_extension_import :: proc(path: string, cache: ^Core_Exports_Cache) -> bool {
    local: Extension_Directories
    dirs := &local
    if cache != nil { dirs = &cache.extension_dirs }
    defer if cache == nil { extension_directories_delete(&local) }
    if !dirs.loaded {
        dirs.coll = installed_source_directory(path, "kvist:coll")
        dirs.protocols = installed_source_directory(path, "kvist:protocols")
        dirs.loaded = true
    }
    canonical, err := os.get_absolute_path(path, context.allocator)
    if err != nil { return false }
    defer delete(canonical)
    dir := canonical
    if strings.has_suffix(canonical, ".kvist") && !os.is_dir(canonical) {
        dir, _ = os.split_path(canonical)
        dir = strings.trim_right(dir, "/\\")
    }
    return dir != "" && (dir == dirs.coll || (!STATIC_PROTOCOLS && dir == dirs.protocols))
}

// Dependency discovery and the implicit core implementation resolve paths
// directly. Report opt-in errors only at an actual source import.
resolve_source_import_form :: proc(
    top: CST_Top_Form, importer_path, import_path: string, cache: ^Core_Exports_Cache = nil,
) -> (string, Compile_Error, bool) {
    when !EXPERIMENTAL_EXTENSIONS {
        if import_path == "kvist:coll" || (!STATIC_PROTOCOLS && import_path == "kvist:protocols") {
            return "", extension_required(top, import_path), false
        }
    }
    path, err, ok := resolve_source_import_path(importer_path, import_path)
    when !EXPERIMENTAL_EXTENSIONS {
        if ok && explicit_extension_import(path, cache) {
            delete(path)
            return "", extension_required(top, import_path), false
        }
    }
    return path, err, ok
}

resolve_source_import_path :: proc(importer_path, import_path: string) -> (string, Compile_Error, bool) {
    package_path, err_package, ok_package := resolve_kvist_source_import_path(importer_path, import_path)
    if ok_package || err_package.message != "" {
        return package_path, err_package, ok_package
    }
    base, ok := resolve_import_base_path(importer_path, import_path)
    if !ok {
        return "", Compile_Error{message = fmt.tprintf("could not resolve source import: %s", import_path)}, false
    }
    exists := os.exists(base)
    if exists && os.is_dir(base) {
        return base, Compile_Error{}, true
    }

    file_path := fmt.tprintf("%s.kvist", base)
    if os.exists(file_path) && !os.is_dir(file_path) {
        delete(base)
        return strings.clone(file_path), Compile_Error{}, true
    }
    if exists {
        return base, Compile_Error{}, true
    }
    delete(base)
    return "", Compile_Error{message = fmt.tprintf("could not resolve source import: %s", import_path)}, false
}
