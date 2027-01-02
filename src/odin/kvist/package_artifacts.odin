package kvist

import "core:encoding/json"
import varint "core:encoding/varint"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

IR_Package_Group :: struct {
    id:          string,
    source_root: string,
    is_root:     bool,
    decls:       [dynamic]IR_Decl,
    emitted:     Emit_Result,
    symbols:     [dynamic]string,
    source_hash: u64,
    features:    Emitter_Features,
    cache_hit:   bool,
}

PACKAGE_ARTIFACT_CACHE_VERSION :: 18

Cached_IR_Package_Group :: struct {
    version:                  int,
    paths:                    [dynamic]string,
    warnings:                 [dynamic]Compile_Warning,
    ownership_plan_adoptions: int,
    features:                 Emitter_Features,
}

Package_Dependency_Record :: struct {
    id:           string,
    dependencies: [dynamic]string,
    // These bodies are emitted inside the caller. They need no Odin import.
    specializations: [dynamic]string,
}

Package_Dependency_Manifest :: struct {
    version: int,
    root:    string,
    packages: [dynamic]Package_Dependency_Record,
}

package_artifact_hash_update :: proc(hash: u64, bytes: []byte) -> u64 {
    out := hash
    for value in bytes {
        out = (out ~ u64(value)) * 1099511628211
    }
    return out
}

package_artifact_hash_text :: proc(hash: u64, text: string) -> u64 {
    next := package_artifact_hash_update(hash, transmute([]byte)text)
    return package_artifact_hash_update(next, []byte{0})
}

package_artifact_hash_cst :: proc(hash: u64, form: CST_Form) -> u64 {
    // Keep the tree shape distinct without allocating a string for each node.
    next := package_artifact_hash_update(hash, []byte{byte(form.kind)})
    next = package_artifact_hash_text(next, form.text)
    next = package_artifact_hash_text(next, form.source_text)
    for item in form.items {
        next = package_artifact_hash_cst(next, item)
    }
    return package_artifact_hash_update(next, []byte{0xff})
}

package_artifact_hash_param :: proc(hash: u64, param: Param) -> u64 {
    next := package_artifact_hash_text(hash, param.name)
    next = package_artifact_hash_text(next, param.ty)
    next = package_artifact_hash_text(next, fmt.tprintf("%d", param.ownership))
    next = package_artifact_hash_text(next, param.owner_flag)
    next = package_artifact_hash_text(next, fmt.tprintf("%t", param.has_default))
    if param.has_default {
        next = package_artifact_hash_cst(next, param.default_value)
    }
    return next
}

package_decls_interface_hash :: proc(decls: []IR_Decl, program: ^Emitter = nil) -> u64 {
    hash: u64 = 14695981039346656037
    for decl in decls {
        hash = package_artifact_hash_text(hash, fmt.tprintf("%d", decl.kind))
        #partial switch decl.kind {
        case .Const:
            hash = package_artifact_hash_text(hash, decl.const_decl.name)
            hash = package_artifact_hash_text(hash, decl.const_decl.ty)
            hash = package_artifact_hash_text(hash, decl.const_decl.type_alias)
            hash = package_artifact_hash_text(hash, fmt.tprintf("%d", decl.const_decl.init_kind))
            hash = package_artifact_hash_cst(hash, decl.const_decl.value)
            // Parsed overloads store their members separately from the value.
            for member in decl.const_decl.overload_members {
                hash = package_artifact_hash_text(hash, member)
            }
            when CORE_COLLECTIONS {
                if derived := decl.const_decl.derived_overload; derived != nil {
                    for slot in derived.receivers {
                        hash = package_artifact_hash_text(hash, fmt.tprintf("%s/%d", derived.generic, slot.index))
                    }
                }
                if decl.const_decl.operation != nil {
                    hash = package_artifact_hash_cst(hash, decl.const_decl.operation.syntax)
                    for protocol in decl.const_decl.operation.protocols {
                        hash = package_artifact_hash_text(hash, protocol.name)
                        hash = package_artifact_hash_cst(hash, protocol.syntax)
                    }
                }
            }
        case .Var:
            hash = package_artifact_hash_text(hash, decl.var_decl.name)
            hash = package_artifact_hash_text(hash, decl.var_decl.ty)
        case .Struct:
            hash = package_artifact_hash_text(hash, decl.struct_decl.name)
            for field in decl.struct_decl.fields {
                hash = package_artifact_hash_text(hash, field.name)
                // Data decoders use the original field and enum spellings as keys.
                hash = package_artifact_hash_text(hash, field.source_name)
                hash = package_artifact_hash_text(hash, field.ty)
                hash = package_artifact_hash_text(
                    hash,
                    fmt.tprintf(
                        "%t:%t:%t:%t",
                        field.is_using,
                        field.owns_string,
                        field.owns_dynamic_array,
                        field.has_default,
                    ),
                )
                // Constructors and decoders embed omitted field values in the caller.
                if field.has_default {
                    hash = package_artifact_hash_cst(hash, field.default_value)
                }
            }
        case .Enum:
            hash = package_artifact_hash_text(hash, decl.enum_decl.name)
            for variant in decl.enum_decl.variants {
                hash = package_artifact_hash_text(hash, variant.name)
                hash = package_artifact_hash_text(hash, variant.source_name)
                if variant.has_value {
                    hash = package_artifact_hash_cst(hash, variant.value)
                }
            }
        case .Union:
            hash = package_artifact_hash_text(hash, decl.union_decl.name)
            for variant in decl.union_decl.variants {
                hash = package_artifact_hash_text(hash, variant.name)
                hash = package_artifact_hash_text(hash, variant.ty)
            }
        case .Proc:
            proc_decl := decl.proc_decl
            ownership_contract := procedure_result_ownership_contract(
                &proc_decl,
            )
            hash = package_artifact_hash_text(hash, proc_decl.name)
            hash = package_artifact_hash_text(hash, proc_decl.calling_convention)
            when EXTERNAL_OWNERS {
                if lifetime := proc_decl.external_lifetime; lifetime.source != 0 {
                    hash = package_artifact_hash_text(hash, fmt.tprintf("external-lifetime:%d:%d", lifetime.source, lifetime.result))
                }
            }
            hash = package_artifact_hash_text(
                hash,
                fmt.tprintf(
                    "%d:%t:%t",
                    ownership_contract.result_flow,
                    ownership_contract.result_uncertain,
                    ownership_contract.result_fields_uncertain,
                ),
            )
            for field_index in ownership_contract.owned_result_fields {
                hash = package_artifact_hash_text(
                    hash,
                    fmt.tprintf("owned-field:%d", field_index),
                )
            }
            for leaf in ownership_contract.owned_result_leaf_fields {
                hash = package_artifact_hash_text(hash, "owned-leaf")
                hash = package_artifact_hash_text(hash, leaf.name)
                hash = package_artifact_hash_text(hash, leaf.ty)
            }
            when CORE_COLLECTIONS {
                for item in proc_decl.protocol_items {
                    hash = package_artifact_hash_text(hash, fmt.tprintf("%s/%s/%s/%d/%t", item.protocol, item.operation, item.name, item.index, item.explicit))
                    for receiver in item.receivers { hash = package_artifact_hash_text(hash, receiver) }
                }
            }
            for param in proc_decl.params {
                hash = package_artifact_hash_param(hash, param)
            }
            when CORE_COLLECTIONS {
                if proc_decl.returns.associated != nil {
                    hash = package_artifact_hash_text(hash, "associated-result")
                    hash = package_artifact_hash_text(hash, proc_decl.returns.associated.operation)
                }
                for requirement in proc_decl.extension_requirements {
                    hash = package_artifact_hash_text(hash, "extension")
                    hash = package_artifact_hash_text(hash, requirement.operation)
                    hash = package_artifact_hash_text(hash, requirement.receiver)
                }
            }
            hash = package_artifact_hash_text(hash, fmt.tprintf("%d", proc_decl.returns.kind))
            hash = package_artifact_hash_text(hash, proc_decl.returns.single_ty)
            hash = package_artifact_hash_text(
                hash,
                fmt.tprintf("%d", proc_decl.returns.single_ownership),
            )
            for named in proc_decl.returns.named {
                hash = package_artifact_hash_text(hash, named.name)
                hash = package_artifact_hash_text(hash, named.ty)
                hash = package_artifact_hash_text(hash, fmt.tprintf("%d", named.ownership))
            }
            for constraint in proc_decl.where_constraints {
                hash = package_artifact_hash_cst(hash, constraint)
            }
            // A consumer emits this call itself. Hash the resolved
            // destructor even for a wrapper in another package, whose
            // own source and return type can remain unchanged.
            when EXPERIMENTAL_EXTENSIONS {
                // Callers emit cleanup for a selected adapter, even if
                // only its body changes and the result type stays fixed.
                if proc_decl.operation_slice != .Unknown {
                    hash = package_artifact_hash_text(hash, fmt.tprintf("operation-slice:%d:%d", proc_decl.operation_slice, proc_decl.operation_slice_inputs))
                }
                if program != nil {
                    for index in 0..<result_dependency_count(&proc_decl) {
                        if !nested_array_type(result_dependency_type(&proc_decl, index)) { continue }
                        cleanup, mixed := nested_result_slot_cleanup(program, &proc_decl, index)
                        hash = package_artifact_hash_text(hash, fmt.tprintf("cleanup:%d:%t:%s", index, mixed, cleanup))
                    }
                }
            }
            procedure_ownership_contract_delete(&ownership_contract)
        case .Source:
            hash = package_artifact_hash_text(hash, decl.source_decl.name)
            hash = package_artifact_hash_text(hash, decl.source_decl.state_ty)
            hash = package_artifact_hash_text(hash, decl.source_decl.item_ty)
            // The consuming package emits calls to these procedures directly.
            hash = package_artifact_hash_text(hash, decl.source_decl.next_name)
            hash = package_artifact_hash_text(hash, decl.source_decl.dispose_name)
            for param in decl.source_decl.params {
                hash = package_artifact_hash_param(hash, param)
            }
        case .Transform:
            hash = package_artifact_hash_text(hash, decl.transform_decl.name)
            hash = package_artifact_hash_cst(hash, decl.transform_decl.spec)
        case .Raw:
            hash = package_artifact_hash_text(hash, decl.raw_text)
        case:
        }
    }
    return hash
}

package_group_source_hash :: proc(
    group: IR_Package_Group,
    interface_hash: u64,
    expansions: map[string]u64 = nil,
) -> (hash: u64, ok: bool) {
    hash = 14695981039346656037
    // A source package may be instantiated under more than one nested alias
    // prefix in the same program. File contents alone do not identify that
    // emitted declaration set: reusing an artifact created for `a__util`
    // when the next graph needs both `a__util` and `b__util` silently drops
    // declarations. Include the resolved interface (and therefore qualified
    // declaration identities) in the cache key.
    hash = package_artifact_hash_text(hash, fmt.tprintf("%016x", interface_hash))
    paths: [dynamic]string
    defer delete(paths)
    for decl in group.decls {
        if decl.source_path == "" || contains_text(paths[:], decl.source_path) {
            continue
        }
        append(&paths, decl.source_path)
        bytes, read_err := os.read_entire_file_from_path(decl.source_path, context.allocator)
        if read_err != nil {
            return 0, false
        }
        hash = package_artifact_hash_text(hash, decl.source_path)
        if expansion, found := expansions[decl.source_path]; found {
            hash = package_artifact_hash_text(hash, fmt.tprintf("%016x", expansion))
        }
        hash = package_artifact_hash_update(hash, bytes)
        delete(bytes)
    }
    return hash, true
}

package_group_cache_path :: proc(
    cache_dir, group_id: string,
    source_hash, interface_hash: u64,
) -> (string, bool) {
    if cache_dir == "" {
        return "", false
    }
    name := fmt.tprintf(
        "%s-%016x-%016x.bin",
        group_id,
        source_hash,
        interface_hash,
    )
    path, path_err := os.join_path({cache_dir, name}, context.allocator)
    return path, path_err == nil
}

delete_cached_emitter_features :: proc(features: ^Emitter_Features) {
    delete(features.thread_starts)
    delete(features.thread_detaches)
    delete(features.data_literals)
    features^ = {}
}

load_cached_package_group :: proc(path: string) -> (Emit_Result, Emitter_Features, bool) {
    bytes, read_err := os.read_entire_file_from_path(path, context.allocator)
    if read_err != nil {
        return {}, {}, false
    }
    defer delete(bytes)
    reader, intact := cache_read_packet(bytes, path)
    if !intact { return {}, {}, false }
    header, have_header := cache_read_text(&reader)
    output, have_output := cache_read_text(&reader)
    if !have_header || !have_output || output == "" { return {}, {}, false }
    cached: Cached_IR_Package_Group
    parsed := json.unmarshal(transmute([]byte)header, &cached) == nil
    compact := Compact_Source_Map{paths = cached.paths}
    defer delete_compact_source_map(&compact)
    entries: [dynamic]Source_Map_Entry
    valid := false
    if parsed && cached.version == PACKAGE_ARTIFACT_CACHE_VERSION &&
       read_package_map_values(&reader, &compact) {
        entries, valid = expand_compact_source_map(compact)
    }
    if !valid {
        compile_warning_slice_delete(cached.warnings)
        delete_cached_emitter_features(&cached.features)
        return {}, {}, false
    }
    now := time.now()
    _ = os.change_times(path, now, now)
    return Emit_Result{
        output = strings.clone(output),
        source_map = entries,
        warnings = cached.warnings,
        ownership_plan_adoptions = cached.ownership_plan_adoptions,
    }, cached.features, true
}

publish_package_cache_bytes :: proc(path: string, bytes: []byte) {
    parent, _ := os.split_path(path)
    if parent == "" {
        return
    }
    temp_dir, temp_err := os.make_directory_temp(
        parent,
        ".kvist-package-*",
        context.allocator,
    )
    if temp_err != nil {
        return
    }
    defer {
        _ = os.remove_all(temp_dir)
        delete(temp_dir)
    }
    temp_path, join_err := os.join_path(
        {temp_dir, "artifact.json"},
        context.allocator,
    )
    if join_err != nil {
        return
    }
    defer delete(temp_path)
    if os.write_entire_file(temp_path, bytes) == nil {
        _ = os.rename(temp_path, path)
    }
}

// Keep the generated Odin verbatim. Map coordinates are mostly small
// integers, and decoding each one through JSON reflection dominated reuse.
read_package_map_values :: proc(reader: ^Cache_Reader, compact: ^Compact_Source_Map) -> bool {
    count := cache_read_size(reader) or_return
    if count == 0 || count%COMPACT_SOURCE_MAP_STRIDE != 0 || count > len(reader.data) { return false }
    reserve(&compact.values, count)
    for _ in 0..<count {
        value, size, err := varint.decode_ileb128(reader.data)
        if err != .None || value < i128(min(i64)) || value > i128(max(i64)) { return false }
        append(&compact.values, i64(value))
        reader.data = reader.data[size:]
    }
    return len(reader.data) == 0
}

publish_cached_package_group :: proc(
    path: string,
    emitted: Emit_Result,
    features: Emitter_Features,
) {
    source_map := compact_source_map(emitted.source_map[:])
    defer delete_compact_source_map(&source_map)
    bytes, marshal_err := json.marshal(Cached_IR_Package_Group{
        version = PACKAGE_ARTIFACT_CACHE_VERSION,
        paths = source_map.paths,
        warnings = emitted.warnings,
        ownership_plan_adoptions = emitted.ownership_plan_adoptions,
        features = features,
    })
    if marshal_err != nil {
        return
    }
    defer delete(bytes)
    writer: Cache_Writer
    defer delete(writer.data)
    reserve(&writer.data, len(bytes)+len(emitted.output)+len(source_map.values)*2+20)
    cache_write_text(&writer, string(bytes))
    cache_write_text(&writer, emitted.output)
    cache_write_size(&writer, len(source_map.values))
    buffer: [varint.LEB128_MAX_BYTES]byte
    for value in source_map.values {
        size, err := varint.encode_ileb128(buffer[:], i128(value))
        if err != .None { return }
        append(&writer.data, ..buffer[:size])
    }
    cache_write_packet(&writer, path)
}

delete_package_dependency_manifest :: proc(manifest: ^Package_Dependency_Manifest) {
    delete(manifest.root)
    for &record in manifest.packages {
        delete(record.id)
        delete_string_slice(&record.dependencies)
        delete_string_slice(&record.specializations)
    }
    delete(manifest.packages)
    manifest^ = {}
}

package_dependency_manifest_path :: proc(
    cache_dir, root_path: string,
) -> (string, bool) {
    if cache_dir == "" {
        return "", false
    }
    absolute, absolute_err := os.get_absolute_path(root_path, context.allocator)
    if absolute_err != nil {
        return "", false
    }
    defer delete(absolute)
    root_hash := package_artifact_hash_update(
        14695981039346656037,
        transmute([]byte)absolute,
    )
    name := fmt.tprintf("graph-%016x.json", root_hash)
    path, path_err := os.join_path({cache_dir, name}, context.allocator)
    return path, path_err == nil
}

load_package_dependency_manifest :: proc(
    path, root_path: string,
) -> (manifest: Package_Dependency_Manifest, ok: bool) {
    bytes, read_err := os.read_entire_file_from_path(path, context.allocator)
    if read_err != nil {
        return manifest, false
    }
    defer delete(bytes)
    if json.unmarshal(bytes, &manifest) != nil ||
       manifest.version != PACKAGE_ARTIFACT_CACHE_VERSION {
        delete_package_dependency_manifest(&manifest)
        return manifest, false
    }
    now := time.now()
    _ = os.change_times(path, now, now)
    return manifest, true
}

package_manifest_dependencies :: proc(
    manifest: Package_Dependency_Manifest,
    group_id: string,
) -> Package_Dependency_Record {
    for record in manifest.packages {
        if record.id == group_id {
            return record
        }
    }
    return {}
}

package_dependency_entries_hash :: proc(
    dependencies: []string,
    hashes: map[string]u64,
) -> u64 {
    hash: u64 = 14695981039346656037
    sorted: [dynamic]string
    defer delete(sorted)
    append(&sorted, ..dependencies)
    slice.sort_by(sorted[:], proc(a, b: string) -> bool {
        return a < b
    })
    for dependency in sorted {
        hash = package_artifact_hash_text(hash, dependency)
        if dependency_hash, found := hashes[dependency]; found {
            text := fmt.tprintf("%016x", dependency_hash)
            hash = package_artifact_hash_text(hash, text)
        }
    }
    return hash
}

package_dependency_hash :: proc(
    record: Package_Dependency_Record,
    interfaces, procedure_sources: map[string]u64,
) -> u64 {
    hash := package_dependency_entries_hash(record.dependencies[:], interfaces)
    if len(record.specializations) > 0 {
        bodies := package_dependency_entries_hash(record.specializations[:], procedure_sources)
        hash = package_artifact_hash_text(hash, fmt.tprintf("specializations:%016x", bodies))
    }
    return hash
}

publish_package_dependency_manifest :: proc(path: string, manifest: Package_Dependency_Manifest) {
    bytes, marshal_err := json.marshal(manifest)
    if marshal_err == nil {
        defer delete(bytes)
        publish_package_cache_bytes(path, bytes)
    }
}

package_artifact_id :: proc(path: string) -> string {
    hash := package_artifact_hash_update(14695981039346656037, transmute([]byte)path)
    return strings.clone(fmt.tprintf("kvp_%016x", hash))
}

canonical_decl_source_root :: proc(decl: IR_Decl, root_dir: string) -> string {
    if decl.source_path == "" {
        return strings.clone(root_dir)
    }
    dir, _ := os.split_path(decl.source_path)
    if dir == "" {
        dir = "."
    }
    absolute, absolute_err := os.get_absolute_path(dir, context.allocator)
    if absolute_err != nil {
        return strings.clone(dir)
    }
    return absolute
}

delete_ir_package_groups :: proc(groups: ^[dynamic]IR_Package_Group) {
    for &group in groups^ {
        delete(group.id)
        delete(group.source_root)
        delete(group.decls)
        delete(group.emitted.output)
        source_map_slice_delete(group.emitted.source_map)
        compile_warning_slice_delete(group.emitted.warnings)
        delete_string_slice(&group.symbols)
        delete_cached_emitter_features(&group.features)
    }
    delete(groups^)
    groups^ = nil
}

find_or_add_package_group :: proc(
    groups: ^[dynamic]IR_Package_Group,
    source_root, root_dir: string,
) -> int {
    for group, i in groups^ {
        if group.source_root == source_root {
            return i
        }
    }
    is_root := source_root == root_dir
    id := strings.clone("root")
    if !is_root {
        delete(id)
        id = package_artifact_id(source_root)
    }
    append(groups, IR_Package_Group{
        id = id,
        source_root = strings.clone(source_root),
        is_root = is_root,
    })
    return len(groups^)-1
}

group_ir_decls_by_package :: proc(program: IR_Program, root_path: string) -> ([dynamic]IR_Package_Group, bool) {
    root_absolute, root_err := os.get_absolute_path(root_path, context.allocator)
    if root_err != nil {
        return nil, false
    }
    defer delete(root_absolute)
    root_dir, _ := os.split_path(root_absolute)
    if root_dir == "" {
        root_dir = "."
    }

    groups: [dynamic]IR_Package_Group
    // Indices stay valid across resizes until the sort below.
    by_path := make(map[string]int)
    defer delete(by_path)
    for decl in program.decls {
        idx, known := by_path[decl.source_path]
        if !known {
            source_root := canonical_decl_source_root(decl, root_dir)
            idx = find_or_add_package_group(&groups, source_root, root_dir)
            delete(source_root)
            by_path[decl.source_path] = idx
        }
        append(&groups[idx].decls, decl)
    }
    slice.sort_by(groups[:], proc(a, b: IR_Package_Group) -> bool {
        if a.is_root != b.is_root {
            return a.is_root
        }
        return a.id < b.id
    })
    return groups, true
}

odin_identifier_start :: proc(ch: u8) -> bool {
    return ch == '_' ||
           (ch >= 'a' && ch <= 'z') ||
           (ch >= 'A' && ch <= 'Z')
}

odin_identifier_continue :: proc(ch: u8) -> bool {
    return odin_identifier_start(ch) || (ch >= '0' && ch <= '9')
}

top_level_odin_symbol :: proc(line: string) -> string {
    if line == "" || !odin_identifier_start(line[0]) { return "" }
    end := 1
    for end < len(line) && odin_identifier_continue(line[end]) { end += 1 }
    name := line[:end]
    if name == "package" || name == "import" || !strings.has_prefix(strings.trim_space(line[end:]), ":") {
        return ""
    }
    return name
}

collect_top_level_odin_symbols :: proc(output: string) -> [dynamic]string {
    symbols: [dynamic]string
    seen := make(map[string]bool)
    defer delete(seen)
    lines := strings.split_lines(output, context.allocator)
    defer delete(lines)
    for line in lines {
        if name := top_level_odin_symbol(line); name != "" && !seen[name] {
            seen[name] = true
            append(&symbols, strings.clone(name))
        }
    }
    return symbols
}

Package_Symbol_Origin :: struct {
    package_id: string,
    symbol:     string,
}

Generated_Import :: struct {
    alias: string,
    line:  string,
}

delete_generated_imports :: proc(imports: ^[dynamic]Generated_Import) {
    for item in imports^ {
        delete(item.alias)
        delete(item.line)
    }
    delete(imports^)
    imports^ = nil
}

generated_import_alias :: proc(line: string) -> (string, bool) {
    trimmed := strings.trim_space(line)
    if !strings.has_prefix(trimmed, "import ") {
        return "", false
    }
    rest := strings.trim_space(trimmed[len("import "):])
    if rest == "" {
        return "", false
    }
    if rest[0] == '"' {
        path := unquote_string(rest)
        defer delete(path)
        return import_default_alias(path), true
    }
    end := 0
    for end < len(rest) &&
        rest[end] != ' ' &&
        rest[end] != '\t' &&
        rest[end] != '\r' &&
        rest[end] != '\n' {
        end += 1
    }
    if end == 0 {
        return "", false
    }
    return strings.clone(rest[:end]), true
}

collect_generated_imports :: proc(groups: []IR_Package_Group) -> [dynamic]Generated_Import {
    imports: [dynamic]Generated_Import
    seen := make(map[string]bool)
    defer delete(seen)
    for group in groups {
        lines := strings.split_lines(group.emitted.output, context.allocator)
        defer delete(lines)
        for line in lines {
            alias, ok := generated_import_alias(line)
            if !ok { continue }
            if alias == "" || seen[alias] {
                delete(alias)
                continue
            }
            seen[alias] = true
            append(&imports, Generated_Import{alias, strings.clone(strings.trim_space(line))})
        }
    }
    return imports
}

// Qualifying the output records every alias used by the linked program.
// Remove local imports in one pass over this group's final source. A full
// scan per alias becomes expensive for applications with many packages.
exclude_local_imports :: proc(output: string, used: ^map[string]bool) {
    if len(used^) == 0 { return }
    lines := strings.split_lines(output, context.allocator)
    defer delete(lines)
    for line in lines {
        alias, ok := generated_import_alias(line)
        if !ok { continue }
        delete_key(used, alias)
        delete(alias)
        if len(used^) == 0 { break }
    }
}

foreign_package_symbol_map :: proc(
    groups: []IR_Package_Group,
    current: int,
) -> map[string]Package_Symbol_Origin {
    origins := make(map[string]Package_Symbol_Origin)
    // The shared runtime is a dependency of every generated source package;
    // it cannot depend on declarations from any of them. Besides creating a
    // backwards package edge, treating their symbols as visible here can
    // rewrite an unrelated runtime parameter or local with the same name.
    if groups[current].id == "kvp_shared" {
        return origins
    }
    local := make(map[string]bool)
    defer delete(local)
    for symbol in groups[current].symbols {
        local[symbol] = true
    }
    for group, idx in groups {
        if idx == current {
            continue
        }
        // Imported source packages are compiled independently of the root
        // application. A root declaration therefore cannot be a dependency
        // of an imported package, even when its generated name happens to
        // match an identifier in that package.
        if !groups[current].is_root && group.is_root {
            continue
        }
        for symbol in group.symbols {
            if !local[symbol] {
                origins[symbol] = Package_Symbol_Origin{
                    package_id = group.id,
                    symbol = symbol,
                }
            }
        }
    }
    return origins
}

qualify_generated_package_output :: proc(
    output: string,
    origins: map[string]Package_Symbol_Origin,
    used_aliases: ^map[string]bool = nil,
) -> (qualified: string, dependencies: [dynamic]string) {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    copied, i, block_depth := 0, 0, 0
    quote: u8
    for i < len(output) {
        ch := output[i]
        next := u8(0)
        if i+1 < len(output) { next = output[i+1] }
        if quote != 0 {
            if ch == '\\' && quote != '`' && i+1 < len(output) {
                i += 2
                continue
            }
            if ch == quote { quote = 0 }
            i += 1
            continue
        }
        if ch == '/' && next == '*' {
            block_depth += 1
            i += 2
            continue
        }
        if block_depth > 0 {
            if ch == '*' && next == '/' {
                block_depth -= 1
                i += 2
            } else {
                i += 1
            }
            continue
        }
        if ch == '/' && next == '/' {
            for i < len(output) && output[i] != '\n' { i += 1 }
            continue
        }
        if ch == '"' || ch == '\'' || ch == '`' {
            quote = ch
            i += 1
            continue
        }
        if !odin_identifier_start(ch) {
            i += 1
            continue
        }
        end := i+1
        for end < len(output) && odin_identifier_continue(output[end]) { end += 1 }
        token := output[i:end]
        // A qualified member belongs to its qualifier. The alias itself
        // must be a whole token, so t__testing.T never implies testing.T.
        if i == 0 || output[i-1] != '.' {
            if used_aliases != nil && end < len(output) && output[end] == '.' {
                used_aliases^[token] = true
            }
            if origin, found := origins[token]; found {
                strings.write_string(&builder, output[copied:i])
                strings.write_string(&builder, origin.package_id)
                strings.write_byte(&builder, '.')
                copied = i
                if !contains_text(dependencies[:], origin.package_id) {
                    append(&dependencies, strings.clone(origin.package_id))
                }
            }
        }
        i = end
    }
    if len(dependencies) == 0 { return strings.clone(output), dependencies }
    strings.write_string(&builder, output[copied:])
    return strings.clone(strings.to_string(builder)), dependencies
}

generated_package_import_lines :: proc(dependencies: []string) -> [dynamic]string {
    imports: [dynamic]string
    for dependency in dependencies {
        append(
            &imports,
            strings.clone(fmt.tprintf(
                "import %s \"__KVIST_PACKAGE_%s__\"",
                dependency,
                dependency,
            )),
        )
    }
    return imports
}

// An emitted specialization can belong to any other package, including one
// later in emission order. Resolve all source hashes before consulting the cache.
prepare_package_cache_hashes :: proc(
    groups: []IR_Package_Group,
    program: IR_Program,
    macro_files: []Macro_File_Dependency,
    expanded: []CST_Top_Form,
    interfaces, procedure_sources: ^map[string]u64,
) -> bool {
    // Set the allocator before the first map[string]u64 write. On Linux
    // i386 Odin dev-2026-09 can lose the context when growing a nil map.
    interfaces^ = make(map[string]u64, len(groups))
    procedure_sources^ = make(map[string]u64)
    features: Emitter_Features
    contracts := Emitter{decls = program.decls[:], features = &features}
    defer delete(contracts.local_types)
    defer delete(contracts.local_type_scope_marks)
    defer delete(contracts.local_struct_scope_marks)
    defer delete(contracts.local_union_scope_marks)
    defer delete(contracts.callback_context_scope_marks)
    for group in groups {
        interfaces[group.id] = package_decls_interface_hash(group.decls[:], &contracts)
    }
    // Selection happens at the caller. A new candidate can change a call
    // even when the previous generation had no edge to that adapter.
    extension_hash: u64
    when CORE_COLLECTIONS {
        for decl in program.decls {
            if decl.kind == .Struct && decl.struct_decl.invoke != "" {
                extension_hash = package_artifact_hash_text(extension_hash, decl.struct_decl.name)
                extension_hash = package_artifact_hash_text(extension_hash, decl.struct_decl.invoke)
            }
            if decl.kind == .Source && decl.source_decl.protocol_operation != "" {
                extension_hash = package_artifact_hash_text(extension_hash, decl.source_decl.protocol_operation)
                extension_hash = package_artifact_hash_text(extension_hash, decl.source_decl.name)
            }
            // Callback captures and managed results can specialize the
            // implementation itself in the caller, as well as its wrappers.
            if decl.kind == .Proc && (decl.proc_decl.operation_member || len(decl.proc_decl.mapping_requirements) > 0) {
                extension_hash = package_artifact_hash_text(extension_hash, decl.proc_decl.name)
                for form in decl.proc_decl.body {
                    extension_hash = package_artifact_hash_cst(extension_hash, form)
                }
            }
            if decl.kind != .Const || len(decl.const_decl.extension_members) == 0 { continue }
            extension_hash = package_artifact_hash_text(extension_hash, decl.const_decl.name)
            // A shared operation can stay unchanged when the explicit
            // adoption that enables a core fallback disappears.
            if op := decl.const_decl.operation; op != nil {
                for ty in op.core_receivers {
                    extension_hash = package_artifact_hash_text(extension_hash, ty)
                }
            }
            for member in decl.const_decl.extension_members {
                extension_hash = package_artifact_hash_text(extension_hash, member)
            }
        }
        if extension_hash != 0 {
            for group in groups {
                extension_hash = package_artifact_hash_text(extension_hash, fmt.tprintf("%s/%x", group.id, interfaces[group.id]))
            }
        }
    }
    // Macro-only packages disappear before Odin dependencies are collected.
    // Hash the expansion at the use site so edits invalidate the affected
    // package even when its own file and exported signatures are unchanged.
    expansions := make(map[string]u64)
    defer delete(expansions)
    for top in expanded {
        hash, found := expansions[top.source_path]
        if !found do hash = 14695981039346656037
        expansions[top.source_path] = package_artifact_hash_cst(hash, top.form)
    }
    for &group in groups {
        source_hash, hash_ok := package_group_source_hash(group, interfaces[group.id], expansions)
        if !hash_ok do return false
        // Imported macros can change procedure bodies without changing the
        // declared interface. Conservatively cover the entire expansion.
        for file in macro_files {
            source_hash = package_artifact_hash_text(source_hash, file.path)
            source_hash = package_artifact_hash_text(source_hash, fmt.tprintf("%016x", file.content_hash))
        }
        if extension_hash != 0 { source_hash = package_artifact_hash_text(source_hash, fmt.tprintf("%x", extension_hash)) }
        group.source_hash = source_hash
        // Only callers that specialize a procedure depend on its package's
        // implementation. Ordinary calls still depend on the interface alone.
        for decl in group.decls {
            if decl.kind == .Proc {
                procedure_sources[decl.proc_decl.name] = source_hash
            }
        }
    }
    return true
}

emit_ir_program_with_package_artifacts :: proc(
    program: IR_Program,
    root_path: string,
    profile: ^Compile_Profile = nil,
    cache_dir := "",
    macro_files: []Macro_File_Dependency = nil,
    expanded: []CST_Top_Form = nil,
) -> (result: Package_Emit_Result, err: Compile_Error, ok: bool) {
    err_prepare, ok_prepare := prepare_ir_decls_for_emission(program.decls[:], profile, program.direct_returns)
    if !ok_prepare {
        return result, err_prepare, false
    }
    phase_start: time.Tick
    if profile != nil { phase_start = time.tick_now() }
    // Grouping copies declaration values. Run lifetime/ownership inference
    // first so interface hashes and dependency cache keys include the same
    // inferred contracts that emission consumes.
    groups, grouped := group_ir_decls_by_package(program, root_path)
    if !grouped {
        return result, Compile_Error{message = "could not group generated packages"}, false
    }
    defer delete_ir_package_groups(&groups)

    manifest_path, manifest_path_ok := package_dependency_manifest_path(
        cache_dir,
        root_path,
    )
    defer if manifest_path != "" {
        delete(manifest_path)
    }
    previous_manifest := Package_Dependency_Manifest{}
    previous_manifest_ok := false
    if manifest_path_ok && os.exists(manifest_path) {
        previous_manifest, previous_manifest_ok = load_package_dependency_manifest(
            manifest_path,
            root_path,
        )
    }
    defer if previous_manifest_ok {
        delete_package_dependency_manifest(&previous_manifest)
    }
    root_index := -1
    import_cache := Emitter_Import_Cache{}
    emitter_import_cache_init(&import_cache)
    defer emitter_import_cache_delete(&import_cache)
    shared_features := Emitter_Features{}
    defer {
        delete(shared_features.thread_starts)
        delete(shared_features.thread_detaches)
        delete(shared_features.data_literals)
    }
    interfaces, procedure_sources: map[string]u64
    defer delete(interfaces)
    defer delete(procedure_sources)
    caching := manifest_path_ok && prepare_package_cache_hashes(
        groups[:], program, macro_files, expanded, &interfaces, &procedure_sources,
    )
    next_manifest := Package_Dependency_Manifest{}
    defer delete_package_dependency_manifest(&next_manifest)
    if caching {
        next_manifest = Package_Dependency_Manifest{
            version = PACKAGE_ARTIFACT_CACHE_VERSION,
            root = strings.clone(root_path),
            packages = make([dynamic]Package_Dependency_Record, len(groups)),
        }
    }
    if profile != nil { profile.package_validation_ns += profile_elapsed_ns(phase_start) }
    for &group, idx in groups {
        if profile != nil { phase_start = time.tick_now() }
        previous: Package_Dependency_Record
        specializations: ^[dynamic]string
        cache_path := ""
        cache_path_ok := false
        if caching {
            record := &next_manifest.packages[idx]
            record.id = strings.clone(group.id)
            specializations = &record.specializations
            previous = package_manifest_dependencies(previous_manifest, group.id)
            cache_path, cache_path_ok = package_group_cache_path(
                cache_dir,
                group.id,
                group.source_hash,
                package_dependency_hash(previous, interfaces, procedure_sources),
            )
        }
        if cache_path_ok && os.exists(cache_path) {
            cached, cached_features, cached_ok := load_cached_package_group(cache_path)
            if cached_ok {
                group.emitted = cached
                group.features = cached_features
                // Carry the hidden dependencies through repeated cache hits.
                for name in previous.specializations {
                    append(specializations, strings.clone(name))
                }
                group.cache_hit = true
                result.packages_reused += 1
                delete(cache_path)
                if group.is_root {
                    root_index = idx
                }
                if profile != nil { profile.package_load_ns += profile_elapsed_ns(phase_start) }
                continue
            }
        }
        if profile != nil { profile.package_load_ns += profile_elapsed_ns(phase_start) }
        emitted_decls: [dynamic]IR_Decl
        if group.is_root {
            root_index = idx
            append(&emitted_decls, ..group.decls[:])
        } else {
            append(&emitted_decls, IR_Decl{
                kind = .Package,
                package_name = group.id,
            })
            append(&emitted_decls, ..group.decls[:])
        }
        group_features := Emitter_Features{}
        emitted, emit_err, emit_ok := emit_selected_decls_with_source_map(
            program.decls[:],
            emitted_decls[:],
            suppress_shared_helpers = true,
            aggregate_features = &group_features,
            data_literal_prefix = group.id,
            analysis_prepared = true,
            profile = profile,
            shared_import_cache = &import_cache,
            specialized_procedures = specializations,
            direct_returns = program.direct_returns,
        )
        delete(emitted_decls)
        if !emit_ok {
            if cache_path != "" {
                delete(cache_path)
            }
            delete_cached_emitter_features(&group_features)
            return result, emit_err, false
        }
        group.emitted = emitted
        // Thread helpers call declarations from the package that requested
        // them and may use package-local task types. Keep them in that package
        // instead of moving them to the dependency-only shared runtime.
        delete(group_features.thread_starts)
        group_features.thread_starts = nil
        delete(group_features.thread_detaches)
        group_features.thread_detaches = nil
        group.features = group_features
        if cache_path != "" {
            delete(cache_path)
        }
        result.packages_emitted += 1
    }
    if profile != nil { phase_start = time.tick_now() }
    all_imports := collect_generated_imports(groups[:])
    defer delete_generated_imports(&all_imports)
    for &group in groups {
        group.symbols = collect_top_level_odin_symbols(group.emitted.output)
    }
    link: Collection_Link
    when CORE_COLLECTIONS {
        link = collection_link_view(groups[:], program, &import_cache)
    }
    linked_sources: [dynamic]IR_Package_Group
    defer delete(linked_sources)
    for group, i in groups {
        if link.active && i == link.data { continue }
        if link.active { append(&linked_sources, group) }
        if link.active && i == link.coll {
            merge_emitter_features(&shared_features, link.selected)
        } else {
            merge_emitter_features(&shared_features, group.features)
        }
    }
    if profile != nil { profile.package_link_ns += profile_elapsed_ns(phase_start) }
    shared_package := IR_Decl{
        kind = .Package,
        package_name = "kvp_shared",
    }
    shared_emitted, shared_err, shared_ok := emit_selected_decls_with_source_map(
        program.decls[:],
        []IR_Decl{shared_package},
        initial_features = &shared_features,
        data_helper_sources = linked_sources[:] if link.active else groups[:],
        analysis_prepared = true,
        profile = profile,
        shared_import_cache = &import_cache,
    )
    if !shared_ok {
        return result, shared_err, false
    }
    result.packages_emitted += 1
    if profile != nil { phase_start = time.tick_now() }
    append(&groups, IR_Package_Group{
        id = strings.clone("kvp_shared"),
        source_root = strings.clone(""),
        emitted = shared_emitted,
        symbols = collect_top_level_odin_symbols(shared_emitted.output),
    })
    if root_index < 0 {
        return result, Compile_Error{message = "generated package graph has no root package"}, false
    }

    for &group, idx in groups {
        origins := foreign_package_symbol_map(groups[:], idx)
        used_aliases := make(map[string]bool)
        qualified, dependencies := qualify_generated_package_output(group.emitted.output, origins, &used_aliases)
        defer delete(origins)
        if caching && group.id != "kvp_shared" {
            record := &next_manifest.packages[idx]
            cached_output := group.emitted
            if link.active && idx == link.coll {
                cached_output = link.complete
                full, deps := qualify_generated_package_output(cached_output.output, origins)
                delete(full)
                record.dependencies = deps
            } else {
                for dependency in dependencies {
                    append(&record.dependencies, strings.clone(dependency))
                }
            }
            if !group.cache_hit {
                if profile != nil {
                    profile.package_link_ns += profile_elapsed_ns(phase_start)
                    phase_start = time.tick_now()
                }
                dependency_hash := package_dependency_hash(record^, interfaces, procedure_sources)
                cache_path, cache_path_ok := package_group_cache_path(
                    cache_dir,
                    group.id,
                    group.source_hash,
                    dependency_hash,
                )
                if cache_path_ok {
                    publish_cached_package_group(
                        cache_path,
                        cached_output,
                        group.features,
                    )
                }
                if cache_path != "" {
                    delete(cache_path)
                }
                if profile != nil {
                    profile.package_publish_ns += profile_elapsed_ns(phase_start)
                    phase_start = time.tick_now()
                }
            }
        }
        if link.active && idx == link.data {
            delete(qualified)
            delete(used_aliases)
            delete_string_slice(&dependencies)
            continue
        }
        // Imports inherited from other packages belong to this graph.
        // Publish the unlinked output and map first, so a different root
        // never inherits these imports or their source line offsets.
        imports: [dynamic]string
        if group.id != "kvp_shared" {
            exclude_local_imports(group.emitted.output, &used_aliases)
            for item in all_imports {
                if used_aliases[item.alias] {
                    append(&imports, strings.clone(item.line))
                }
            }
        }
        delete(used_aliases)
        generated := generated_package_import_lines(dependencies[:])
        append(&imports, ..generated[:])
        delete(generated)
        final_output := qualified
        if len(imports) > 0 {
            adjusted, added_lines := inject_imports_into_output_header(qualified, imports[:])
            delete(qualified)
            final_output = adjusted
            shift_source_map_lines(&group.emitted.source_map, added_lines)
        }
        delete_string_slice(&imports)
        delete(group.emitted.output)
        group.emitted.output = final_output

        if group.is_root {
            result.root = group.emitted
            group.emitted = {}
            delete_string_slice(&dependencies)
            continue
        }
        artifact := Generated_Package_Artifact{
            id = strings.clone(group.id),
            source_root = strings.clone(group.source_root),
            output = group.emitted.output,
            source_map = group.emitted.source_map,
            warnings = group.emitted.warnings,
            dependencies = dependencies,
        }
        group.emitted = {}
        append(&result.artifacts, artifact)
    }
    if profile != nil { profile.package_link_ns += profile_elapsed_ns(phase_start) }
    if caching {
        if profile != nil { phase_start = time.tick_now() }
        publish_package_dependency_manifest(manifest_path, next_manifest)
        if profile != nil { profile.package_publish_ns += profile_elapsed_ns(phase_start) }
    }
    return result, {}, true
}

generated_package_artifact_delete :: proc(artifact: ^Generated_Package_Artifact) {
    delete(artifact.id)
    delete(artifact.source_root)
    delete(artifact.output)
    source_map_slice_delete(artifact.source_map)
    compile_warning_slice_delete(artifact.warnings)
    delete_string_slice(&artifact.dependencies)
    artifact^ = {}
}

package_emit_result_delete :: proc(result: ^Package_Emit_Result) {
    delete(result.root.output)
    source_map_slice_delete(result.root.source_map)
    compile_warning_slice_delete(result.root.warnings)
    for &artifact in result.artifacts {
        generated_package_artifact_delete(&artifact)
    }
    delete(result.artifacts)
    result^ = {}
}
