package kvist

import "core:strings"

// A record can be copied through several results before anyone reads a
// descriptor from it. Keep the input positions relative to each procedure
// until we see its actual arguments. An indirect path identifies the root
// but does not claim that the root has the selected field.
Projection_Source :: struct {
    ty: string,
    inputs: u64,
    empty, indirect: bool,
    view: bool, // At least one exit crosses a declared view boundary.
}

Projection_Query :: struct {
    // With an enclosing scope, prove identity rather than an indirect
    // borrow. Only input bindings visible before this expression qualify.
    scope: ^Proc_Decl,
    root: string,
    external: bool,
    results: map[Result_Dependency_Key]Projection_Source,
    reads: map[^Proc_Decl]bool,
}

Projection_Paths :: struct {
    query: ^Projection_Query,
    source: Projection_Source,
    checking_reads: bool,
}

projection_exit :: proc(frame: Result_Path_Frame, form: CST_Form, ty: string, index, count: int) -> bool {
    paths := frame.proof.projection
    part := projection_source(frame, form, index, count, paths.query)
    if part.ty == "" { return false }
    if paths.query.external {
        if part.ty != ty || part.empty || part.indirect || part.inputs == 0 { return false }
        paths.source.view = paths.source.view || part.view
    } else if paths.query.scope != nil {
        if part.empty || part.indirect || part.inputs == 0 { return false }
        if !callback_type_texts_equivalent(frame.proof.e, extension_type_name(part.ty), extension_type_name(ty)) { return false }
    } else if resolved_zero_type_text(frame.proof.e, part.ty) != resolved_zero_type_text(frame.proof.e, ty) { return false }
    paths.source.ty = ty
    paths.source.inputs |= part.inputs
    paths.source.empty = paths.source.empty || part.empty
    paths.source.indirect = paths.source.indirect || part.indirect
    return true
}

projection_result :: proc(e: ^Emitter, fn: ^Proc_Decl, index: int, query: ^Projection_Query, depth: int) -> Projection_Source {
    if depth > 64 || len(fn.params) > 64 || index >= result_dependency_count(fn) { return {} }
    if fn.returns.kind == .Named && fn.returns.named[index].ownership != .Default { return {} }
    if fn.returns.kind == .Single && fn.returns.single_ownership != .Default { return {} }
    key := Result_Dependency_Key{decl = fn, result_index = index}
    if prior, ok := query.results[key]; ok { return prior }
    query.results[key] = {} // A recursive call supplies no independent evidence.
    if query.external {
        record_view_dependency(e, fn.name)
        ty := result_dependency_type(fn, index)
        if ty not_in e.external_views { return {} }
        for p in fn.params { if p.ownership == .Owned || p.has_default { return {} } }
        effect := fn.external_lifetime
        if effect.result == index+1 {
            query.results[key] = {ty = ty, inputs = u64(1) << uint(effect.source-1), view = true}
            return query.results[key]
        }
        if effect.source != 0 || !external_forwarding_body(e, fn.body[:]) { return {} }
    }
    paths := Projection_Paths{query = query}
    proof := Result_Path_Proof{e = e, projection = &paths}
    frame := Result_Path_Frame{proof = &proof, key = key, depth = depth}
    if !result_path_body(frame, fn.body[:], true) { return {} }
    query.results[key] = paths.source
    return paths.source
}

// Follow only declared fields and explicit dereferences. Do not conflate
// borrowing an element's contents with returning a particular field of the
// enclosing handle.
projection_path :: proc(e: ^Emitter, ty, suffix: string) -> string {
    current := ty
    rest := suffix
    for rest != "" {
        current = resolved_zero_type_text(e, current)
        if rest[0] == '^' {
            if !strings.has_prefix(current, "^") { return "" }
            current = current[1:]
            rest = rest[1:]
            continue
        }
        if rest[0] != '.' { return "" }
        end := 1
        for end < len(rest) && rest[end] != '.' && rest[end] != '^' { end += 1 }
        record, found := find_struct_decl(e, current)
        if !found { return "" }
        field, known := find_struct_field(record, rest[1:end])
        if !known || field.owns_string || field.owns_dynamic_array { return "" }
        current = field.ty
        rest = rest[end:]
    }
    return current
}

// A cursor can move to a child of the same type. Both alternatives of
// every update, including the loop back edge, must stay under that cursor.
projection_step :: proc(e: ^Emitter, form: CST_Form, name, ty: string) -> bool {
    if decl_head_name(form) == "if" && len(form.items) == 4 {
        return projection_step(e, form.items[2], name, ty) && projection_step(e, form.items[3], name, ty)
    }
    if form.kind != .Symbol || !strings.has_prefix(ty, "^") { return false }
    path := map_value_path(form.text)
    defer delete(path)
    return strings.has_prefix(path, name) && strings.has_prefix(path[len(name):], "^.") &&
           projection_path(e, ty, path[len(name):]) == ty
}

projection_stable :: proc(e: ^Emitter, forms: []CST_Form, name, ty: string) -> bool {
    for form in forms {
        if decl_head_name(form) == "set!" && len(form.items) == 3 && result_symbol_maps_to_name(form.items[1], name) {
            if !projection_step(e, form.items[2], name, ty) { return false }
        }
        if !projection_stable(e, form.items[:], name, ty) { return false }
    }
    return true
}

projection_source :: proc(frame: Result_Path_Frame, form: CST_Form, index, count: int, query: ^Projection_Query) -> Projection_Source {
    if frame.depth > 64 { return {} }
    e := frame.proof.e
    next := frame
    next.depth += 1
    if count == 1 && form.kind == .Symbol {
        path := map_value_path(form.text)
        defer delete(path)
        end := 0
        for end < len(path) && path[end] != '^' && path[end] != '.' { end += 1 }
        name := path[:end]
        fn := frame.key.decl
        src: Projection_Source
        if local, found := result_path_lookup(frame, name); found {
            if local.cleanup { return {} }
            next.locals = frame.locals[:local.scope]
            src = projection_source(next, local.value, local.index, local.count, query)
        } else if fn == query.scope {
            local := lookup_local_binding(e, name)
            if local == nil || (query.root != "" && query.root != name) { return {} }
            query.root = local.name
            src = {ty = local.ty, inputs = 1}
        } else {
            for p, i in fn.params {
                if p.name == name && projection_borrowable(query, p) && i < 64 {
                    src = {ty = p.ty, inputs = u64(1) << uint(i)}
                    break
                }
            }
        }
        if src.ty == "" || !projection_stable(e, fn.body[:], name, src.ty) { return {} }
        if end < len(path) {
            if src.empty { return {} }
            src.ty = projection_path(e, src.ty, path[end:])
            src.indirect = true
        }
        return src
    }
    head, ok := form_head_symbol_text(form)
    if !ok || form.items[0].local_call { return {} }
    if count == 1 && head == "if" && len(form.items) == 4 {
        left := projection_source(next, form.items[2], 0, 1, query)
        right := projection_source(next, form.items[3], 0, 1, query)
        if left.ty == "" || left.ty != right.ty { return {} }
        return {ty = left.ty, inputs = left.inputs | right.inputs,
                empty = left.empty || right.empty, indirect = left.indirect || right.indirect,
                view = left.view || right.view}
    }
    if count == 1 && head == "__kvist_index" && len(form.items) == 3 {
        src := projection_source(next, form.items[1], 0, 1, query)
        elem, array := collection_element_type(src.ty)
        if !array || src.empty { return {} }
        return {ty = elem, inputs = src.inputs, indirect = true}
    }
    name := map_name(head)
    defer delete(name)
    if result_path_shadowed(frame, name) { return {} }
    if query.external {
        source := external_projection_call(e, form, index, count, query, next.depth)
        inputs := source.inputs
        source.inputs = 0
        for arg, i in form.items[1:] {
            if inputs & (u64(1) << uint(i)) == 0 { continue }
            actual := projection_source(next, arg, 0, 1, query)
            if actual.ty == "" || actual.indirect || actual.empty { return {} }
            source.inputs |= actual.inputs
            source.view = source.view || actual.view
        }
        return source
    }
    if fn, found := find_proc_decl(e, name); found {
        if result_dependency_count(fn) != count { return {} }
        origin := projection_result(e, fn, index, query, next.depth)
        if origin.ty == "" { return {} }
        positions, fallback := direct_call_arguments(e, fn, form.items[1:])
        defer delete(fallback)
        if len(positions) != len(fn.params) { return {} }
        src := origin
        src.inputs = 0
        for slot, i in positions {
            if origin.inputs & (u64(1) << uint(i)) == 0 { continue }
            if slot <= 0 || slot >= len(form.items) { return {} }
            actual := projection_source(next, form.items[slot], 0, 1, query)
            if actual.ty == "" || actual.empty { return {} }
            if query.scope != nil {
                // An identity result has exactly the type of its actual
                // argument, including a substituted generic parameter.
                if actual.indirect { return {} }
                src.ty = actual.ty
            } else if actual.ty != fn.params[i].ty { return {} }
            src.inputs |= actual.inputs
            src.indirect = src.indirect || actual.indirect
        }
        return src
    }
    if count != 1 { return {} }
    if head == "zero" && len(form.items) == 2 {
        ty, _, parsed := parse_type_text(form.items[1])
        defer delete(ty)
        if !parsed { return {} }
        record, known := find_struct_decl(e, ty)
        if !known || !projection_plain_record(record) { return {} }
        return {ty = record.name, empty = true}
    }
    if record, known := find_struct_decl(e, name); known && len(form.items) == 1 && projection_plain_record(record) {
        return {ty = record.name, empty = true}
    }
    if len(form.items) == 2 {
        dst := resolved_zero_type_text(e, name)
        if dst != "rawptr" && !strings.has_prefix(dst, "^") { return {} }
        src := projection_source(next, form.items[1], 0, 1, query)
        from := resolved_zero_type_text(e, src.ty)
        // Unwrap an opaque input handle. Never erase a known pointer
        // type and then use that erasure to justify a different layout.
        if src.empty || (from != "rawptr" && from != dst) { return {} }
        // Resolved aliases refer to the declaration. A literal cast
        // instead needs the original CST spelling after name is freed.
        if dst == name {
            if name != head { return {} }
            dst = head
        }
        return {ty = dst, inputs = src.inputs, indirect = true}
    }
    return {}
}

projected_text_source :: proc(frame: Result_Path_Frame, value: CST_Form, field: string, root_only := false) -> bool {
    e := frame.proof.e
    query: Projection_Query
    defer delete(query.results)
    defer delete(query.reads)
    if !projection_readonly(e, frame.key.decl, &query, 0) { return false }
    receiver := value
    member := field
    if !root_only && member == "" {
        dot := strings.last_index_byte(value.text, '.')
        if dot <= 0 { return false }
        receiver.text = value.text[:dot]
        member = value.text[dot+1:]
    }
    src := projection_source(frame, receiver, 0, 1, &query)
    if src.ty == "" { return false }
    projection := ""
    if root_only {
        if src.empty { return false }
        src.indirect = true
    } else {
        record, known := find_struct_decl(e, src.ty)
        if !known { return false }
        mapped := map_value_path(member, true)
        defer delete(mapped)
        selected, found := find_struct_field(record, mapped)
        if !found || selected.ty != "string" || selected.owns_string { return false }
        if !src.indirect { projection = selected.name }
    }
    origin := &frame.proof.named.origin
    origin.indirect = origin.indirect || src.indirect
    if origin.inputs == 0 { origin.field = projection }
    else if origin.field != projection { origin.field = "" }
    origin.inputs |= src.inputs
    origin.empty = origin.empty || src.empty
    return true
}

// A generic identity can transfer an owned instantiation. In the
// identity-only query the concrete actual must be a handle or plain
// wrapper, and the whole procedure still has to be read-only.
projection_borrowable :: proc(query: ^Projection_Query, p: Param) -> bool {
    return p.ownership != .Owned || (query.scope != nil && strings.has_prefix(p.ty, "$"))
}

// A syntactically unchanged descriptor is insufficient if an alias can
// overwrite or release its storage. Check all helpers, including predicates
// and sibling results. A local reassignment is checked separately when
// that binding contributes to the returned descriptor.
projection_readonly :: proc(e: ^Emitter, fn: ^Proc_Decl, query: ^Projection_Query, depth: int) -> bool {
    if depth > 64 || len(fn.body) == 0 { return false }
    if prior, cached := query.reads[fn]; cached { return prior }
    query.reads[fn] = false
    if fn != query.scope { record_view_dependency(e, fn.name) }
    for param in fn.params { if !projection_borrowable(query, param) || param.has_default { return false } }
    paths := Projection_Paths{query = query, checking_reads = true}
    proof := Result_Path_Proof{e = e, projection = &paths}
    frame := Result_Path_Frame{proof = &proof, key = {decl = fn}, depth = depth}
    if !result_path_body(frame, fn.body[:], false) { return false }
    query.reads[fn] = true
    return true
}

projection_plain_record :: proc(record: ^Struct_Decl) -> bool {
    for field in record.fields {
        if field.has_default || field.owns_string || field.owns_dynamic_array { return false }
    }
    return true
}

// The shared visitor supplies lexical scope, including the initializer
// order of let bindings. Check effects even in non-returning branches.
projection_read :: proc(frame: Result_Path_Frame, form: CST_Form) -> bool {
    if form.kind == .Symbol && strings.has_prefix(form.text, "&") { return false }
    if len(form.items) == 0 { return true }
    head, call := form_head_symbol_text(form)
    if !call || form.items[0].local_call { return false }
    args := form.items[1:]
    next := frame
    next.depth += 1
    e := frame.proof.e
    switch head {
    case "set!":
        if len(args) != 2 || args[0].kind != .Symbol { return false }
        name := map_name(args[0].text)
        defer delete(name)
        if _, local := result_path_lookup(frame, name); !local { return false }
    case "if", "when", "while", "do", "block", "return", "and", "or", "not",
         "=", "!=", "<", "<=", ">", ">=", "+", "-", "*", "/", "__kvist_index", "__kvist_slice", "odin-slice", "zero":
    case:
        name := map_name(head)
        defer delete(name)
        if result_path_shadowed(frame, name) { return false }
        if frame.key.decl == frame.proof.projection.query.scope && lookup_local_binding(e, name) != nil { return false }
        if called, found := find_proc_decl(e, name); found {
            if !projection_readonly(e, called, frame.proof.projection.query, next.depth) { return false }
        } else if record, known := find_struct_decl(e, name); known {
            if !projection_plain_record(record) { return false }
        } else {
            ty := resolved_zero_type_text(e, name)
            if !type_text_is_plain_value_scalar(ty) && ty != "rawptr" && !strings.has_prefix(ty, "^") &&
               !native_result_is_measurement(e, form) { return false }
        }
    }
    return result_path_body(next, args, false)
}
