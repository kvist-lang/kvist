package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import kvist "../../odin/kvist"

DEPENDENCY_FINGERPRINT_VERSION :: 7

running_compiler_fingerprint_mutex: sync.Mutex
running_compiler_fingerprint_ready: bool
running_compiler_fingerprint_path_hash: u64
running_compiler_fingerprint_size: i64
running_compiler_fingerprint_modification_time_ns: i64
running_compiler_fingerprint_change_time_ns: i64
running_compiler_fingerprint_content_hash: u64

Dependency_File_Fingerprint :: struct {
    path:                 string,
    size:                 i64,
    modification_time_ns: i64,
    change_time_ns:       i64,
    content_hash:         u64,
}

Dependency_Directory_Fingerprint :: struct {
    path:                 string,
    modification_time_ns: i64,
}

Dependency_Fingerprint_Manifest :: struct {
    version:     int,
    input:       string, // Canonical file, also used to omit entry edits from import keys.
    anchor:      string, // Absolute spelling used to resolve relative imports.
    roots_hash:  u64,
    compiler:    Dependency_File_Fingerprint,
    files:       [dynamic]Dependency_File_Fingerprint,
    links:       [dynamic]kvist.Source_Dependency_Link,
    macro_files: [dynamic]kvist.Macro_File_Dependency,
    directories: [dynamic]Dependency_Directory_Fingerprint,
}

delete_dependency_file_fingerprint :: proc(record: ^Dependency_File_Fingerprint) {
    if record.path != "" {
        delete(record.path)
    }
    record^ = {}
}

delete_dependency_fingerprint_manifest :: proc(manifest: ^Dependency_Fingerprint_Manifest) {
    if manifest.input != "" {
        delete(manifest.input)
    }
    delete(manifest.anchor)
    delete_dependency_file_fingerprint(&manifest.compiler)
    for &record in manifest.files {
        delete_dependency_file_fingerprint(&record)
    }
    delete(manifest.files)
    for link in manifest.links {
        delete(link.path)
        delete(link.target)
    }
    delete(manifest.links)
    kvist.delete_macro_file_reads(&manifest.macro_files)
    for record in manifest.directories {
        if record.path != "" {
            delete(record.path)
        }
    }
    delete(manifest.directories)
    manifest^ = {}
}

file_metadata :: proc(path: string) -> (size, modification_time_ns, change_time_ns: i64, ok: bool) {
    when ODIN_OS == .Darwin || ODIN_OS == .Linux {
        return posix_file_metadata(path)
    } else {
        info, stat_err := os.stat(path, context.allocator)
        if stat_err != nil {
            return 0, 0, 0, false
        }
        defer os.file_info_delete(info, context.allocator)
        return info.size, time.time_to_unix_nano(info.modification_time), 0, true
    }
}

directory_metadata :: proc(path: string) -> (modification_time_ns: i64, ok: bool) {
    info, stat_err := os.stat(path, context.allocator)
    if stat_err != nil || info.type != .Directory {
        if stat_err == nil {
            os.file_info_delete(info, context.allocator)
        }
        return 0, false
    }
    defer os.file_info_delete(info, context.allocator)
    return time.time_to_unix_nano(info.modification_time), true
}

hash_file_content :: proc(path: string) -> (hash: u64, ok: bool) {
    data, read_err := os.read_entire_file_from_path(path, context.allocator)
    if read_err != nil {
        return 0, false
    }
    defer delete(data)
    return fnv1a_update(14695981039346656037, data), true
}

fingerprint_file :: proc(path: string, metadata_only := false) -> (record: Dependency_File_Fingerprint, ok: bool) {
    size, modification_time_ns, change_time_ns, metadata_ok := file_metadata(path)
    if !metadata_ok {
        return {}, false
    }
    content_hash: u64
    if !metadata_only || change_time_ns == 0 {
        hash_ok: bool
        content_hash, hash_ok = hash_file_content(path)
        if !hash_ok { return {}, false }
    }
    return Dependency_File_Fingerprint{
        path = strings.clone(path),
        size = size,
        modification_time_ns = modification_time_ns,
        change_time_ns = change_time_ns,
        content_hash = content_hash,
    }, true
}

clone_dependency_file_fingerprint :: proc(record: Dependency_File_Fingerprint) -> Dependency_File_Fingerprint {
    cloned := record
    cloned.path = strings.clone(record.path)
    return cloned
}

file_fingerprint_matches_metadata :: proc(record: Dependency_File_Fingerprint) -> bool {
    size, modification_time_ns, change_time_ns, ok := file_metadata(record.path)
    return ok &&
           size == record.size &&
           modification_time_ns == record.modification_time_ns &&
           change_time_ns == record.change_time_ns
}

file_fingerprint_matches :: proc(record: Dependency_File_Fingerprint, require_content := false) -> bool {
    if !file_fingerprint_matches_metadata(record) {
        return false
    }
    // Platforms without a change timestamp must verify the bytes.
    if !require_content && record.change_time_ns != 0 { return true }
    content_hash, ok := hash_file_content(record.path)
    return ok && content_hash == record.content_hash
}

running_compiler_fingerprint :: proc(
    path: string,
) -> (Dependency_File_Fingerprint, bool) {
    sync.mutex_guard(&running_compiler_fingerprint_mutex)
    path_hash := fnv1a_update(
        14695981039346656037,
        transmute([]byte)path,
    )
    if running_compiler_fingerprint_ready &&
       path_hash == running_compiler_fingerprint_path_hash {
        return Dependency_File_Fingerprint{
            path = strings.clone(path),
            size = running_compiler_fingerprint_size,
            modification_time_ns =
                running_compiler_fingerprint_modification_time_ns,
            change_time_ns = running_compiler_fingerprint_change_time_ns,
            content_hash = running_compiler_fingerprint_content_hash,
        }, true
    }
    if running_compiler_fingerprint_ready {
        return fingerprint_file(path)
    }
    record, ok := fingerprint_file(path)
    if !ok {
        return {}, false
    }
    running_compiler_fingerprint_ready = true
    running_compiler_fingerprint_path_hash = path_hash
    running_compiler_fingerprint_size = record.size
    running_compiler_fingerprint_modification_time_ns =
        record.modification_time_ns
    running_compiler_fingerprint_change_time_ns = record.change_time_ns
    running_compiler_fingerprint_content_hash = record.content_hash
    return record, true
}

reusable_file_fingerprint :: proc(
    manifest: ^Dependency_Fingerprint_Manifest,
    path: string,
) -> (Dependency_File_Fingerprint, bool) {
    if manifest == nil {
        return {}, false
    }
    if manifest.compiler.path == path && file_fingerprint_matches(manifest.compiler, require_content = true) {
        return clone_dependency_file_fingerprint(manifest.compiler), true
    }
    for record in manifest.files {
        if record.path == path && file_fingerprint_matches(record) {
            return clone_dependency_file_fingerprint(record), true
        }
    }
    return {}, false
}

directory_fingerprint_matches_metadata :: proc(record: Dependency_Directory_Fingerprint) -> bool {
    modification_time_ns, ok := directory_metadata(record.path)
    return ok && modification_time_ns == record.modification_time_ns
}

append_fingerprint_hash :: proc(hash: u64, value: u64) -> u64 {
    text := fmt.tprintf("%016x", value)
    return fnv1a_update(hash, transmute([]byte)text)
}

// A previously selected library can still exist with unchanged metadata
// after KVIST_ROOT switches to another source tree.
package_roots_hash :: proc(input: string) -> u64 {
    roots := kvist.kvist_source_package_roots(input)
    defer kvist.delete_string_slice(&roots)
    hash: u64 = 14695981039346656037
    for root in roots {
        hash = fnv1a_update(hash, transmute([]byte)root)
        hash = fnv1a_update(hash, []byte{0})
    }
    return hash
}

dependency_links_hash :: proc(manifest: Dependency_Fingerprint_Manifest) -> u64 {
    hash: u64 = 14695981039346656037
    for link in manifest.links {
        hash = fnv1a_update(hash, transmute([]byte)link.path)
        hash = fnv1a_update(hash, []byte{0})
        hash = fnv1a_update(hash, transmute([]byte)link.target)
        hash = fnv1a_update(hash, []byte{0})
    }
    return hash
}

compile_key_from_manifest :: proc(
    manifest: Dependency_Fingerprint_Manifest,
    imports: ^[dynamic]kvist.Import_Fingerprint = nil,
) -> string {
    hash: u64 = 14695981039346656037
    hash = fnv1a_update(hash, transmute([]byte)string(COMPILE_CACHE_VERSION))
    hash = fnv1a_update(hash, transmute([]byte)manifest.input)
    hash = fnv1a_update(hash, []byte{0})
    hash = append_fingerprint_hash(hash, manifest.roots_hash)
    if len(manifest.links) > 0 {
        hash = append_fingerprint_hash(hash, dependency_links_hash(manifest))
    }
    hash = append_fingerprint_hash(hash, manifest.compiler.content_hash)
    hash = fnv1a_update(hash, []byte{254})
    root, _ := os.split_path(manifest.input)
    for record in manifest.files {
        if imports != nil && record.path == manifest.input { continue }
        hash = fnv1a_update(hash, transmute([]byte)record.path)
        hash = fnv1a_update(hash, []byte{0})
        // Only the import snapshot can repair a changed package. Keep
        // all file hashes in graph keys and validate candidate content
        // inside the snapshot. A linked graph can have multiple bindings
        // for the same canonical file, so always key it on full contents.
        if imports != nil && len(manifest.links) == 0 && strings.has_prefix(record.path, root) &&
           strings.has_suffix(record.path, ".kvist") {
            append(imports, kvist.Import_Fingerprint{record.path, record.content_hash})
        } else {
            hash = append_fingerprint_hash(hash, record.content_hash)
        }
        hash = fnv1a_update(hash, []byte{255})
    }
    if imports != nil { return strings.clone(fmt.tprintf("%016x", hash)) }
    for record in manifest.macro_files {
        hash = fnv1a_update(hash, []byte{253})
        hash = fnv1a_update(hash, transmute([]byte)record.path)
        hash = fnv1a_update(hash, []byte{0})
        hash = append_fingerprint_hash(hash, record.content_hash)
    }
    return strings.clone(fmt.tprintf("%016x", hash))
}

fingerprint_manifest_path :: proc(anchor: string, interactive := false) -> (path: string, ok: bool) {
    base := cache_dir_or_exit()
    defer delete(base)
    dir, dir_err := os.join_path({base, "fingerprints"}, context.allocator)
    if dir_err != nil {
        return "", false
    }
    defer delete(dir)
    if !os.exists(dir) && os.make_directory_all(dir) != nil {
        return "", false
    }
    input_hash := fnv1a_update(14695981039346656037, transmute([]byte)anchor)
    // A static manifest may omit the implicit collection graph. Never use
    // that narrower snapshot to validate a later REPL request.
    name := fmt.tprintf("%016x.json", input_hash)
    when kvist.CORE_COLLECTIONS {
        if interactive { name = fmt.tprintf("repl-%016x.json", input_hash) }
    }
    path_err: os.Error
    path, path_err = os.join_path({dir, name}, context.allocator)
    return path, path_err == nil
}

load_dependency_fingerprint_manifest :: proc(path: string) -> (manifest: Dependency_Fingerprint_Manifest, ok: bool) {
    data, read_err := os.read_entire_file_from_path(path, context.allocator)
    if read_err != nil {
        return {}, false
    }
    defer delete(data)
    if json.unmarshal(data, &manifest) != nil {
        delete_dependency_fingerprint_manifest(&manifest)
        return {}, false
    }
    return manifest, true
}

dependency_fingerprint_manifest_valid :: proc(
    manifest: Dependency_Fingerprint_Manifest,
    canonical_input, anchor: string,
    compiler: Dependency_File_Fingerprint,
) -> bool {
    if manifest.version != DEPENDENCY_FINGERPRINT_VERSION ||
       manifest.input != canonical_input || manifest.anchor != anchor ||
       manifest.roots_hash != package_roots_hash(canonical_input) ||
       manifest.compiler.path != compiler.path ||
       manifest.compiler.content_hash != compiler.content_hash ||
       len(manifest.files) == 0 {
        return false
    }
    // Checking only the target files misses a link redirected to an
    // existing package. Ordinary canonical imports need no extra syscalls.
    for link in manifest.links {
        if link.path == anchor { continue } // Already checked against canonical_input.
        target, err := os.get_absolute_path(link.path, context.allocator)
        if err != nil { return false }
        defer delete(target)
        if target != link.target { return false }
    }
    for record in manifest.macro_files {
        // A same-size edit can preserve the timestamp. Rehash every read.
        hash, ok := hash_file_content(record.path)
        if timing_started {
            timing_report.fingerprint_files_hashed += 1
        }
        if !ok || !os.is_absolute_path(record.path) || hash != record.content_hash {
            if explain_cache_enabled {
                fmt.eprintln("cache: macro input changed or unreadable:", record.path)
            }
            return false
        }
    }
    for record in manifest.files {
        if !file_fingerprint_matches(record) {
            return false
        }
    }
    for record in manifest.directories {
        if !directory_fingerprint_matches_metadata(record) {
            return false
        }
    }
    return true
}

publish_dependency_fingerprint_manifest :: proc(path: string, manifest: Dependency_Fingerprint_Manifest) {
    parent, _ := os.split_path(path)
    if parent == "" {
        return
    }
    temp_dir, temp_err := os.make_directory_temp(parent, ".kvist-fingerprint-*", context.allocator)
    if temp_err != nil {
        return
    }
    defer {
        _ = os.remove_all(temp_dir)
        delete(temp_dir)
    }
    temp_path, join_err := os.join_path({temp_dir, "manifest.json"}, context.allocator)
    if join_err != nil {
        return
    }
    defer delete(temp_path)
    bytes, marshal_err := json.marshal(manifest)
    if marshal_err != nil {
        return
    }
    defer delete(bytes)
    if os.write_entire_file(temp_path, bytes) == nil {
        _ = os.rename(temp_path, path)
        prune_cache_entries(parent, FINGERPRINT_CACHE_LIMIT, ".kvist-fingerprint-")
    }
}

sorted_dependency_directories :: proc(paths: []string) -> [dynamic]string {
    directories: [dynamic]string
    for path in paths {
        dir, _ := os.split_path(path)
        if dir == "" {
            dir = "."
        }
        absolute, absolute_err := os.get_absolute_path(dir, context.allocator)
        if absolute_err != nil {
            continue
        }
        found := false
        for existing in directories {
            if existing == absolute {
                found = true
                break
            }
        }
        if found {
            delete(absolute)
        } else {
            append(&directories, absolute)
        }
    }
    slice.sort_by(directories[:], proc(a, b: string) -> bool {
        return a < b
    })
    return directories
}

build_dependency_fingerprint_manifest :: proc(
    canonical_input, anchor: string,
    compiler: Dependency_File_Fingerprint,
    previous: ^Dependency_Fingerprint_Manifest = nil,
    interactive := false,
) -> (manifest: Dependency_Fingerprint_Manifest, ok: bool) {
    manifest.version = DEPENDENCY_FINGERPRINT_VERSION
    manifest.input = strings.clone(canonical_input)
    manifest.anchor = strings.clone(anchor)
    manifest.roots_hash = package_roots_hash(canonical_input)
    manifest.compiler = clone_dependency_file_fingerprint(compiler)

    discovery_start := timing_phase_start()
    dependencies, dependency_err, dependencies_ok := kvist.source_dependency_paths(anchor, interactive, &manifest.links)
    if timing_started {
        timing_report.dependency_discovery_ms += duration_ms(discovery_start)
    }
    if !dependencies_ok {
        _ = dependency_err
        delete_dependency_fingerprint_manifest(&manifest)
        return {}, false
    }
    defer kvist.delete_string_slice(&dependencies)
    slice.sort_by(manifest.links[:], proc(a, b: kvist.Source_Dependency_Link) -> bool {
        return a.path < b.path
    })

    for path in dependencies {
        record, record_reused := reusable_file_fingerprint(previous, path)
        record_ok := record_reused
        if !record_reused {
            record, record_ok = fingerprint_file(path)
        }
        if !record_ok {
            delete_dependency_fingerprint_manifest(&manifest)
            return {}, false
        }
        append(&manifest.files, record)
        if timing_started {
            if record_reused && record.change_time_ns != 0 {
                timing_report.fingerprint_files_reused += 1
            } else {
                timing_report.fingerprint_files_hashed += 1
            }
        }
    }

    directories := sorted_dependency_directories(dependencies[:])
    defer kvist.delete_string_slice(&directories)
    for dir in directories {
        modification_time_ns, metadata_ok := directory_metadata(dir)
        if !metadata_ok {
            delete_dependency_fingerprint_manifest(&manifest)
            return {}, false
        }
        append(&manifest.directories, Dependency_Directory_Fingerprint{
            path = strings.clone(dir),
            modification_time_ns = modification_time_ns,
        })
    }
    return manifest, true
}

// Hand the caller the exact source snapshot used for lookup. Expansion may
// discover more inputs, so publication must use the completed manifest.
cached_compile_cache_key :: proc(
    input: string,
    snapshot: ^Dependency_Fingerprint_Manifest = nil,
    interactive := false,
) -> (key: string, ok: bool) {
    fingerprint_start := timing_phase_start()
    dependency_discovery_before := timing_report.dependency_discovery_ms
    defer if timing_started {
        fingerprint_ms := duration_ms(fingerprint_start) -
                          (timing_report.dependency_discovery_ms - dependency_discovery_before)
        if fingerprint_ms > 0 {
            timing_report.cache_fingerprint_ms += fingerprint_ms
        }
    }

    // A symlinked entry file can have a different macro anchor than its
    // canonical source. Never borrow the target's expansion in that case.
    info, stat_err := os.lstat(input, context.allocator)
    if stat_err != nil {
        return "", false
    }
    defer os.file_info_delete(info, context.allocator)
    if info.type == .Symlink {
        if explain_cache_enabled {
            fmt.eprintln("cache: bypassed for symlinked entry file:", input)
        }
        return "", false
    }
    canonical_input, canonical_err := os.get_absolute_path(input, context.allocator)
    if canonical_err != nil {
        return "", false
    }
    defer delete(canonical_input)
    // Two directory links to the same entry can bind "../sibling" to
    // different packages. Keep their static and REPL manifests separate.
    anchor := input
    if !os.is_absolute_path(input) {
        cwd, cwd_err := os.get_working_directory(context.allocator)
        if cwd_err != nil { return "", false }
        defer delete(cwd)
        anchor = strings.join({cwd, input}, os.Path_Separator_String, context.allocator)
    }
    defer if anchor != input { delete(anchor) }
    compiler_path, compiler_err := os.get_executable_path(context.allocator)
    if compiler_err != nil {
        return "", false
    }
    defer delete(compiler_path)
    compiler, compiler_ok := running_compiler_fingerprint(compiler_path)
    if !compiler_ok {
        return "", false
    }
    defer delete_dependency_file_fingerprint(&compiler)
    manifest_path, path_ok := fingerprint_manifest_path(anchor, interactive)
    if !path_ok {
        return "", false
    }
    defer delete(manifest_path)

    previous: Dependency_Fingerprint_Manifest
    previous_loaded := false
    loaded_manifest, loaded := load_dependency_fingerprint_manifest(manifest_path)
    if loaded {
        previous = loaded_manifest
        previous_loaded = true
    }
    defer if previous_loaded {
        delete_dependency_fingerprint_manifest(&previous)
    }
    if previous_loaded &&
       dependency_fingerprint_manifest_valid(previous, canonical_input, anchor, compiler) {
        // The process executes this compiler image for its whole lifetime.
        // Its content hash is memoized above; source files and directories
        // are still checked on every request by manifest validation.
        now := time.now()
        _ = os.change_times(manifest_path, now, now)
        if timing_started {
            timing_report.fingerprint_cache_status = "hit"
            for record in previous.files {
                if record.change_time_ns == 0 {
                    timing_report.fingerprint_files_hashed += 1
                } else {
                    timing_report.fingerprint_files_reused += 1
                }
            }
        }
        if snapshot != nil {
            snapshot^ = previous
            previous_loaded = false
        }
        return compile_key_from_manifest(previous), true
    }

    if timing_started {
        timing_report.fingerprint_cache_status = "miss"
    }
    reusable_previous: ^Dependency_Fingerprint_Manifest
    if previous_loaded &&
       previous.version == DEPENDENCY_FINGERPRINT_VERSION &&
       previous.input == canonical_input && previous.anchor == anchor {
        reusable_previous = &previous
    }
    manifest, built := build_dependency_fingerprint_manifest(
        canonical_input, anchor,
        compiler,
        reusable_previous,
        interactive,
    )
    if !built {
        return "", false
    }
    publish_dependency_fingerprint_manifest(manifest_path, manifest)
    key = compile_key_from_manifest(manifest)
    if snapshot != nil {
        snapshot^ = manifest
    } else {
        delete_dependency_fingerprint_manifest(&manifest)
    }
    return key, true
}

// A macro can use one file to choose the next. Replace the entire previous
// read set on successful expansion, including when an input disappears.
expanded_compile_cache_key :: proc(manifest: Dependency_Fingerprint_Manifest) -> string {
    if len(manifest.macro_files) > 0 {
        if path, ok := fingerprint_manifest_path(manifest.anchor); ok {
            defer delete(path)
            publish_dependency_fingerprint_manifest(path, manifest)
        }
    }
    return compile_key_from_manifest(manifest)
}
