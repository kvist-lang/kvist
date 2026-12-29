package kvist

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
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
    core_exports: [dynamic]string,
    index: Import_Index,
    loaded: Loaded_Forms,
    expanded: [dynamic]CST_Top_Form,
    start: int,
    reused, retry: bool,
    inputs: []Import_Fingerprint,
    recording: map[string]int,
    edit: ^Import_Scope,
    edit_start, changed_forms: int,
}

Import_Index :: struct {
    aliases: [dynamic]Alias_Prefix,
    first_alias, explicit_end: int,
    direct_imports, source_aliases, import_keys: [dynamic]string,
    gensyms: int,
    inputs: []Import_Fingerprint,
    scopes: [dynamic]Import_Scope,
    macro_files: []Macro_File_Dependency,
}

Import_Fingerprint :: struct {
    path: string,
    hash: u64,
}

// A package made up of ordinary procedures produces one contiguous
// expansion. Exclude procedures used during prefix expansion before
// publishing the snapshot. An edit to one can affect later packages.
Import_Scope :: struct {
    path, source_path, prefix: string,
    aliases: [dynamic]Alias_Prefix,
    before, after: int,
}

record_import_scope :: proc(state: ^Root_Imports, file: Package_File, prefix: string, aliases: []Alias_Prefix) {
    if state == nil || state.path == "" || len(state.inputs) == 0 { return }
    private := false
    for top in file.forms {
        switch decl_head_name(top.form) {
        case "package", "import", "defn":
        case "defn-": private = true
        case: return
        }
    }
    if !private { return }
    path := file.path
    if !os.is_absolute_path(path) {
        absolute, err := os.get_absolute_path(path, context.allocator)
        if err != nil { return }
        path = absolute
    }
    for input in state.inputs {
        if input.path != path { continue }
        scope := Import_Scope{
            path = input.path, source_path = strings.clone(file.path),
            prefix = strings.clone(prefix), before = -1,
        }
        for alias in aliases { append(&scope.aliases, clone_alias_prefix(alias)) }
        if state.recording == nil { state.recording = make(map[string]int) }
        state.recording[scope.source_path] = len(state.index.scopes)
        append(&state.index.scopes, scope)
        return
    }
}

// The changed package is parsed and rewritten from scratch, including its
// public procedures, so moving a private body cannot leave stale spans.
// Only unchanged imports, declarations and collection bindings can reuse
// the old scope. Macro and iterator declarations are never eligible.
prepare_import_edit :: proc(
    state: ^Root_Imports, scope: ^Import_Scope, loaded: ^Loaded_Forms,
    expanded: []CST_Top_Form, generated: ^Generated_Collections,
) -> bool {
    if scope.before < 0 || scope.after < scope.before { return false }
    previous := ""
    first, end := -1, -1
    for top, i in expanded {
        if top.source_path != scope.source_path { continue }
        if first < 0 {
            first, previous = i, top.source_file
        } else if i != end { return false }
        end = i+1
    }
    if first < 0 { return false }
    bytes, err := os.read_entire_file_from_path(scope.path, context.allocator)
    if err != nil { return false }
    old, _, ok_old := read_kvist_top_forms(previous, scope.source_path)
    forms, _, ok := read_kvist_top_forms(string(bytes), scope.source_path)
    if !ok || !ok_old || len(old) != len(forms) { return false }
    for top, i in forms {
        prior := old[i]
        head := decl_head_name(top.form)
        if head != decl_head_name(prior.form) { return false }
        switch head {
        case "package", "import":
            if top.source != prior.source || top.form.span != prior.form.span { return false }
        case "defn":
            if top.source != prior.source { return false }
        case "defn-":
            if len(top.form.items) < 2 || len(prior.form.items) < 2 ||
               !is_symbol(top.form.items[1], prior.form.items[1].text) { return false }
        case: return false
        }
    }
    files := [?]Package_File{{path = scope.source_path, source = string(bytes), forms = forms}}
    if _, valid := validate_package_files_surface_internal_call_names(files[:]); !valid { return false }
    locals := collect_local_decl_names(forms[:])
    if len(locals) != end-first { return false }
    when CORE_COLLECTIONS {
        aliases := scope.aliases[:]
        bound := len(aliases) > 0 && aliases[len(aliases)-1].alias == CORE_COLLECTION_ALIAS
        if bound { aliases = aliases[:len(aliases)-1] }
        _, needed := core_collection_referrals(forms[:], locals[:], aliases)
        if bound != needed { return false }
    }
    index := index_rewrite_locals(locals[:])
    index.forms = forms[:]
    when EXPERIMENTAL_TYPED_MACROS {
        // Replace the saved helpers too. Leaving both copies in the
        // declaration scope would depend on its shadowing order.
        keep := 0
        for top in loaded.decls {
            if top.source_path == scope.source_path { continue }
            loaded.decls[keep] = top
            keep += 1
        }
        resize(&loaded.decls, keep)
    }
    for top in forms {
        head := decl_head_name(top.form)
        if head == "package" || head == "import" { continue }
        rewritten, _, valid := rewrite_package_top_form(top, &index, nil, scope.aliases[:], scope.prefix)
        if !valid { return false }
        append(&loaded.decls, rewritten)
    }
    when CORE_COLLECTIONS {
        record_collection_scope(generated, forms[:], locals[:], scope.aliases[:], scope.prefix)
    }
    for &top in loaded.imports {
        if top.source_path == scope.source_path { top.source_file = string(bytes) }
    }
    state.edit, state.changed_forms = scope, end-first
    state.edit_start = first
    return true
}

// The dependency key excludes the entry file. Check its package, imports
// and local shadowing here. Root macros and iterators can affect expansion
// of an earlier library declaration through the whole-program lookup.
load_import_snapshot :: proc(state: ^Root_Imports, path: string, forms: []CST_Top_Form, locals: []string, generated: ^Generated_Collections) {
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
    state.index.inputs = state.inputs
    bytes, read_err := os.read_entire_file_from_path(file, context.allocator)
    if read_err != nil { return }
    index, loaded, expanded, ok := decode_import_snapshot(bytes, file)
    if !ok { return }
    when CORE_COLLECTIONS {
        // Adding an eager call can keep exactly the same dependency set,
        // for example if an explicit import already uses the library.
        _, needed := core_collection_referrals(forms, locals, index.aliases[:index.explicit_end])
        if needed != (len(index.aliases) > index.explicit_end) { return }
    }
    if len(state.inputs) != len(index.inputs) { return }
    changed := ""
    for current, i in state.inputs {
        saved := index.inputs[i]
        if current.path != saved.path { return }
        if current.hash == saved.hash { continue }
        if changed != "" { return }
        changed = current.path
    }
    if len(index.macro_files) > 0 {
        // The snapshot records the reads of the entire prefix. Editing
        // one package can remove a read or change a file chosen by a macro.
        if changed != "" || !restore_import_macro_reads(index.macro_files) { return }
    }
    if changed != "" {
        // Keep the snapshot immutable across successive edits of a helper.
        // A second changed file falls back to a full pass and replaces it.
        candidate: ^Import_Scope
        for &scope in index.scopes {
            if scope.path == changed {
                if candidate != nil { return }
                candidate = &scope
            }
        }
        if candidate == nil || !prepare_import_edit(state, candidate, &loaded, expanded[:], generated) { return }
    }
    state.index, state.loaded, state.expanded = index, loaded, expanded
    state.reused = true
    now := time.now()
    _ = os.change_times(file, now, now)
}

// An unchanged declaration can share the expanded tree on a cache hit.
// Compare the complete serialized form, including source spelling and
// spans. Matching names or generated Odin would lose macro boundaries.
same_import_form :: proc(a, b: CST_Form, depth := 0) -> bool {
    if depth > 512 || a.kind != b.kind || a.local_call != b.local_call ||
       a.pending_template_member != b.pending_template_member || a.resolved_transform_head != b.resolved_transform_head ||
       a.local_rule != b.local_rule ||
       a.span != b.span || a.text != b.text || a.source_text != b.source_text ||
       len(a.items) != len(b.items) { return false }
    for item, i in a.items {
        if !same_import_form(item, b.items[i], depth+1) { return false }
    }
    return true
}

same_import_declaration :: proc(a, b: CST_Top_Form) -> bool {
    if a.source_path != b.source_path || a.source_file != b.source_file ||
       a.source != b.source || len(a.doc_lines) != len(b.doc_lines) { return false }
    for line, i in a.doc_lines {
        if line != b.doc_lines[i] { return false }
    }
    return same_import_form(a.form, b.form)
}

// Recreate the same pre-expansion view for the entry package on a hit.
// In particular, accepting an already expanded defn as a scalar helper
// would let a warm build evaluate code that a cold build rejects.
publish_import_snapshot :: proc(state: ^Root_Imports, expanded: []CST_Top_Form) {
    if len(expanded) == 0 || len(state.loaded.decls) == 0 { return }
    start: time.Tick
    if state.profile != nil { start = time.tick_now() }
    defer if state.profile != nil {
        state.publish_ns = profile_elapsed_ns(start)
        state.profile.import_publish_ns += state.publish_ns
    }
    raw: [dynamic]CST_Top_Form
    positions: map[string]int
    order: [dynamic]int
    when EXPERIMENTAL_TYPED_MACROS {
        for top, i in expanded {
            if name, ok := decl_symbol_name(top.form); ok { positions[name] = i+1 }
        }
    }
    for top in state.loaded.decls {
        head := decl_head_name(top.form)
        if is_macro_decl_head(head) || head == "defiter" || head == "defiter-" ||
           (EXPERIMENTAL_TYPED_MACROS && is_top_level_decl_head(head)) {
            when EXPERIMENTAL_TYPED_MACROS {
                name, _ := decl_symbol_name(top.form)
                slot := positions[name]
                if slot > 0 && same_import_declaration(top, expanded[slot-1]) {
                    append(&order, slot)
                    continue
                }
                append(&order, 0)
            }
            append(&raw, top)
        }
    }
    when EXPERIMENTAL_TYPED_MACROS {
        // Plans include transitive callees. Their dependents in the
        // expanded prefix would be stale after a private body edit.
        if active_compile_helpers != nil {
            for _, plan in active_compile_helpers.plans {
                if i, ok := state.recording[plan.source.source_path]; ok {
                    state.index.scopes[i].before = -1
                }
            }
        }
    }
    bytes, err := json.marshal(state.index)
    if err != nil { return }
    writer: Cache_Writer
    reserve(&writer.data, 256 * 1024)
    cache_write_text(&writer, string(bytes))
    texts: map[string]int
    import_write_forms(&writer, state.loaded.imports[:], &texts)
    import_write_forms(&writer, raw[:], &texts)
    import_write_forms(&writer, expanded, &texts)
    when EXPERIMENTAL_TYPED_MACROS {
        cache_write_size(&writer, len(order))
        for slot in order { cache_write_size(&writer, slot) }
    }
    cache_write_packet(&writer, state.path)
}

import_write_form :: proc(w: ^Cache_Writer, form: CST_Form, depth := 0) {
    if depth > 512 { w.failed = true; return }
    // A resolved transform head and a local or deferred name are mutually
    // exclusive. Old readers treat a new tag as a miss.
    flags := byte(form.local_call) | (byte(form.pending_template_member) << 1)
    if form.resolved_transform_head { flags = 4 }
    if form.local_rule { flags = 8 }
    append(&w.data, byte(form.kind), flags, byte(form.span.source))
    cache_write_size(w, form.span.start)
    cache_write_size(w, form.span.end)
    cache_write_text(w, form.text)
    cache_write_text(w, form.source_text)
    cache_write_size(w, len(form.items))
    for child in form.items { import_write_form(w, child, depth+1) }
}

// The three lists often cite the same file, path and source fragment.
// Keep one inline copy per packet. References can only point backwards.
import_write_source :: proc(w: ^Cache_Writer, texts: ^map[string]int, value: string) {
    when EXPERIMENTAL_TYPED_MACROS {
        slot := texts^[value]
        cache_write_size(w, slot)
        if slot > 0 { return }
        texts^[value] = len(texts^) + 1
    }
    cache_write_text(w, value)
}

import_read_source :: proc(r: ^Cache_Reader, texts: ^[dynamic]string) -> (value: string, ok: bool) {
    when EXPERIMENTAL_TYPED_MACROS {
        slot := cache_read_size(r) or_return
        if slot > len(texts^) { return "", false }
        if slot > 0 { return texts^[slot-1], true }
    }
    value = cache_read_text(r) or_return
    when EXPERIMENTAL_TYPED_MACROS { append(texts, value) }
    return value, true
}

import_write_forms :: proc(w: ^Cache_Writer, forms: []CST_Top_Form, texts: ^map[string]int) {
    previous_file := ""
    cache_write_size(w, len(forms))
    for top in forms {
        import_write_source(w, texts, top.source_path)
        if top.source_file == previous_file {
            append(&w.data, 0)
        } else {
            append(&w.data, 1)
            import_write_source(w, texts, top.source_file)
            previous_file = top.source_file
        }
        import_write_source(w, texts, top.source)
        cache_write_size(w, len(top.doc_lines))
        for line in top.doc_lines { cache_write_text(w, line) }
        import_write_form(w, top.form)
    }
}

import_read_form :: proc(r: ^Cache_Reader, form: ^CST_Form, depth := 0) -> bool {
    if depth > 512 || len(r.data) < 3 || r.data[0] > byte(CST_Form_Kind.Keyword) ||
       r.data[2] > byte(Source_Kind.Eval) { return false }
    if r.data[1] > (2 if EXPERIMENTAL_HYGIENE else 1) &&
       !(EXPERIMENTAL_EXTENSIONS && r.data[1] == 4 && r.data[0] == byte(CST_Form_Kind.Symbol)) &&
       !(EXPERIMENTAL_EXTENSIONS && r.data[1] == 8 && r.data[0] == byte(CST_Form_Kind.List)) { return false }
    form.local_rule = r.data[1] == 8
    form.resolved_transform_head = r.data[1] == 4
    form.kind = CST_Form_Kind(r.data[0])
    form.local_call = r.data[1] == 1
    form.pending_template_member = r.data[1] == 2
    form.span.source = Source_Kind(r.data[2])
    r.data = r.data[3:]
    form.span.start = cache_read_size(r) or_return
    form.span.end = cache_read_size(r) or_return
    form.text = cache_read_text(r) or_return
    form.source_text = cache_read_text(r) or_return
    n := cache_read_size(r) or_return
    if n > len(r.data)/23 { return false }
    if n > 0 {
        form.items = make([dynamic]CST_Form, n, n)
        for &child in form.items {
            if !import_read_form(r, &child, depth+1) { return false }
        }
    }
    return true
}

import_read_forms :: proc(r: ^Cache_Reader, texts: ^[dynamic]string) -> (forms: [dynamic]CST_Top_Form, ok: bool) {
    n := cache_read_size(r) or_return
    if n > len(r.data)/36 { return nil, false }
    previous_file := ""
    reserve(&forms, n)
    for _ in 0..<n {
        top: CST_Top_Form
        top.source_path = import_read_source(r, texts) or_return
        if len(r.data) == 0 || r.data[0] > 1 { return nil, false }
        changed := r.data[0] == 1
        r.data = r.data[1:]
        if changed { previous_file = import_read_source(r, texts) or_return }
        top.source_file = previous_file
        top.source = import_read_source(r, texts) or_return
        lines := cache_read_size(r) or_return
        if lines > len(r.data)/4 { return nil, false }
        for _ in 0..<lines {
            line := cache_read_text(r) or_return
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
    r := cache_read_packet(bytes, path) or_return
    header := cache_read_text(&r) or_return
    if json.unmarshal(transmute([]byte)header, &index) != nil ||
       index.first_alias != 1 || index.explicit_end < index.first_alias ||
       index.explicit_end > len(index.aliases) || index.gensyms < 0 { return }
    texts: [dynamic]string
    loaded.source_aliases = index.source_aliases
    loaded.imports = import_read_forms(&r, &texts) or_return
    loaded.decls = import_read_forms(&r, &texts) or_return
    expanded = import_read_forms(&r, &texts) or_return
    when EXPERIMENTAL_TYPED_MACROS {
        // Zero consumes the next original tree. Other entries are
        // one-based references into the immutable expanded prefix.
        count := cache_read_size(&r) or_return
        if count < len(loaded.decls) || count > len(expanded)+len(loaded.decls) ||
           count != len(r.data)/4 { return }
        raw := loaded.decls
        loaded.decls = make([dynamic]CST_Top_Form, count, count)
        next := 0
        for &top in loaded.decls {
            slot := cache_read_size(&r) or_return
            if slot > len(expanded) { return }
            if slot > 0 {
                top = expanded[slot-1]
            } else {
                if next >= len(raw) { return }
                top = raw[next]
                next += 1
            }
        }
        if next != len(raw) { return }
    }
    ok = len(r.data) == 0 && len(expanded) > 0
    return
}
