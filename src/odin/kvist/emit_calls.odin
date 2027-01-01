package kvist

import "core:fmt"
import tokenizer "core:odin/tokenizer"
import "core:os"
import "core:strings"
import "core:time"

Keyword_Args_Call_Mode :: enum {
    Positional,
    Named,
    Ambiguous,
}

Keyword_Args_Call_Resolution :: struct {
    mode:  Keyword_Args_Call_Mode,
    split: int,
}

keyword_arg_tail_is_syntax :: proc(args: []CST_Form, start: int) -> bool {
    if start < 0 || start >= len(args) || (len(args)-start)%2 != 0 {
        return false
    }
    for i := start; i < len(args); i += 2 {
        if args[i].kind != .Keyword || len(args[i].text) <= 1 {
            return false
        }
    }
    return true
}

first_keyword_arg_tail_start :: proc(args: []CST_Form) -> int {
    for start in 0..<len(args) {
        if keyword_arg_tail_is_syntax(args, start) {
            return start
        }
    }
    return -1
}

form_obviously_matches_expected_type :: proc(e: ^Emitter, form: CST_Form, expected_type: string) -> bool {
    if strings.contains(expected_type, "$") || type_text_is_managed_value(e, expected_type) {
        return true
    }
    #partial switch form.kind {
    case .String, .Regex:
        return expected_type == "string"
    case .Bool:
        return expected_type == "bool"
    case .Keyword:
        return expected_type == "keyword"
    case .Number:
        return is_numeric_scalar_type(expected_type)
    case .Brace:
        return type_text_is_map(expected_type)
    case .Vector:
        if _, ok_collection := collection_element_type(expected_type); ok_collection {
            return !type_text_is_map(expected_type)
        }
        return false
    case .Set:
        _, ok_set := set_element_type(expected_type)
        return ok_set
    case:
        return true
    }
}

proc_positional_call_is_viable :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form) -> bool {
    if !proc_accepts_positional_arg_count(proc_decl, len(args)) {
        return false
    }
    for arg, idx in args {
        if idx >= len(proc_decl.params) || !form_obviously_matches_expected_type(e, arg, proc_decl.params[idx].ty) {
            return false
        }
    }
    return true
}

proc_named_call_is_viable :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, positional_args, named_args: []CST_Form) -> bool {
    if len(positional_args) > len(proc_decl.params) || len(named_args) == 0 || len(named_args)%2 != 0 {
        return false
    }
    provided := make([]bool, len(proc_decl.params))
    defer delete(provided)
    for idx in 0..<len(positional_args) {
        if !form_obviously_matches_expected_type(e, positional_args[idx], proc_decl.params[idx].ty) {
            return false
        }
        provided[idx] = true
    }
    for i := 0; i < len(named_args); i += 2 {
        field_name, ok_key := brace_key_name(named_args[i])
        defer delete(field_name)
        if !ok_key {
            return false
        }
        param_idx := -1
        for param, idx in proc_decl.params {
            if param.name == field_name {
                param_idx = idx
                break
            }
        }
        if param_idx < 0 || provided[param_idx] ||
           !form_obviously_matches_expected_type(e, named_args[i+1], proc_decl.params[param_idx].ty) {
            return false
        }
        provided[param_idx] = true
    }
    for param, idx in proc_decl.params {
        if !provided[idx] && !param.has_default {
            return false
        }
    }
    return true
}

keyword_args_call_resolution :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form) -> Keyword_Args_Call_Resolution {
    switch direct_return_argument_slot(e, proc_decl, args) {
    case 1: return {mode = .Positional, split = -1}
    case 2: return {mode = .Named, split = 0}
    }
    first := first_keyword_arg_tail_start(args)
    if first < 0 { return {mode = .Positional, split = -1} }
    positional_ok := proc_positional_call_is_viable(e, proc_decl, args)
    viable_split := -1
    viable_count := 0
    diagnostic_split := -1

    // Every suffix obtained by removing whole label/value pairs is a
    // syntactic candidate. Only the declaration can select a split.
    for start := first; start < len(args); start += 2 {
        first_name, ok_first := brace_key_name(args[start])
        defer delete(first_name)
        if ok_first {
            if _, ok_param := find_proc_param(proc_decl, first_name); ok_param && diagnostic_split < 0 {
                diagnostic_split = start
            }
        }
        if proc_named_call_is_viable(e, proc_decl, args[:start], args[start:]) {
            viable_split = start
            viable_count += 1
        }
    }

    if viable_count > 1 || (viable_count == 1 && positional_ok) {
        return Keyword_Args_Call_Resolution{mode = .Ambiguous, split = viable_split}
    }
    if viable_count == 1 {
        return Keyword_Args_Call_Resolution{mode = .Named, split = viable_split}
    }
    if positional_ok {
        return Keyword_Args_Call_Resolution{mode = .Positional, split = -1}
    }
    if diagnostic_split >= 0 {
        return Keyword_Args_Call_Resolution{mode = .Named, split = diagnostic_split}
    }
    return Keyword_Args_Call_Resolution{mode = .Positional, split = -1}
}

ambiguous_keyword_args_call_error :: proc(span: Span) -> Compile_Error {
    return Compile_Error{
        message = "keyword arguments are ambiguous with positional keyword values; use (keyword :name) to make a positional keyword value explicit",
        span = span,
    }
}

type_text_needs_conversion_parens :: proc(text: string) -> bool {
    trimmed := strings.trim_space(text)
    if trimmed == "" {
        return false
    }
    for ch in trimmed {
        if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
           (ch >= '0' && ch <= '9') || ch == '_' || ch == '.' {
            continue
        }
        return true
    }
    return false
}

emit_type_conversion_text :: proc(type_text, value_text: string) -> string {
    if type_text_needs_conversion_parens(type_text) {
        return fmt.tprintf("(%s)(%s)", type_text, value_text)
    }
    return fmt.tprintf("%s(%s)", type_text, value_text)
}

symbol_head_needs_type_conversion_parens :: proc(head: string) -> bool {
    type_text := normalize_surface_type_symbol(head)
    return type_text_needs_conversion_parens(type_text)
}

qualify_imported_odin_field_type :: proc(alias, type_text: string) -> string {
    return qualify_imported_odin_type(alias, type_text)
}

delete_struct_field_slice :: proc(fields: ^[dynamic]Struct_Field) {
    for field in fields^ {
        delete(field.name)
        delete(field.source_name)
        delete(field.ty)
        if field.has_default {
            value := field.default_value
            delete_cst_form(&value)
        }
    }
    delete(fields^)
}

clone_struct_field_slice :: proc(fields: []Struct_Field) -> (cloned: [dynamic]Struct_Field) {
    for field in fields {
        item := field
        item.name = strings.clone(field.name)
        item.source_name = strings.clone(field.source_name)
        item.ty = strings.clone(field.ty)
        if field.has_default {
            item.default_value = clone_cst_form(field.default_value)
        }
        append(&cloned, item)
    }
    return cloned
}

split_top_level_commas :: proc(text: string) -> (parts: [dynamic]string) {
    start := 0
    depth := 0
    for ch, idx in text {
        switch ch {
        case '(', '[', '{':
            depth += 1
        case ')', ']', '}':
            if depth > 0 {
                depth -= 1
            }
        case ',':
            if depth == 0 {
                append(&parts, strings.trim_space(text[start:idx]))
                start = idx + 1
            }
        }
    }
    append(&parts, strings.trim_space(text[start:]))
    return parts
}

top_level_colon_index :: proc(text: string) -> int {
    depth := 0
    for ch, idx in text {
        switch ch {
        case '(', '[', '{':
            depth += 1
        case ')', ']', '}':
            if depth > 0 {
                depth -= 1
            }
        case ':':
            if depth == 0 {
                return idx
            }
        }
    }
    return -1
}

strip_odin_line_comment :: proc(text: string) -> string {
    out := text
    idx := strings.index(text, "//")
    if idx >= 0 {
        out = text[:idx]
    }
    return strings.trim_space(out)
}

odin_decl_rhs_from_line :: proc(line, type_name: string) -> (string, bool) {
    trimmed := strip_odin_line_comment(line)
    decl_idx := strings.index(trimmed, "::")
    if decl_idx <= 0 {
        return "", false
    }
    name := strings.trim_space(trimmed[:decl_idx])
    if name != type_name {
        return "", false
    }
    return strings.trim_space(trimmed[decl_idx+2:]), true
}

append_imported_field :: proc(fields: ^[dynamic]Struct_Field, alias, name, ty: string) {
    mapped := map_name(strings.trim_space(name), field = true)
    defer delete(mapped)
    append(fields, Struct_Field{
        name        = strings.clone(mapped),
        source_name = strings.clone(mapped),
        ty          = qualify_imported_odin_field_type(alias, ty),
    })
}

// Read a struct body up to its matching brace. A field tag is a string
// following the type. Its contents can include commas, braces and comment
// markers, none of which separate fields. Keep strings embedded in types
// such as a procedure's calling convention.
odin_struct_fields_from_body :: proc(alias, body: string) -> (fields: [dynamic]Struct_Field) {
    scanner: tokenizer.Tokenizer
    tokenizer.init(&scanner, body, "", nil)
    names: [dynamic]string
    defer delete(names)
    depth := 0
    in_type := false
    start, end := -1, -1
    for {
        token := tokenizer.scan(&scanner)
        if token.kind == .Comment { continue }
        done := token.kind == .EOF || (depth == 0 && token.kind == .Close_Brace)
        if done || (depth == 0 && (token.kind == .Comma || token.kind == .Semicolon)) {
            // A comma before the colon groups names with the same type.
            if in_type {
                if start >= 0 && end > start {
                    for name in names { append_imported_field(&fields, alias, name, body[start:end]) }
                }
                clear(&names)
                in_type = false
                start, end = -1, -1
            }
            if done { break }
            continue
        }
        if depth == 0 && !in_type {
            if token.kind == .Ident { append(&names, token.text) }
            if token.kind == .Colon { in_type = true }
        } else if in_type {
            if start < 0 { start = token.pos.offset }
            if depth > 0 || token.kind != .String {
                end = token.pos.offset + len(token.text)
            }
        }
        #partial switch token.kind {
        case .Open_Paren, .Open_Bracket, .Open_Brace: depth += 1
        case .Close_Paren, .Close_Bracket, .Close_Brace:
            if depth > 0 { depth -= 1 }
        }
    }
    return fields
}

odin_vector_alias_fields :: proc(alias, rhs: string) -> (fields: [dynamic]Struct_Field, ok: bool) {
    text := strings.trim_space(rhs)
    if strings.has_prefix(text, "distinct ") {
        text = strings.trim_space(text[len("distinct "):])
    }
    if len(text) < 4 || text[0] != '[' {
        return fields, false
    }
    close_idx := strings.index(text, "]")
    if close_idx < 0 {
        return fields, false
    }
    count_text := strings.trim_space(text[1:close_idx])
    count := 0
    switch count_text {
    case "2":
        count = 2
    case "3":
        count = 3
    case "4":
        count = 4
    case:
        return fields, false
    }
    elem_ty := strings.trim_space(text[close_idx+1:])
    names := []string{"x", "y", "z", "w"}
    for idx in 0..<count {
        append_imported_field(&fields, alias, names[idx], elem_ty)
    }
    if count == 4 {
        color_names := []string{"r", "g", "b", "a"}
        for idx in 0..<count {
            append_imported_field(&fields, alias, color_names[idx], elem_ty)
        }
    }
    return fields, true
}

// A bare name such as Reader :: Stream can point at another declaration
// in this package. Follow only simple aliases, retaining the spelling the
// caller used. Struct and vector constructors need the same resolution.
odin_import_type_fields_from_dir :: proc(alias, dir, type_name: string) -> (fields: [dynamic]Struct_Field, vector, ok: bool) {
    entries, err := os.read_directory_by_path(dir, -1, context.allocator)
    if err != nil { return }
    defer os.file_info_slice_delete(entries, context.allocator)

    targets: [dynamic]string
    defer delete_string_slice(&targets)
    name := type_name
    lookup: for {
        for entry in entries {
            if entry.type != .Regular || !strings.has_suffix(entry.name, ".odin") { continue }
            path, join_err := os.join_path({dir, entry.name}, context.allocator)
            if join_err != nil { continue }
            data, read_err := os.read_entire_file_from_path(path, context.allocator)
            delete(path)
            if read_err != nil { continue }
            defer delete(data)
            source := string(data)
            for len(source) > 0 {
                rest := source
                line, _ := strings.split_lines_iterator(&source)
                rhs, found := odin_decl_rhs_from_line(line, name)
                if !found { continue }
                if components, is_vector := odin_vector_alias_fields(alias, rhs); is_vector {
                    return components, true, true
                }
                if strings.has_prefix(rhs, "struct") && strings.contains(rhs, "{") {
                    start := strings.index_byte(line, '{') + 1
                    return odin_struct_fields_from_body(alias, rest[start:]), false, true
                }
                if !is_plain_identifier_text(rhs) || rhs == type_name { break }
                for seen in targets {
                    if seen == rhs { return }
                }
                name = strings.clone(rhs)
                append(&targets, name)
                continue lookup
            }
        }
        return
    }
}

odin_import_enum_exists_from_dir :: proc(dir, type_name: string) -> bool {
    if !os.exists(dir) {
        return false
    }
    entries, err := os.read_directory_by_path(dir, -1, context.allocator)
    if err != nil {
        return false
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
        source := string(data)
        lines := strings.split_lines(source, context.allocator)

        for line in lines {
            rhs, ok_decl := odin_decl_rhs_from_line(line, type_name)
            if !ok_decl {
                continue
            }
            if strings.has_prefix(rhs, "enum") {
                delete(lines)
                delete(data)
                return true
            }
            break
        }
        delete(lines)
        delete(data)
    }
    return false
}

odin_proc_param_types_from_text :: proc(params_text: string) -> (types: [dynamic]string) {
    parts := split_top_level_commas(params_text)
    defer delete(parts)
    pending_names := 0
    for part in parts {
        if part == "" {
            continue
        }
        colon := top_level_colon_index(part)
        if colon < 0 {
            pending_names += 1
            continue
        }
        type_text := strings.trim_space(part[colon+1:])
        count := pending_names + 1
        for _ in 0..<count {
            append(&types, strings.clone(type_text))
        }
        pending_names = 0
    }
    return types
}

// Borrow the declaration and parameter text from this line. The index
// copies only first matches before releasing the file.
odin_proc_signature_from_line :: proc(line: string) -> (string, string, bool) {
    decl_idx := strings.index(line, "::")
    if decl_idx <= 0 {
        return "", "", false
    }
    after_decl := strings.trim_left(line[decl_idx+2:], " \t")
    if !strings.has_prefix(after_decl, "proc") {
        return "", "", false
    }
    name := strings.trim_space(line[:decl_idx])
    if name == "" { return "", "", false }
    after := strings.trim_left(after_decl[len("proc"):], " \t")
    if strings.has_prefix(after, "{") { return "", "", false }
    open := strings.index(after, "(")
    if open < 0 {
        return "", "", false
    }
    start := open + 1
    depth := 1
    for ch, idx in after[start:] {
        switch ch {
        case '(':
            depth += 1
        case ')':
            depth -= 1
            if depth == 0 {
                return name, after[start:start+idx], true
            }
        }
    }
    return "", "", false
}

// A directory is consumed in its original enumeration order, one file
// at a time. Signatures are independent of the caller's import alias.
// Qualification and generic substitution happen after the lookup.
Odin_Proc_Directory :: struct {
    entries: []os.File_Info,
    next: int,
    params: map[string]string,
    forwards: map[string][dynamic]string,
}

// Some Odin packages expose a procedure group or an alias in place of a
// single declaration. Record only simple package-local names. In particular,
// a conditional member must still agree with every other possible member.
odin_index_proc_forward :: proc(index: ^Odin_Proc_Directory, line, rest: string) {
    if len(line) == 0 || line[0] == ' ' || line[0] == '\t' { return }
    sep := strings.index(line, "::")
    if sep <= 0 { return }
    name := strings.trim_space(line[:sep])
    if !is_plain_identifier_text(name) { return }
    if _, seen := index.forwards[name]; seen { return }
    rhs := strings.trim_space(line[sep+2:])
    members: [dynamic]string
    defer delete_string_slice(&members)
    if strings.has_prefix(rhs, "proc{") || strings.has_prefix(rhs, "proc {") {
        body := rhs[strings.index_byte(rhs, '{')+1:]
        if end := strings.index_byte(body, '}'); end >= 0 {
            body = body[:end]
        } else {
            end := strings.index_byte(rest, '}')
            if end < 0 { return }
            body = fmt.tprintf("%s\n%s", body, rest[:end])
        }
        if strings.contains(body, "//") || strings.contains(body, "/*") ||
           strings.contains(body, "{") { return }
        for part in strings.split_iterator(&body, ",") {
            member := strings.trim_space(part)
            if member == "" { continue }
            if guard := strings.index(member, " where "); guard >= 0 {
                if strings.contains(member[guard:], "\n") { return }
                member = strings.trim_space(member[:guard])
            }
            if !is_plain_identifier_text(member) { return }
            append(&members, strings.clone(member))
        }
    } else if is_plain_identifier_text(rhs) {
        append(&members, strings.clone(rhs))
    }
    if len(members) == 0 { return }
    if index.forwards == nil { index.forwards = make(map[string][dynamic]string) }
    index.forwards[strings.clone(name)] = members
    members = nil
}

// Resolve aliases only after the directory scan. Cycles, unknown members
// and differing signatures leave contextual typing to Odin. Do not choose
// an overload based on declaration order or the host's optimization mode.
odin_forwarded_proc_params :: proc(
    index: ^Odin_Proc_Directory, name: string,
) -> (types: [dynamic]string, ok: bool) {
    common: [dynamic]string
    defer delete_string_slice(&common)
    current := name
    for _ in 0..<len(index.forwards) {
        members := index.forwards[current]
        if len(members) == 0 { return }
        if len(members) == 1 {
            current = members[0]
            if _, direct := index.params[current]; !direct { continue }
        }
        for member, i in members {
            params, found := index.params[member]
            if !found { return }
            candidate := odin_proc_param_types_from_text(params)
            if i == 0 {
                common = candidate
                continue
            }
            defer delete_string_slice(&candidate)
            if len(candidate) != len(common) { return }
            for ty, j in candidate {
                if ty != common[j] { return }
            }
        }
        types, common = common, nil
        ok = true
        return
    }
    return
}

odin_proc_directory_delete :: proc(index: ^Odin_Proc_Directory) {
    os.file_info_slice_delete(index.entries, context.allocator)
    for name, params in index.params {
        delete(name)
        delete(params)
    }
    delete(index.params)
    for name, members in index.forwards {
        delete(name)
        owned := members
        delete_string_slice(&owned)
    }
    delete(index.forwards)
}

odin_import_proc_param_types_from_dir :: proc(
    dir, proc_name: string, cache: ^Emitter_Import_Cache = nil,
) -> (param_types: [dynamic]string, ok: bool) {
    local: Odin_Proc_Directory
    defer if cache == nil { odin_proc_directory_delete(&local) }
    index: ^Odin_Proc_Directory
    if cache != nil { index = &cache.proc_dirs[dir] }
    if index == nil {
        entries, err := os.read_directory_by_path(dir, -1, context.allocator)
        if err != nil { return nil, false }
        local.entries = entries
        index = &local
        local.params = make(map[string]string)
        if cache != nil {
            if cache.proc_dirs == nil { cache.proc_dirs = make(map[string]Odin_Proc_Directory) }
            cache.proc_dirs[strings.clone(dir)] = local
            index = &cache.proc_dirs[dir]
        }
    }
    for {
        if params, found := index.params[proc_name]; found {
            return odin_proc_param_types_from_text(params), true
        }
        if index.next >= len(index.entries) {
            return odin_forwarded_proc_params(index, proc_name)
        }
        entry := index.entries[index.next]
        index.next += 1
        if entry.type != .Regular || !strings.has_suffix(entry.name, ".odin") { continue }
        path, join_err := os.join_path({dir, entry.name}, context.allocator)
        if join_err != nil { continue }
        data, read_err := os.read_entire_file_from_path(path, context.allocator)
        delete(path)
        if read_err != nil { continue }
        defer delete(data)
        source := string(data)
        for line in strings.split_lines_iterator(&source) {
            name, params, valid := odin_proc_signature_from_line(line)
            if !valid {
                odin_index_proc_forward(index, line, source)
                continue
            }
            if _, seen := index.params[name]; seen { continue }
            index.params[strings.clone(name)] = strings.clone(params)
        }
    }
}

// The import cache holds the generic signature. Bind a callback's types
// separately at each call, using the other arguments with known types.
imported_odin_arg_type_at_call :: proc(
    e: ^Emitter, params: []string, arg_idx: int, args: []CST_Form,
) -> string {
    ty := params[arg_idx]
    if !type_text_is_proc(ty) || !strings.contains(ty, "$") {
        return strings.clone(ty)
    }
    candidates := generic_type_params_in_text(ty)
    defer delete(candidates)
    names, types: [dynamic]string
    defer delete(names)
    defer delete(types)
    for param, i in params {
        if i >= len(args) || type_text_is_proc(param) || !strings.contains(param, "$") {
            continue
        }
        actual, known := obvious_form_type(e, args[i])
        if !known {
            continue
        }
        // In $T/[]$E both T (the slice) and E (its element) can be used.
        pattern := param
        if slash := strings.index(param, "/"); slash > 0 && strings.has_prefix(param, "$") {
            if !bind_generic_candidate(&names, &types, candidates[:], param[:slash], actual) {
                return strings.clone(ty)
            }
            pattern = param[slash+1:]
        }
        if !bind_generic_candidates_from_types(&names, &types, candidates[:], pattern, actual) {
            return strings.clone(ty)
        }
    }
    return substitute_type_names(ty, names[:], types[:])
}

// A variadic parameter describes a sequence of positional arguments. Its
// trailing options are named, and the ".." is never part of a value type.
// A known ..any call still needs to be distinguished from a constructor.
imported_odin_positional_type :: proc(
    e: ^Emitter, params: []string, arg_idx: int, args: []CST_Form,
) -> (string, bool) {
    for param, i in params {
        if i > arg_idx do break
        if strings.has_prefix(param, "..") {
            item := strings.trim_space(param[2:])
            if item == "any" do return "", true
            return strings.clone(item), true
        }
    }
    if arg_idx >= len(params) do return "", false
    return imported_odin_arg_type_at_call(e, params, arg_idx, args), true
}

imported_odin_proc_arg_type :: proc(
    e: ^Emitter, head_name: string, arg_idx: int, args: []CST_Form = nil,
) -> (string, bool) {
    alias, member, ok_parts := imported_call_parts(head_name)
    if !ok_parts {
        return "", false
    }
    ensure_emitter_indexes(e)
    raw, found_import := e.odin_import_paths[alias]
    if !found_import {
        return "", false
    }
    // Core println and str expand to these Odin calls. Their variadic
    // values have no contextual type, regardless of the import alias.
    if raw == "core:fmt" {
        switch member {
        case "print", "println":
            return "", true
        case "printf", "aprintf":
            if arg_idx == 0 do return strings.clone("string"), true
            return "", true
        }
    }
    cache_key := emitter_import_cache_key(e, head_name, raw, alias, member)
    if e.import_cache != nil && e.import_cache.proc_params_known[cache_key] {
        if cached, found := e.import_cache.proc_param_types[cache_key]; found {
            return imported_odin_positional_type(e, cached[:], arg_idx, args)
        }
        return "", false
    }
    if e.import_cache != nil {
        e.import_cache.proc_params_known[cache_key] = true
    }
    dir, ok_dir := emitter_import_dir(e, raw)
    if !ok_dir {
        return "", false
    }
    defer delete(dir)
    raw_types, ok_types := odin_import_proc_param_types_from_dir(dir, member, e.import_cache)
    if !ok_types {
        return "", false
    }
    defer delete_string_slice(&raw_types)
    generics: [dynamic]string
    defer delete(generics)
    for raw_type in raw_types {
        append_proc_generic_candidates(&generics, raw_type)
    }
    qualified_types: [dynamic]string
    defer if e.import_cache == nil { delete_string_slice(&qualified_types) }
    for raw_type in raw_types {
        append(&qualified_types, qualify_imported_odin_type(alias, raw_type, generics[:]))
    }
    if e.import_cache != nil {
        e.import_cache.proc_param_types[cache_key] = qualified_types
    }
    return imported_odin_positional_type(e, qualified_types[:], arg_idx, args)
}

imported_odin_type_fields :: proc(e: ^Emitter, type_text: string) -> (fields: [dynamic]Struct_Field, vector, ok: bool) {
    alias, member, ok_parts := imported_odin_type_parts(type_text)
    if !ok_parts {
        return fields, false, false
    }
    ensure_emitter_indexes(e)
    raw, found_import := e.odin_import_paths[alias]
    if !found_import {
        return fields, false, false
    }
    cache_key := emitter_import_cache_key(e, type_text, raw, alias, member)
    if e.import_cache != nil && e.import_cache.type_fields_known[cache_key] {
        if cached, found := e.import_cache.type_fields[cache_key]; found {
            return clone_struct_field_slice(cached[:]), e.import_cache.type_vector_alias[cache_key], true
        }
        return fields, false, false
    }
    if e.import_cache != nil {
        e.import_cache.type_fields_known[cache_key] = true
    }
    dir, ok_dir := emitter_import_dir(e, raw)
    if !ok_dir {
        return fields, false, false
    }
    defer delete(dir)
    fields, vector, ok = odin_import_type_fields_from_dir(alias, dir, member)
    if ok && e.import_cache != nil {
        e.import_cache.type_vector_alias[cache_key] = vector
        e.import_cache.type_fields[cache_key] = clone_struct_field_slice(fields[:])
    }
    return fields, vector, ok
}

imported_odin_enum_type_exists :: proc(e: ^Emitter, type_text: string) -> bool {
    alias, member, ok_parts := imported_odin_type_parts(type_text)
    if !ok_parts {
        return false
    }

    ensure_emitter_indexes(e)
    raw, found_import := e.odin_import_paths[alias]
    if !found_import {
        return false
    }
    cache_key := emitter_import_cache_key(e, type_text, raw, alias, member)
    if e.import_cache != nil && e.import_cache.enum_known[cache_key] {
        return e.import_cache.enum_exists[cache_key]
    }
    found_enum := false
    if dir, ok_dir := emitter_import_dir(e, raw); ok_dir {
        defer delete(dir)
        found_enum = odin_import_enum_exists_from_dir(dir, member)
    }
    if e.import_cache != nil {
        e.import_cache.enum_known[cache_key] = true
        e.import_cache.enum_exists[cache_key] = found_enum
    }
    return found_enum
}

proc_param_keyword_names :: proc(proc_decl: ^Proc_Decl) -> (names: [dynamic]string) {
    for param, param_idx in proc_decl.params {
        append(&names, label_text(param.name))
    }
    return names
}

label_text :: proc(name: string) -> string {
    return fmt.tprintf(":%s", name)
}

join_strings :: proc(items: []string, sep: string) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    for item, idx in items {
        if idx > 0 {
            strings.write_string(&builder, sep)
        }
        strings.write_string(&builder, item)
    }
    return strings.clone(strings.to_string(builder))
}

named_arg_message_with_valid_keys :: proc(prefix: string, proc_decl: ^Proc_Decl) -> string {
    names := proc_param_keyword_names(proc_decl)
    defer delete_string_slice(&names)
    return fmt.tprintf("%s; valid named args: %s", prefix, join_strings(names[:], ", "))
}

min3 :: proc(a, b, c: int) -> int {
    if a <= b && a <= c {
        return a
    }
    if b <= c {
        return b
    }
    return c
}

edit_distance :: proc(a, b: string) -> int {
    if a == b {
        return 0
    }
    prev := make([dynamic]int, len(b)+1)
    curr := make([dynamic]int, len(b)+1)
    defer delete(prev)
    defer delete(curr)
    for j := 0; j <= len(b); j += 1 {
        append(&prev, j)
        append(&curr, 0)
    }
    for i := 1; i <= len(a); i += 1 {
        curr[0] = i
        for j := 1; j <= len(b); j += 1 {
            cost := 1
            if a[i-1] == b[j-1] {
                cost = 0
            }
            curr[j] = min3(
                prev[j]+1,
                curr[j-1]+1,
                prev[j-1]+cost,
            )
        }
        for j := 0; j <= len(b); j += 1 {
            prev[j] = curr[j]
        }
    }
    return prev[len(b)]
}

closest_proc_param_keyword :: proc(proc_decl: ^Proc_Decl, name: string) -> (string, bool) {
    best := ""
    best_distance := 999999
    for param, param_idx in proc_decl.params {
        distance := edit_distance(name, param.name)
        if distance < best_distance {
            best_distance = distance
            best = param.name
        }
    }
    if best == "" {
        return "", false
    }
    threshold := 3
    if len(name) >= 8 {
        threshold = 4
    }
    if best_distance > threshold {
        return "", false
    }
    return best, true
}

// A default expands at the call site. A static callback can supply a
// generic type even when the corresponding value argument is omitted.
// A caller's own $T is a binder in its signature and a use of T here.
specialize_zero_default :: proc(form: CST_Form, names, types: []string) -> CST_Form {
    context.allocator = context.temp_allocator
    actual := make([]string, len(types))
    for ty, i in types { actual[i], _ = strings.replace_all(ty, "$", "", context.temp_allocator) }
    return specialize_managed_generic_form(form, names, actual)
}

emit_default_expr_for_call :: proc(e: ^Emitter, default_form: CST_Form, provided_names: []string, provided_forms: []CST_Form) -> (string, Compile_Error, bool) {
    if default_form.kind == .List &&
       len(default_form.items) == 2 &&
       is_symbol(default_form.items[0], "#caller_expression") &&
       default_form.items[1].kind == .Symbol {
        referenced_name := map_name(default_form.items[1].text)
        defer delete(referenced_name)
        for name, idx in provided_names {
            if name == referenced_name && idx < len(provided_forms) {
                target_text, err_target, ok_target := emit_expr(e, provided_forms[idx])
                if !ok_target {
                    return "", err_target, false
                }
                return fmt.tprintf("#caller_expression(%s)", target_text), {}, true
            }
        }
    }
    return emit_expr(e, default_form)
}

default_is_odin_caller_intrinsic :: proc(form: CST_Form) -> bool {
    if is_symbol(form, "#caller_location") {
        return true
    }
    return form.kind == .List &&
           len(form.items) == 2 &&
           is_symbol(form.items[0], "#caller_expression")
}

resolved_zero_type_text :: proc(e: ^Emitter, ty: string, depth := 0, preserve_distinct := false) -> string {
    trimmed := strings.trim_space(ty)
    if e == nil || depth > 16 || trimmed == "" {
        return trimmed
    }
    if strings.has_prefix(trimmed, "distinct ") {
        return resolved_zero_type_text(
            e,
            strings.trim_space(trimmed[len("distinct "):]),
            depth+1,
        )
    }
    ensure_emitter_indexes(e)
    if idx, found := e.const_indices[trimmed]; found {
        decl := &e.decls[idx]
        if decl.const_decl.is_type_alias {
            if preserve_distinct && strings.has_prefix(decl.const_decl.type_alias, "distinct ") { return trimmed }
            return resolved_zero_type_text(
                e,
                decl.const_decl.type_alias,
                depth+1,
                preserve_distinct,
            )
        }
    }
    return trimmed
}

type_text_has_nil_zero :: proc(e: ^Emitter, ty: string) -> bool {
    resolved := resolved_zero_type_text(e, ty)
    return strings.has_prefix(resolved, "^") ||
           strings.has_prefix(resolved, "[^") ||
           strings.has_prefix(resolved, "[]") ||
           strings.has_prefix(resolved, "[dynamic]") ||
           strings.has_prefix(resolved, "#soa[dynamic]") ||
           strings.has_prefix(resolved, "map[") ||
           strings.has_prefix(resolved, "proc(") ||
           resolved == "rawptr" ||
           resolved == "cstring" ||
           resolved == "any"
}

zero_value_for_type_text :: proc(e: ^Emitter, ty: string) -> string {
    if type_text_has_nil_zero(e, ty) {
        return strings.clone("nil")
    }
    return fmt.tprintf("%s{{}}", strings.trim_space(ty))
}

form_is_expected_zero :: proc(form: CST_Form) -> bool {
    return form.kind == .List &&
           len(form.items) == 1 &&
           is_symbol(form.items[0], "zero")
}

form_is_zero_call :: proc(form: CST_Form) -> bool {
    return form.kind == .List &&
           len(form.items) > 0 &&
           is_symbol(form.items[0], "zero")
}

validate_zero_stmt :: proc(form: CST_Form) -> (Compile_Error, bool) {
    if form_is_expected_zero(form) {
        return {}, true
    }
    type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], 1)
    if !ok_type {
        return err_type, false
    }
    delete(type_text)
    if next_i != len(form.items) {
        return Compile_Error{message = "zero expects exactly one type", span = form.items[next_i].span}, false
    }
    return {}, true
}

missing_required_arg_error :: proc(proc_name, param_name: string, span: Span) -> Compile_Error {
    return Compile_Error{
        message = fmt.tprintf("%s missing required argument %s", proc_name, label_text(param_name)),
        span = span,
    }
}

emit_named_call_with_defaults :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, named_args: []CST_Form, span: Span) -> (arg_texts: [dynamic]string, err: Compile_Error, ok: bool) {
    if len(named_args) == 0 || len(named_args)%2 != 0 {
        return arg_texts, Compile_Error{message = "named arguments use alternating :name value pairs", span = span}, false
    }

    named_values := make([dynamic]Brace_Pair, 0, len(named_args)/2)
    defer delete(named_values)
    provided_names := make([dynamic]string, 0, len(named_args)/2)
    defer delete(provided_names)
    provided_forms := make([dynamic]CST_Form, 0, len(named_args)/2)
    defer delete(provided_forms)
    ownership_contract := procedure_ownership_contract(proc_decl, e)
    defer procedure_ownership_contract_delete(&ownership_contract)

    seen: [dynamic]string
    for i := 0; i < len(named_args); i += 2 {
        if i+1 >= len(named_args) {
            return arg_texts, Compile_Error{message = "missing named argument value", span = span}, false
        }
        key := named_args[i]
        value := named_args[i+1]
        field_name, ok_key := brace_key_name(key)
        if !ok_key {
            return arg_texts, keyword_key_error(key, "named arguments use alternating keyword/value pairs such as :name value"), false
        }
        for existing in seen {
            if existing == field_name {
                return arg_texts, Compile_Error{message = fmt.tprintf("duplicate named argument %s", key.text), span = key.span}, false
            }
        }
        append(&seen, field_name)
        param, ok_param := find_proc_param(proc_decl, field_name)
        if !ok_param {
            message := fmt.tprintf("unknown named argument %s", key.text)
            if closest, ok_closest := closest_proc_param_keyword(proc_decl, field_name); ok_closest {
                message = fmt.tprintf("%s; did you mean %s", message, label_text(closest))
            }
            return arg_texts, Compile_Error{message = named_arg_message_with_valid_keys(message, proc_decl), span = key.span}, false
        }
        ownership := param.ownership
        if procedure_ownership_contract_consumes_name(
            &ownership_contract,
            proc_decl,
            field_name,
        ) {
            ownership = .Owned
        }
        value_text, err_value, ok_value := emit_call_arg_for_expected_type(
            e,
            value,
            param.ty,
            ownership,
            procedure_deletes_native_pointee(e, proc_decl, param^),
        )
        if !ok_value {
            return arg_texts, err_value, false
        }
        append(&named_values, Brace_Pair{key = field_name, value = value_text})
        append(&provided_names, field_name)
        append(&provided_forms, value)
    }

    for param, param_idx in proc_decl.params {
        matched := false
        for pair in named_values {
            if pair.key == param.name {
                append(&arg_texts, fmt.tprintf("%s = %s", param.name, pair.value))
                matched = true
                break
            }
        }
        if matched {
            continue
        }
        if param.has_default {
            if default_is_odin_caller_intrinsic(param.default_value) {
                continue
            }
            default_text, err_default, ok_default := emit_default_expr_for_call(e, param.default_value, provided_names[:], provided_forms[:])
            if !ok_default {
                return arg_texts, err_default, false
            }
            append(&arg_texts, fmt.tprintf("%s = %s", param.name, default_text))
            continue
        }
        return arg_texts, missing_required_arg_error(proc_decl.name, param.name, span), false
    }

    return arg_texts, Compile_Error{}, true
}

emit_call_arg_for_expected_type :: proc(
    e: ^Emitter,
    arg: CST_Form,
    expected_type: string,
    ownership: Ownership_Mode = .Default,
    deletes_pointee := false,
) -> (string, Compile_Error, bool) {
    value, err_value, ok_value := emit_expr_for_expected_type(e, arg, expected_type)
    if !ok_value {
        return "", err_value, false
    }
    // Only clear an automatic owner on the path that actually executes
    // this call. In particular a deferred argument runs at scope exit.
    if deletes_pointee {
        if local, addressed := native_cleanup_address(arg); addressed {
            name := map_name(local)
            defer delete(name)
            if flag, tracked := lookup_managed_local_owner(e, name); tracked {
                return managed_move_local_value_text(e, expected_type, value, flag), {}, true
            }
        }
    }
    if ownership == .Owned && arg.kind == .Symbol {
        name := map_name(arg.text)
        defer delete(name)
        owner_flag, ok_owner := lookup_managed_local_owner(e, name)
        if !ok_owner {
            owner_flag, ok_owner = ownership_ir_active_event_owner_flag(
                e,
                name,
                arg.span,
                .Transfer,
            )
        }
        if ok_owner {
            return managed_move_local_value_text(e, expected_type, value, owner_flag), {}, true
        }
    }
    if type_text_is_managed_value(e, expected_type) &&
       ((arg.kind == .Vector || arg.kind == .Brace || arg.kind == .Set) ||
        form_produces_owned_managed_type(e, arg, expected_type)) {
        temp := thread_temp_name(e)
        emit_prefixed_expr_mapped(e, fmt.tprintf("%s := ", temp), value, arg.span)
        if ownership != .Owned {
            emit_line_mapped(e, fmt.tprintf("defer kvist_data_release(%s)", temp), arg.span)
        }
        return temp, {}, true
    }
    return value, {}, true
}

emit_positional_call_with_defaults :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form, span: Span) -> (arg_texts: [dynamic]string, err: Compile_Error, ok: bool) {
    if len(args) > len(proc_decl.params) {
        return arg_texts, Compile_Error{message = fmt.tprintf("%s expects at most %d arguments", proc_decl.name, len(proc_decl.params)), span = span}, false
    }
    callback_issue: Compile_Error
    params, _, ok_signature := proc_decl_specialized_signature_for_args(e, proc_decl, args, &callback_issue)
    if callback_issue.message != "" { return arg_texts, callback_issue, false }
    if !ok_signature {
        for param in proc_decl.params {
            append(&params, param)
        }
    }
    defer delete(params)
    ownership_contract := procedure_ownership_contract(proc_decl, e)
    defer procedure_ownership_contract_delete(&ownership_contract)

    provided_names := make([dynamic]string, 0, len(args))
    defer delete(provided_names)
    provided_forms := make([dynamic]CST_Form, 0, len(args))
    defer delete(provided_forms)

    for arg, arg_idx in args {
        ownership := params[arg_idx].ownership
        if procedure_ownership_contract_consumes(
            &ownership_contract,
            arg_idx,
        ) {
            ownership = .Owned
        }
        arg_text, err_arg, ok_arg := emit_call_arg_for_expected_type(
            e,
            arg,
            params[arg_idx].ty,
            ownership,
            procedure_deletes_native_pointee(e, proc_decl, params[arg_idx]),
        )
        if !ok_arg {
            return arg_texts, err_arg, false
        }
        append(&arg_texts, arg_text)
        append(&provided_names, params[arg_idx].name)
        append(&provided_forms, arg)
    }
    for idx := len(args); idx < len(params); idx += 1 {
        param := params[idx]
        if !param.has_default {
            return arg_texts, missing_required_arg_error(proc_decl.name, param.name, span), false
        }
        if default_is_odin_caller_intrinsic(param.default_value) {
            continue
        }
        default_text, err_default, ok_default := emit_default_expr_for_call(e, param.default_value, provided_names[:], provided_forms[:])
        if !ok_default {
            return arg_texts, err_default, false
        }
        append(&arg_texts, default_text)
    }
    return arg_texts, Compile_Error{}, true
}

emit_general_mixed_call_arg_texts :: proc(e: ^Emitter, head_name: string, positional_args, named_args: []CST_Form, span: Span) -> (arg_texts: [dynamic]string, err: Compile_Error, ok: bool) {
    for arg, arg_idx in positional_args {
        arg_text := ""
        err_arg: Compile_Error
        ok_arg := false
        if expected_type, ok_expected := imported_odin_proc_arg_type(e, head_name, arg_idx, positional_args); ok_expected {
            arg_text, err_arg, ok_arg = emit_call_arg_for_expected_type(e, arg, expected_type)
            delete(expected_type)
        } else {
            arg_text, err_arg, ok_arg = emit_expr(e, arg)
        }
        if !ok_arg {
            return arg_texts, err_arg, false
        }
        append(&arg_texts, arg_text)
    }

    named_arg_texts, err_named, ok_named := emit_named_call_arg_texts(e, named_args, span)
    if !ok_named {
        return arg_texts, err_named, false
    }
    append(&arg_texts, ..named_arg_texts[:])
    return arg_texts, Compile_Error{}, true
}

dotted_head_member_starts_upper :: proc(head_name: string) -> bool {
    dot := strings.index(head_name, ".")
    if dot < 0 || dot+1 >= len(head_name) {
        return false
    }
    ch := head_name[dot+1]
    return ch >= 'A' && ch <= 'Z'
}

emit_mixed_call_with_defaults :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form, split: int, span: Span) -> (arg_texts: [dynamic]string, err: Compile_Error, ok: bool) {
    positional_args, named_args := args[:split], args[split:]
    if len(positional_args) > len(proc_decl.params) {
        return arg_texts, Compile_Error{message = fmt.tprintf("%s expects at most %d arguments", proc_decl.name, len(proc_decl.params)), span = span}, false
    }

    named_values := make([dynamic]Brace_Pair, 0, len(named_args)/2)
    defer delete(named_values)
    provided_names := make([dynamic]string, 0, len(positional_args)+len(named_args)/2)
    defer delete(provided_names)
    provided_forms := make([dynamic]CST_Form, 0, len(positional_args)+len(named_args)/2)
    defer delete(provided_forms)

    seen: [dynamic]string
    for i := 0; i < len(named_args); i += 2 {
        if i+1 >= len(named_args) {
            return arg_texts, Compile_Error{message = "missing named argument value", span = span}, false
        }
        key := named_args[i]
        value := named_args[i+1]
        field_name, ok_key := brace_key_name(key)
        if !ok_key {
            return arg_texts, Compile_Error{message = "named arguments use alternating keyword/value pairs such as :name value", span = key.span}, false
        }
        for existing in seen {
            if existing == field_name {
                return arg_texts, Compile_Error{message = fmt.tprintf("duplicate named argument %s", key.text), span = key.span}, false
            }
        }
        append(&seen, field_name)
        param, ok_param := find_proc_param(proc_decl, field_name)
        if !ok_param {
            message := fmt.tprintf("unknown named argument %s", key.text)
            if closest, ok_closest := closest_proc_param_keyword(proc_decl, field_name); ok_closest {
                message = fmt.tprintf("%s; did you mean %s", message, label_text(closest))
            }
            return arg_texts, Compile_Error{message = named_arg_message_with_valid_keys(message, proc_decl), span = key.span}, false
        }
        value_text, err_value, ok_value := emit_call_arg_for_expected_type(
            e,
            value,
            param.ty,
            param.ownership,
            procedure_deletes_native_pointee(e, proc_decl, param^),
        )
        if !ok_value {
            return arg_texts, err_value, false
        }
        append(&named_values, Brace_Pair{key = field_name, value = value_text})
        append(&provided_names, field_name)
        append(&provided_forms, value)
    }

    for arg, idx in positional_args {
        param := proc_decl.params[idx]
        arg_text, err_arg, ok_arg := emit_call_arg_for_expected_type(
            e, arg, param.ty, param.ownership, procedure_deletes_native_pointee(e, proc_decl, param),
        )
        if !ok_arg {
            return arg_texts, err_arg, false
        }
        for pair in named_values {
            if pair.key == param.name {
                return arg_texts, Compile_Error{message = fmt.tprintf("named argument %s overlaps positional argument %d", label_text(param.name), idx+1), span = span}, false
            }
        }
        append(&arg_texts, arg_text)
        append(&provided_names, param.name)
        append(&provided_forms, arg)
    }

    for idx := len(positional_args); idx < len(proc_decl.params); idx += 1 {
        param := proc_decl.params[idx]
        matched := false
        for pair in named_values {
            if pair.key == param.name {
                append(&arg_texts, fmt.tprintf("%s = %s", param.name, pair.value))
                matched = true
                break
            }
        }
        if matched {
            continue
        }
        if param.has_default {
            if default_is_odin_caller_intrinsic(param.default_value) {
                continue
            }
            if form_is_zero_call(param.default_value) {
                names, types, known := proc_decl_call_type_bindings(e, proc_decl, args)
                defer delete(names)
                defer delete(types)
                if known && len(names) > 0 {
                    param.default_value = specialize_zero_default(param.default_value, names[:], types[:])
                }
            }
            default_text, err_default, ok_default := emit_default_expr_for_call(e, param.default_value, provided_names[:], provided_forms[:])
            if !ok_default {
                return arg_texts, err_default, false
            }
            append(&arg_texts, fmt.tprintf("%s = %s", param.name, default_text))
            continue
        }
        return arg_texts, missing_required_arg_error(proc_decl.name, param.name, span), false
    }

    return arg_texts, Compile_Error{}, true
}

emit_operator_text :: proc(op: string, arg_texts: []string, span: Span) -> (string, Compile_Error, bool) {
    if op == "not" {
        if len(arg_texts) != 1 {
            return "", Compile_Error{message = "not expects one argument", span = span}, false
        }
        return fmt.tprintf("!(%s)", arg_texts[0]), {}, true
    }

    if op == "and" || op == "or" {
        if len(arg_texts) < 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects at least two arguments", op), span = span}, false
        }
        joiner := " && "
        if op == "or" {
            joiner = " || "
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        for arg_text, idx in arg_texts {
            if idx > 0 {
                strings.write_string(&builder, joiner)
            }
            fmt.sbprintf(&builder, "(%s)", arg_text)
        }
        return strings.clone(strings.to_string(builder)), {}, true
    }

    if op == "+" || op == "*" || op == "/" || op == "%" {
        if len(arg_texts) < 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects at least two arguments", op), span = span}, false
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        for arg_text, idx in arg_texts {
            if idx > 0 {
                fmt.sbprintf(&builder, " %s ", op)
            }
            fmt.sbprintf(&builder, "(%s)", arg_text)
        }
        return strings.clone(strings.to_string(builder)), {}, true
    }

    if op == "-" {
        if len(arg_texts) == 1 {
            return fmt.tprintf("-(%s)", arg_texts[0]), {}, true
        }
        if len(arg_texts) >= 2 {
            builder := strings.builder_make()
            defer strings.builder_destroy(&builder)
            for arg_text, idx in arg_texts {
                if idx > 0 {
                    strings.write_string(&builder, " - ")
                }
                fmt.sbprintf(&builder, "(%s)", arg_text)
            }
            return strings.clone(strings.to_string(builder)), {}, true
        }
        return "", Compile_Error{message = "- expects at least one argument", span = span}, false
    }

    if op == "=" || op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" {
        if len(arg_texts) != 2 {
            return "", Compile_Error{message = fmt.tprintf("%s expects exactly two arguments", op), span = span}, false
        }
        odin_op := op
        if odin_op == "=" {
            odin_op = "=="
        }
        return fmt.tprintf("(%s) %s (%s)", arg_texts[0], odin_op, arg_texts[1]), {}, true
    }

    return "", Compile_Error{}, false
}
