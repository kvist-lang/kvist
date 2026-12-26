package kvist

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:time"

// Only the CLI supplies a key from a validated dependency manifest. All
// storage, including strings borrowed from the file, lives in the current
// compilation's temporary arena. Never retain a tree in a later compilation.
Root_Imports :: struct {
    dir, key, path: string,
    profile: ^Compile_Profile,
    publish_ns: i64,
    files: []Package_File,
    explicit: []Alias_Prefix,
    index: Import_Index,
    loaded: Loaded_Forms,
    expanded: [dynamic]CST_Top_Form,
    start: int,
    reused: bool,
}

Import_Index :: struct {
    aliases: [dynamic]Alias_Prefix,
    first_alias, explicit_end: int,
    direct_imports, source_aliases, import_keys: [dynamic]string,
    gensyms: int,
}

// The dependency key excludes the entry file. Check its package, imports
// and local shadowing here. Root macros and iterators can affect expansion
// of an earlier library declaration through the whole-program lookup.
load_import_snapshot :: proc(state: ^Root_Imports, path: string, forms: []CST_Top_Form, locals: []string) {
    if state.key == "" || state.dir == "" || program_gensym_counter == nil { return }
    hash := package_artifact_hash_text(14695981039346656037, state.key)
    hash = package_artifact_hash_text(hash, path)
    for file in state.files {
        hash = package_artifact_hash_text(hash, file.path)
        hash = package_artifact_hash_text(hash, file.package_name)
    }
    for top in forms {
        switch decl_head_name(top.form) {
        case "defmacro", "defmacro-", "defiter", "defiter-":
            return
        case "import":
            hash = package_artifact_hash_text(hash, top.source_path)
            hash = package_artifact_hash_cst(hash, top.form)
        }
    }
    for name in locals { hash = package_artifact_hash_text(hash, name) }
    file, path_err := os.join_path({state.dir, fmt.tprintf("imports-%016x.bin", hash)}, context.allocator)
    if path_err != nil { return }
    state.path = file
    bytes, read_err := os.read_entire_file_from_path(file, context.allocator)
    if read_err != nil { return }
    index, loaded, expanded, ok := decode_import_snapshot(bytes, file)
    if !ok { return }
    when EXPERIMENTAL_EXTENSIONS {
        // Adding an eager call can keep exactly the same dependency set,
        // for example if an explicit import already uses the library.
        _, needed := core_collection_referrals(forms, locals, index.aliases[:index.explicit_end])
        if needed != (len(index.aliases) > index.explicit_end) { return }
    }
    state.index, state.loaded, state.expanded = index, loaded, expanded
    state.reused = true
    now := time.now()
    _ = os.change_times(file, now, now)
}

// Defmacro and defiter declarations are consulted in their original form
// while expanding the entry package. The remaining imported declarations
// only need their expansion. Registrations are filtered after this point.
publish_import_snapshot :: proc(state: ^Root_Imports, expanded: []CST_Top_Form) {
    if len(expanded) == 0 || len(state.loaded.decls) == 0 { return }
    start: time.Tick
    if state.profile != nil { start = time.tick_now() }
    defer if state.profile != nil {
        state.publish_ns = profile_elapsed_ns(start)
        state.profile.import_publish_ns += state.publish_ns
    }
    raw: [dynamic]CST_Top_Form
    for top in state.loaded.decls {
        switch decl_head_name(top.form) {
        case "defmacro", "defmacro-", "defiter", "defiter-":
            append(&raw, top)
        }
    }
    bytes, err := json.marshal(state.index)
    if err != nil { return }
    writer: Import_Writer
    reserve(&writer.data, 256 * 1024)
    import_write_text(&writer, string(bytes))
    import_write_forms(&writer, state.loaded.imports[:])
    import_write_forms(&writer, raw[:])
    import_write_forms(&writer, expanded)
    if writer.failed { return }
    checksum := import_snapshot_checksum(writer.data[:], state.path)
    append(&writer.data, ..checksum[:])
    publish_package_cache_bytes(state.path, writer.data[:])
}

// Length-prefixed fields keep this compiler-private format independent
// of pointers and struct padding. The filename binds a snapshot to its
// expected inputs, and the compiler fingerprint isolates format changes.
import_snapshot_checksum :: proc(data: []byte, path: string) -> [8]byte {
    _, name := os.split_path(path)
    hash := package_artifact_hash_text(14695981039346656037, name)
    return transmute([8]byte)u64le(package_artifact_hash_update(hash, data))
}

Import_Writer :: struct {
    data: [dynamic]byte,
    previous_file: string,
    failed: bool,
}

import_write_size :: proc(w: ^Import_Writer, size: int) {
    if size < 0 || u64(size) > 0x7fffffff { w.failed = true; return }
    bytes := transmute([4]byte)u32le(size)
    append(&w.data, ..bytes[:])
}

import_write_text :: proc(w: ^Import_Writer, value: string) {
    import_write_size(w, len(value))
    append(&w.data, ..transmute([]byte)value)
}

import_write_form :: proc(w: ^Import_Writer, form: CST_Form, depth := 0) {
    if depth > 512 { w.failed = true; return }
    append(&w.data, byte(form.kind), byte(form.local_call), byte(form.span.source))
    import_write_size(w, form.span.start)
    import_write_size(w, form.span.end)
    import_write_text(w, form.text)
    import_write_text(w, form.source_text)
    import_write_size(w, len(form.items))
    for child in form.items { import_write_form(w, child, depth+1) }
}

import_write_forms :: proc(w: ^Import_Writer, forms: []CST_Top_Form) {
    import_write_size(w, len(forms))
    for top in forms {
        import_write_text(w, top.source_path)
        if top.source_file == w.previous_file {
            append(&w.data, 0)
        } else {
            append(&w.data, 1)
            import_write_text(w, top.source_file)
            w.previous_file = top.source_file
        }
        import_write_text(w, top.source)
        import_write_size(w, len(top.doc_lines))
        for line in top.doc_lines { import_write_text(w, line) }
        import_write_form(w, top.form)
    }
}

Import_Reader :: struct {
    data: []byte,
    previous_file: string,
}

import_read_size :: proc(r: ^Import_Reader) -> (int, bool) {
    if len(r.data) < 4 { return 0, false }
    bytes: [4]byte
    copy(bytes[:], r.data[:4])
    r.data = r.data[4:]
    n := transmute(u32le)bytes
    return int(n), n <= 0x7fffffff
}

import_read_text :: proc(r: ^Import_Reader) -> (value: string, ok: bool) {
    n := import_read_size(r) or_return
    if n > len(r.data) { return "", false }
    text := string(r.data[:n])
    r.data = r.data[n:]
    return text, true
}

import_read_form :: proc(r: ^Import_Reader, form: ^CST_Form, depth := 0) -> bool {
    if depth > 512 || len(r.data) < 3 || r.data[0] > byte(CST_Form_Kind.Keyword) ||
       r.data[1] > 1 || r.data[2] > byte(Source_Kind.Eval) { return false }
    form.kind = CST_Form_Kind(r.data[0])
    form.local_call = r.data[1] != 0
    form.span.source = Source_Kind(r.data[2])
    r.data = r.data[3:]
    form.span.start = import_read_size(r) or_return
    form.span.end = import_read_size(r) or_return
    form.text = import_read_text(r) or_return
    form.source_text = import_read_text(r) or_return
    n := import_read_size(r) or_return
    if n > len(r.data)/23 { return false }
    if n > 0 {
        form.items = make([dynamic]CST_Form, n, n)
        for &child in form.items {
            if !import_read_form(r, &child, depth+1) { return false }
        }
    }
    return true
}

import_read_forms :: proc(r: ^Import_Reader) -> (forms: [dynamic]CST_Top_Form, ok: bool) {
    n := import_read_size(r) or_return
    if n > len(r.data)/36 { return nil, false }
    reserve(&forms, n)
    for _ in 0..<n {
        top: CST_Top_Form
        top.source_path = import_read_text(r) or_return
        if len(r.data) == 0 || r.data[0] > 1 { return nil, false }
        changed := r.data[0] == 1
        r.data = r.data[1:]
        if changed { r.previous_file = import_read_text(r) or_return }
        top.source_file = r.previous_file
        top.source = import_read_text(r) or_return
        lines := import_read_size(r) or_return
        if lines > len(r.data)/4 { return nil, false }
        for _ in 0..<lines {
            line := import_read_text(r) or_return
            append(&top.doc_lines, line)
        }
        if !import_read_form(r, &top.form) { return nil, false }
        append(&forms, top)
    }
    return forms, true
}

decode_import_snapshot :: proc(bytes: []byte, path: string) -> (
    index: Import_Index, loaded: Loaded_Forms, expanded: [dynamic]CST_Top_Form, ok: bool,
) {
    if len(bytes) < 8 { return }
    r := Import_Reader{data = bytes[:len(bytes)-8]}
    checksum: [8]byte
    copy(checksum[:], bytes[len(r.data):])
    if checksum != import_snapshot_checksum(r.data, path) { return }
    header := import_read_text(&r) or_return
    if json.unmarshal(transmute([]byte)header, &index) != nil ||
       index.first_alias != 1 || index.explicit_end < index.first_alias ||
       index.explicit_end > len(index.aliases) || index.gensyms < 0 { return }
    loaded.source_aliases = index.source_aliases
    loaded.imports = import_read_forms(&r) or_return
    loaded.decls = import_read_forms(&r) or_return
    expanded = import_read_forms(&r) or_return
    ok = len(r.data) == 0 && len(expanded) > 0
    return
}
