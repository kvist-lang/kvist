package kvist

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

owned_warning_subject :: proc(form: CST_Form) -> string {
    if head, ok := form_head_symbol_text(form); ok {
        if head == "__kvist_slice" { return "slice expression" }
        return display_head_name(head)
    }
    #partial switch form.kind {
    case .Vector:
        return "vector literal"
    case .Brace:
        return "map literal"
    case .Set:
        return "set literal"
    case:
        return "owned value"
    }
}

discarded_result_has_automatic_cleanup :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if e == nil ||
       form.kind != .List ||
       len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    result_count, known_count := result_lifecycle_call_result_count(e, form)
    if !known_count {
        return false
    }
    for result_index := 0; result_index < result_count; result_index += 1 {
        lifecycle, known := infer_result_lifecycle(
            e,
            form,
            result_index,
            result_count,
        )
        if !known {
            continue
        }
        owned := result_lifecycle_is_owned(lifecycle)
        result_lifecycle_delete(&lifecycle)
        if owned {
            return true
        }
    }
    return false
}

nested_owned_result_error_message :: proc(form: CST_Form) -> string {
    subject := owned_warning_subject(form)
    if subject == "owned value" {
        return "owned result must be bound or returned; nested owned results would leak"
    }
    return fmt.tprintf("%s returns an owned result; bind it so it can be cleaned up, or return it to transfer ownership", subject)
}

form_is_struct_or_union_constructor :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return false
    }

    head_name := map_name(form.items[0].text)
    defer delete(head_name)
    if e != nil {
        if _, ok_struct := find_struct_decl(e, head_name); ok_struct {
            return true
        }
        if _, ok_union := find_union_decl(e, head_name); ok_union {
            return true
        }
    }

    return (len(head_name) > 0 && head_name[0] >= 'A' && head_name[0] <= 'Z') ||
           dotted_head_member_starts_upper(head_name)
}

composite_value_transfers_owned_name :: proc(e: ^Emitter, form: CST_Form, name: string) -> bool {
    if form.kind == .Symbol {
        return map_name(form.text) == name
    }
    if form.kind == .Vector || form.kind == .Set {
        for item in form.items {
            if composite_value_transfers_owned_name(e, item, name) {
                return true
            }
        }
        return false
    }
    return composite_literal_transfers_owned_name(e, form, name)
}

composite_literal_transfers_owned_name :: proc(e: ^Emitter, form: CST_Form, name: string) -> bool {
    if !form_is_struct_or_union_constructor(e, form) {
        return false
    }
    args := form.items[1:]
    if keyword_arg_tail_is_syntax(args, 0) {
        for i := 1; i < len(args); i += 2 {
            if composite_value_transfers_owned_name(e, args[i], name) {
                return true
            }
        }
        return false
    }
    for arg in args {
        if composite_value_transfers_owned_name(e, arg, name) {
            return true
        }
    }
    return false
}

form_head_symbol_text :: proc(form: CST_Form) -> (string, bool) {
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return "", false
    }
    return form.items[0].text, true
}

// An opaque foreign call can use a compound name such as fclose.
// For a visible Kvist body, only whole words in the procedure's own
// normalized name hint at cleanup. An import alias or an incidental
// substring must not change the parameter's ownership.
cleanup_name_hint :: proc(head: string, decl: ^Proc_Decl = nil) -> bool {
    words := []string{"destroy", "free", "close", "release"}
    if decl != nil && len(decl.body) > 0 {
        name := extension_display_name(decl.name)
        for part in strings.split_iterator(&name, "_") {
            if contains_text(words, part) { return true }
        }
    } else {
        for word in words { if strings.contains(head, word) { return true } }
    }
    return false
}

// A helper can clear elements of one buffer and consume another. Follow
// the actual argument slot, including a reordered keyword argument. Keep
// the hint when resolution is uncertain or the descriptor might escape.
argument_may_be_cleanup :: proc(e: ^Emitter, form: CST_Form, arg_index: int) -> bool {
    arg := call_argument(direct_arguments(e, form), arg_index)
    if !cleanup_name_hint(form.items[0].text, arg.decl) { return false }
    return storage_may_be_cleanup(argument_storage(e, arg))
}

storage_may_be_cleanup :: proc(effect: Call_Storage) -> bool {
    return effect.kind != .Read && effect.kind != .Write_Elements
}

// A read concerns the descriptor and its slots. An operation can copy
// entries into a fresh result while their contents still borrow storage.
// Keep the result's element dependencies separate from this proof.
Buffer_Parameter :: struct {
    decl: ^Proc_Decl,
    slot: int,
}

Parameter_Buffer_Reader :: struct {
    e: ^Emitter,
    record: ^Struct_Decl,
    param: Param,
    array: string,
    reads: ^map[Buffer_Parameter]bool,
    locals: [dynamic]string,
    allow_predicate, observed: bool,
    scalar_reads: bool, // A returned record may lend only plain scalar values here.
}

observes_parameter_buffers :: proc(
    e: ^Emitter, decl: ^Proc_Decl, index: int, record: ^Struct_Decl, allow_predicate := true,
    reads: ^map[Buffer_Parameter]bool = nil,
) -> bool {
    param := decl.params[index]
    if len(decl.body) == 0 || param.ownership == .Owned { return false }
    reader := Parameter_Buffer_Reader{e = e, record = record, param = param, allow_predicate = record != nil && allow_predicate}
    key := Buffer_Parameter{decl, index}
    local_reads: map[Buffer_Parameter]bool
    defer delete(local_reads)
    if record == nil && !type_text_is_map(param.ty) {
        reader.array = native_array_type(e, param.ty)
        if !type_text_is_dynamic_array(reader.array) && !type_text_is_slice(reader.array) { return false }
        reader.reads = reads
        if reader.reads == nil { reader.reads = &local_reads }
        if known, visited := reader.reads^[key]; visited { return known }
        // An in-progress edge cannot prove a recursive consumer safe.
        reader.reads^[key] = false
    }
    record_view_dependency(e, decl.name)
    defer delete(reader.locals)
    for param in decl.params { append(&reader.locals, extension_type_name(param.name)) }
    for result in decl.returns.named { append(&reader.locals, result.name) }
    for stmt in decl.body { if !parameter_buffer_reads(&reader, stmt) { return false } }
    if reader.array != "" { reader.reads^[key] = reader.observed }
    return reader.observed
}

parameter_buffer_read_source :: proc(reader: ^Parameter_Buffer_Reader, form: CST_Form) -> (CST_Form, int) {
    head := decl_head_name(form)
    if head == "__kvist_index" && len(form.items) == 3 { return form.items[1], 1 }
    if head == "for" && len(form.items) >= 3 && form.items[1].kind == .Vector {
        header := form.items[1].items[:]
        if len(header) == 2 || len(header) == 3 { return header[len(header)-1], 1 }
    }
    if native_result_is_measurement(reader.e, form) {
        // count expands to an odin-call whose emitted name is len.
        name := strings.trim(form.items[1].text, "\"") if head == "odin-call" else head
        if !contains_text(reader.locals[:], name) { return form.items[len(form.items)-1], len(form.items)-1 }
    }
    return {}, -1
}

parameter_buffer_reads :: proc(reader: ^Parameter_Buffer_Reader, form: CST_Form) -> bool {
    param := reader.param
    // Reading a scalar field by value leaves the record's buffers with
    // the caller. Continue checking other uses of the same parameter.
    if reader.record != nil && (form.kind == .Symbol || decl_head_name(form) == "__kvist_field") {
        root, fields, _, direct := field_path_place_parts(form)
        defer delete(fields)
        if direct && len(fields) == 1 && result_symbol_maps_to_name(root, param.name) {
            field, found := find_struct_field(reader.record, fields[0])
            if !found || !type_text_is_plain_value_scalar(field.ty) { return false }
            reader.observed = true
            return true
        }
    }
    if form.kind == .Symbol { return !record_mentions(form, param.name) }
    if len(form.items) == 0 { return true }
    head := decl_head_name(form)
    // This proof runs during inference, before the callee's local scope
    // exists in the emitter. Even a binding called len can be a callback.
    scope := len(reader.locals)
    defer resize(&reader.locals, scope)
    switch head {
    case "odin", "raw-odin", "type-case", "match": return false
    case "fn":
        return reader.array != "" && !record_mentions(form, param.name) && !storage_has_opaque_code(form.items[:])
    case "let", "loop":
        if len(form.items) < 3 { return false }
        bindings, _, ok := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if !ok { return false }
        for b in bindings { binding_declared_names_append(b, &reader.locals) }
    case "for":
        if len(form.items) < 3 { return false }
        append_for_shadow_names(form.items[1], &reader.locals)
    case "set!", "delete", "mut", "addr", "mut!":
        if record_mentions(form, param.name) { return false }
    }
    source, read := parameter_buffer_read_source(reader, form)
    if reader.record == nil {
        if reader.array == "" && head == "odin-contains" && len(form.items) == 3 &&
           result_symbol_maps_to_name(form.items[1], param.name) {
            read = 1
        } else if read < 0 || !result_symbol_maps_to_name(source, param.name) {
            read = -1
        } else if head == "for" {
            // A loop binding must copy the item, never its slot address.
            header := form.items[1].items[:]
            if reader.array == "" && len(header) != 3 { return false }
            for binding in header[:len(header)-1] {
                if binding.kind != .Symbol || strings.has_prefix(binding.text, "&") ||
                   record_mentions(binding, param.name) { return false }
            }
        } else if reader.array == "" {
            read = -1
        } else if head == "__kvist_index" {
            elem, _ := collection_element_type(reader.array)
            if !type_text_is_plain_value_scalar(elem) { return false }
        }
        if read >= 0 { reader.observed = true }
    } else if read >= 0 {
        root, fields, _, direct := field_path_place_parts(source)
        defer delete(fields)
        if direct && len(fields) == 1 && result_symbol_maps_to_name(root, param.name) {
            field, found := find_struct_field(reader.record, fields[0])
            if !found || !type_text_is_dynamic_array(field.ty) { return false }
            if reader.scalar_reads {
                if head == "for" { return false }
                if head == "__kvist_index" {
                    elem, ok := dynamic_array_element_type(field.ty)
                    if !ok || !type_text_is_plain_value_scalar(elem) { return false }
                }
            }
            reader.observed = true
        } else { read = -1 }
    }
    for item, i in form.items {
        if i == read { continue }
        if reader.array != "" && i > 0 && head != "" && result_symbol_maps_to_name(item, param.name) {
            if !array_argument_read(reader, form, i) { return false }
            reader.observed = true
            continue
        }
        // One level of validation through a visible predicate is common.
        // Check its actual parameter, including named arguments, and stop
        // before unknown calls or recursive forwarding.
        if reader.allow_predicate && i > 0 && head != "" && !form.items[0].local_call &&
           result_symbol_maps_to_name(item, param.name) {
            name, helper, found := resolve_proc_call_decl(reader.e, head)
            defer delete(name)
            if !found || helper == nil || helper.returns.single_ty != "bool" ||
               contains_text(reader.locals[:], name) { return false }
            args := form.items[1:]
            slot, mapped := call_parameter_index(selected_arguments(helper, args, reader.e), i-1)
            if !mapped || helper.params[slot].ty != param.ty ||
               !observes_parameter_buffers(reader.e, helper, slot, reader.record, false) { return false }
            reader.observed = true
            continue
        }
        if !parameter_buffer_reads(reader, item) { return false }
    }
    return true
}

// A native traversal lends the outer array to its driver. The callback
// receives an element. Inspect all other operands independently, including
// any use of the descriptor inside a callback or a reducer's initial value.
array_argument_read :: proc(reader: ^Parameter_Buffer_Reader, form: CST_Form, index: int) -> bool {
    if form.items[0].local_call { return false }
    name := map_name(form.items[0].text)
    defer delete(name)
    if contains_text(reader.locals[:], name) { return false }
    layout := transform_call_layout(form)
    if layout.kind != .None {
        return layout.source == index || transform_copies_argument(form, index)
    }
    helper, found := find_proc_decl(reader.e, name)
    if !found { return false }
    args := form.items[1:]
    positions, fallback := direct_call_arguments(reader.e, helper, args)
    defer delete(fallback)
    for position, slot in positions {
        if position != index { continue }
        if native_array_type(reader.e, helper.params[slot].ty) != reader.array { return false }
        return observes_parameter_buffers(reader.e, helper, slot, nil, reads = reader.reads)
    }
    return false
}

cleanup_arg_names_value :: proc(form: CST_Form, name: string) -> bool {
    if form.kind == .Symbol {
        return map_name(form.text) == name
    }
    head, ok := form_head_symbol_text(form)
    if ok && (head == "addr" || head == "deref") && len(form.items) == 2 {
        return cleanup_arg_names_value(form.items[1], name)
    }
    return false
}

cleanup_arg_names_direct_field :: proc(
    form: CST_Form,
    parameter_name, field_name: string,
) -> bool {
    target, fields, _, ok := field_path_place_parts(form)
    defer delete(fields)
    if !ok || len(fields) == 0 || target.kind != .Symbol {
        return false
    }
    root := target.text
    if len(root) > 0 && root[len(root)-1] == '^' {
        root = root[:len(root)-1]
    }
    mapped_root := map_name(root)
    defer delete(mapped_root)
    mapped_parameter := map_name(parameter_name)
    defer delete(mapped_parameter)
    path := field_path_text(fields[:])
    defer delete(path)
    return mapped_root == mapped_parameter && path == field_name
}

Parameter_Field_Cleanup_Key :: struct {
    decl: ^Proc_Decl,
    parameter_index: int,
    field_name: string,
    definite: bool,
    depth: int,
}

Parameter_Field_Cleanup_Query :: struct {
    definite: map[Parameter_Field_Cleanup_Key]bool,
    visited: map[Parameter_Field_Cleanup_Key]int,
    witness: ^Parameter_Cleanup_Guard,
}

// Follow a forwarded aggregate argument using the callee's field contract.
// Keep the recursion depth across procedure boundaries, including cycles.
call_cleans_parameter_field :: proc(
    e: ^Emitter,
    form: CST_Form,
    parameter_name, field_name: string,
    definite: bool,
    depth: int,
    cache: ^Parameter_Field_Cleanup_Query = nil,
) -> bool {
    if e == nil || depth > 32 || form.kind != .List ||
       len(form.items) == 0 || form.items[0].kind != .Symbol {
        return false
    }
    call := direct_arguments(e, form)
    called := call.decl
    if called == nil { return false }
    for arg, arg_index in call.actuals {
        parameter_index, ok_parameter := call_parameter_index(call, arg_index)
        if !ok_parameter { continue }
        forwarded_field := field_name
        if !cleanup_arg_names_value(arg, parameter_name) {
            if cleanup_arg_names_direct_field(arg, parameter_name, field_name) {
                // Passing the leaf itself to a consuming procedure discharges
                // this field, regardless of the procedure's spelling.
                if called.params[parameter_index].ownership == .Owned { return true }
                continue
            }
            target, fields, _, ok_path := field_path_place_parts(arg)
            defer delete(fields)
            if !ok_path || target.kind != .Symbol || len(fields) == 0 { continue }
            path := field_path_text(fields[:])
            defer delete(path)
            if !cleanup_arg_names_direct_field(arg, parameter_name, path) ||
               len(field_name) <= len(path) || field_name[len(path)] != '.' ||
               !strings.has_prefix(field_name, path) { continue }
            forwarded_field = field_name[len(path)+1:]
        }
        if definite {
            if procedure_definitely_cleans_parameter_field(
                called, parameter_index, forwarded_field, e, depth+1, cache,
            ) { return true }
        } else if procedure_may_clean_parameter_field(
            called, parameter_index, forwarded_field, e, depth+1, cache,
        ) { return true }
    }
    return false
}

// A parameter can be forwarded through many procedures, even recursively.
// Index only syntax. Resolution, lexical lookup, dependency recording and
// the current parameter contracts still run at each point of use.
// This is one syntactic path to a cleanup, never a proof that no other
// path exists. Keep the predicate in its own declaration's source space.
Parameter_Cleanup_Guard :: struct {
    span: Span,
    when_false: bool,
    decl_index: int,
}

Parameter_Cleanup_Site :: struct {
    guard: Parameter_Cleanup_Guard,
    form: CST_Form,
    depth: int,
    replacements: []CST_Form,
    let_items: []CST_Form, // Borrow the original syntax, never the parsed bindings.
    binding_index: int,
}

Parameter_Cleanup_Key :: struct {
    decl: ^Proc_Decl,
    parameter_index: int,
}

Parameter_Cleanup_Sites :: map[Parameter_Cleanup_Key][dynamic]Parameter_Cleanup_Site

// Retain one contiguous run of N deletions and its N possible writes.
// Resolution happens later, when the parameter's record type is known.
// Never search past an intervening statement or across a branch boundary.
collect_parameter_cleanup_body :: proc(
    sites: ^[dynamic]Parameter_Cleanup_Site, body: []CST_Form, name: string, depth: int,
    guard: Parameter_Cleanup_Guard = {},
) {
    end := 0
    group: []CST_Form
    path := guard
    for form, i in body {
        if i >= end {
            group = nil
            end = i
            for end < len(body) && decl_head_name(body[end]) == "delete" && len(body[end].items) == 2 {
                root, parts, _, valid := field_path_place_parts(body[end].items[1])
                defer delete(parts)
                if !valid || root.kind != .Symbol { break }
                root.text = strings.trim_suffix(root.text, "^")
                if !result_symbol_maps_to_name(root, name) { break }
                end += 1
            }
            if end > i && end-i <= len(body)-end {
                group = body[i:end+(end-i)]
            }
        }
        collect_parameter_cleanup_sites(sites, form, name, depth, path, group)
        // A direct return guards later siblings with the opposite arm.
        if len(form.items) >= 3 && (decl_head_name(form) == "when" || decl_head_name(form) == "if") {
            then_exits := decl_head_name(form.items[2]) == "return"
            else_exits := len(form.items) == 4 && decl_head_name(form) == "if" && decl_head_name(form.items[3]) == "return"
            if then_exits != else_exits {
                path = {span = form.items[1].span, when_false = then_exits}
            }
        }
    }
}

collect_parameter_cleanup_sites :: proc(
    sites: ^[dynamic]Parameter_Cleanup_Site, form: CST_Form, name: string, depth: int,
    guard: Parameter_Cleanup_Guard,
    replacements: []CST_Form = nil,
    let_items: []CST_Form = nil, binding_index := 0,
) {
    if depth > 32 || len(form.items) == 0 { return }
    head, ok := form_head_symbol_text(form)
    if !ok {
        // Literal elements are expressions, including the first one.
        for item in form.items { collect_parameter_cleanup_sites(sites, item, name, depth+1, guard) }
        return
    }
    if head == "fn" || head == "quote" || head == "quasiquote" { return }
    if head == "for" && len(form.items) >= 3 && form.items[1].kind == .Vector {
        binding := form.items[1]
        for input in binding.items[for_source_index(binding):] {
            collect_parameter_cleanup_sites(sites, input, name, depth+1, guard)
        }
        hidden: [dynamic]string
        defer delete(hidden)
        append_for_shadow_names(binding, &hidden)
        if !contains_text(hidden[:], name) {
            collect_parameter_cleanup_body(sites, form.items[2:], name, depth+1, guard)
        }
        return
    }
    if head == "match" && !form.items[0].local_call && !form.items[0].resolved_transform_head && len(form.items) >= 4 {
        collect_parameter_cleanup_sites(sites, form.items[1], name, depth+1, guard)
        captures: [dynamic]CST_Form
        defer delete(captures)
        mode := match_pattern_context(form)
        arms: for i := 2; i+1 < len(form.items); i += 2 {
            clear(&captures)
            append_binding_sites(&captures, form.items[i], mode)
            for capture in captures { if result_symbol_maps_to_name(capture, name) { continue arms } }
            collect_parameter_cleanup_sites(sites, form.items[i+1], name, depth+1, guard)
        }
        return
    }
    for item in form.items[1:] {
        arg := item
        for arg.kind == .List && len(arg.items) >= 2 &&
            (is_symbol(arg.items[0], "addr") || is_symbol(arg.items[0], "deref") ||
             is_symbol(arg.items[0], "__kvist_field")) {
            arg = arg.items[1]
        }
        if arg.kind != .Symbol { continue }
        root := arg.text
        if dot := strings.index_byte(root, '.'); dot > 0 { root = root[:dot] }
        root = strings.trim_suffix(root, "^")
        mapped := map_name(root)
        defer delete(mapped)
        if mapped == name {
            append(sites, Parameter_Cleanup_Site{
                guard = guard, form = form, depth = depth, replacements = replacements,
                let_items = let_items, binding_index = binding_index,
            })
            break
        }
    }
    start := 1
    if head == "let" && len(form.items) >= 3 {
        bindings, _, valid := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if !valid { return }
        for binding, i in bindings {
            collect_parameter_cleanup_sites(
                sites, binding.value, name, depth+1, guard,
                let_items = form.items[:] if binding.is_destructure else nil, binding_index = i,
            )
            if binding_declares_mapped_name(binding, name) { return }
        }
        start = 2
    }
    if start == 2 || head == "do" || head == "block" {
        collect_parameter_cleanup_body(sites, form.items[start:], name, depth+1, guard)
        return
    }
    for item, i in form.items[start:] {
        branch := guard
        if i > 0 && (head == "when" || head == "if") {
            branch = {span = form.items[1].span, when_false = head == "if" && i == 2}
        }
        collect_parameter_cleanup_sites(sites, item, name, depth+1, branch)
    }
}

parameter_cleanup_sites :: proc(e: ^Emitter, decl: ^Proc_Decl, index: int) -> []Parameter_Cleanup_Site {
    key := Parameter_Cleanup_Key{decl, index}
    // Only cache canonical declarations. A specialization may live on the
    // stack, and its address can be reused by the very next query.
    cache: ^Parameter_Cleanup_Sites
    if e != nil && e.cleanup_sites != nil {
        if i, known := e.proc_indices[decl.name]; known && &e.decls[i].proc_decl == decl {
            cache = e.cleanup_sites
            if sites, found := cache^[key]; found { return sites[:] }
        }
    }
    sites: [dynamic]Parameter_Cleanup_Site
    if cache != nil { sites.allocator = runtime.heap_allocator() }
    collect_parameter_cleanup_body(&sites, decl.body[:], decl.params[index].name, 1)
    if cache != nil { cache^[key] = sites }
    return sites[:]
}

// A direct clone, or a one-expression wrapper around it, guarantees an
// independent allocation. A borrowed value or arbitrary factory does not.
direct_string_clone :: proc(e: ^Emitter, form: CST_Form) -> bool {
    head, ok := form_head_symbol_text(form)
    if !ok || len(form.items) != 2 || form.items[0].local_call { return false }
    name := map_name(head)
    defer delete(name)
    return imported_interop_call_matches(e, name, "core:strings", "clone")
}

parameter_field_clone :: proc(e: ^Emitter, form: CST_Form) -> bool {
    if direct_string_clone(e, form) { return true }
    head, ok := form_head_symbol_text(form)
    if !ok || len(form.items) != 2 || form.items[0].local_call { return false }
    name := map_name(head)
    defer delete(name)
    called, known := find_proc_decl(e, name)
    return known && len(called.params) == 1 && called.params[0].ty == "string" &&
           called.returns.kind == .Single && called.returns.single_ty == "string" &&
           len(called.body) == 1 && direct_string_clone(e, called.body[0]) &&
           result_symbol_maps_to_name(called.body[0].items[1], called.params[0].name)
}

parameter_field_clone_source :: proc(e: ^Emitter, value: CST_Form, name, field: string) -> bool {
    if value.kind == .String { return true }
    if value.kind == .Symbol { return !cleanup_arg_names_direct_field(value, name, field) }
    // Formatting may refer to other fields but must not invoke arbitrary
    // code, exit early, or read the field that was just deleted.
    head, ok := form_head_symbol_text(value)
    if !ok || value.items[0].local_call || !imported_interop_call_matches(e, head, "core:fmt", "tprintf") { return false }
    for item in value.items[1:] {
        if item.kind != .String && (item.kind != .Symbol || cleanup_arg_names_direct_field(item, name, field)) { return false }
    }
    return true
}

// Only a direct make of the field type with simple bounds establishes a
// fresh native buffer. Calls, allocator expressions and reads through the
// parameter could exit early or refer to the just-deleted descriptor.
parameter_field_fresh_value :: proc(e: ^Emitter, value: CST_Form, name, field, ty: string) -> bool {
    if ty == "string" {
        return parameter_field_clone(e, value) && parameter_field_clone_source(e, value.items[1], name, field)
    }
    if !type_text_is_dynamic_array(ty) && !type_text_is_map(ty) { return false }
    if decl_head_name(value) != "make" || value.items[0].local_call || len(value.items) < 2 { return false }
    made, _, ok := parse_type_text(value.items[1])
    if !ok || made != ty { return false }
    for size in value.items[2:] {
        if size.kind != .Number { return false }
    }
    return true
}

// A binding, capture or store of the pointer can hide writes through a new
// name. Only a direct argument to a visible procedure can be followed.
parameter_field_storage_visible :: proc(
    e: ^Emitter, decl: ^Proc_Decl, forms: []CST_Form, name, field, ty: string, depth := 0,
) -> bool {
    if depth > 32 { return false }
    for form in forms {
        if form.kind == .Symbol {
            base := form
            base.text = strings.trim_suffix(strings.trim_prefix(base.text, "&"), "^")
            if result_symbol_maps_to_name(base, name) ||
               (strings.has_prefix(form.text, "&") && cleanup_arg_names_direct_field(base, name, field)) { return false }
            continue
        }
        if len(form.items) == 0 { continue }
        head, call := form_head_symbol_text(form)
        if !call {
            if !parameter_field_storage_visible(e, decl, form.items[:], name, field, ty, depth+1) { return false }
            continue
        }
        if head == "fn" && result_dependency_name(form, []string{name}) { return false }
        if head == "quote" || head == "quasiquote" { continue }
        if (head == "set!" || head == "mut!" || head == "addr") && len(form.items) >= 2 &&
           cleanup_arg_names_direct_field(form.items[1], name, field) {
            if head != "set!" || len(form.items) != 3 { return false }
            if !parameter_field_fresh_value(e, form.items[2], name, field, ty) &&
               !replacement_moves_local(e, decl, form, ty) { return false }
        }
        seen := false
        for arg, i in form.items[1:] {
            if arg.kind == .Symbol && strings.has_suffix(arg.text, "^") {
                base := arg
                base.text = strings.trim_suffix(base.text, "^")
                if result_symbol_maps_to_name(base, name) && replacement_reader(e, form, i, field) { continue }
            }
            if !result_symbol_maps_to_name(arg, name) {
                if !parameter_field_storage_visible(e, decl, form.items[i+1:i+2], name, field, ty, depth+1) { return false }
                continue
            }
            if seen || form.items[0].local_call || first_keyword_arg_tail_start(form.items[1:]) >= 0 { return false }
            seen = true
            _, called, known := resolve_proc_call_decl(e, head)
            if !known || called == nil || len(called.body) == 0 || i >= len(called.params) ||
               !strings.has_prefix(called.params[i].ty, "^") ||
               !parameter_field_storage_visible(e, called, called.body[:], called.params[i].name, field, ty, depth+1) { return false }
        }
    }
    return true
}

// A batch is safe only as a whole. Each field must be a direct member
// of this pointer and receive fresh, independent storage exactly once.
// Writes can be reordered. A clone could read a different dead member,
// so accept only independent makes and proven moves from fresh locals.
parameter_field_replacements_valid :: proc(
    e: ^Emitter, decl: ^Proc_Decl, group: []CST_Form, param: Param, field, ty: string,
) -> bool {
    if len(group) == 0 { return false }
    if len(group) == 2 {
        write := group[1]
        return len(group[0].items) == 2 && decl_head_name(write) == "set!" &&
               len(write.items) == 3 && cleanup_arg_names_direct_field(write.items[1], param.name, field) &&
               parameter_field_fresh_value(e, write.items[2], param.name, field, ty)
    }
    record, found := find_struct_decl(e, strings.trim_prefix(param.ty, "^"))
    if !found || len(group)/2 > len(record.fields) { return false }
    pending := make([]bool, len(record.fields))
    defer delete(pending)
    for item, i in group {
        write := i >= len(group)/2
        if write {
            if decl_head_name(item) != "set!" || len(item.items) != 3 { return false }
        } else if len(item.items) != 2 { return false }
        matched := false
        for member, index in record.fields {
            if !cleanup_arg_names_direct_field(item.items[1], param.name, member.name) { continue }
            if pending[index] != write || member.ty == "string" { return false }
            if write && !parameter_field_fresh_value(e, item.items[2], param.name, member.name, member.ty) &&
               !replacement_moves_local(e, decl, item, member.ty) { return false }
            pending[index] = !write
            matched = true
            break
        }
        if !matched { return false }
    }
    return true
}

// Deleting through a pointer and immediately installing fresh storage
// leaves the caller responsible for the new value. Require a paired write
// for every direct deletion and reject other writes or unproven cleanups.
procedure_replaces_owned_field :: proc(
    e: ^Emitter, decl: ^Proc_Decl, index: int, field, ty: string, allow_forward := true,
) -> bool {
    param := decl.params[index]
    if param.ownership == .Owned || !strings.has_prefix(param.ty, "^") ||
       strings.contains(field, ".") { return false }
    for sibling, i in decl.params {
        if i != index && sibling.ty == param.ty { return false }
    }
    record_view_dependency(e, decl.name)
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    previous := context.allocator
    context.allocator = context.temp_allocator
    defer context.allocator = previous
    name := param.name
    pointer := fmt.tprintf("%s^", name)
    writes, replacements := 0, 0
    forwarded := false
    for site in parameter_cleanup_sites(e, decl, index) {
        form := site.form
        head := form.items[0].text
        if head == "delete" || cleanup_name_hint(head) {
            for arg, i in form.items[1:] {
                if !cleanup_arg_names_direct_field(arg, name, field) ||
                   (head != "delete" && !argument_may_be_cleanup(e, form, i)) { continue }
                if head != "delete" || !parameter_field_replacements_valid(
                    e, decl, site.replacements, param, field, ty,
                ) { return false }
                replacements += 1
            }
        }
        if (head == "set!" || head == "mut!" || head == "addr") && len(form.items) >= 2 {
            target := form.items[1]
            if result_symbol_maps_to_name(target, name) || result_symbol_maps_to_name(target, pointer) { return false }
            if cleanup_arg_names_direct_field(target, name, field) {
                if head != "set!" { return false }
                writes += 1
            }
        }
        if !call_cleans_parameter_field(e, form, name, field, false, site.depth) { continue }
        // Allow one hop through an unchanged pointer. A value copy or a
        // second argument derived from the same storage is not equivalent.
        if !allow_forward || form.items[0].local_call { return false }
        _, called, known := resolve_proc_call_decl(e, head)
        if !known || called == nil || len(called.params) != len(form.items)-1 ||
           first_keyword_arg_tail_start(form.items[1:]) >= 0 { return false }
        slot := -1
        for arg, i in form.items[1:] {
            if result_symbol_maps_to_name(arg, name) {
                if slot >= 0 { return false }
                slot = i
            } else if result_dependency_name(arg, []string{name}) { return false }
        }
        if slot < 0 || !procedure_replaces_owned_field(e, called, slot, field, ty, false) { return false }
        forwarded = true
    }
    return (replacements > 0 || forwarded) && replacements == writes &&
           parameter_field_storage_visible(e, decl, decl.body[:], name, field, ty)
}

form_definitely_cleans_parameter_field :: proc(
    form: CST_Form,
    parameter_name, field_name: string,
    e: ^Emitter = nil,
    depth: int = 0,
    cache: ^Parameter_Field_Cleanup_Query = nil,
) -> bool {
    if depth > 32 { return false }
    head, ok_head := form_head_symbol_text(form)
    if !ok_head {
        return false
    }
    if head == "delete" || cleanup_name_hint(head) {
        for item, i in form.items[1:] {
            if cleanup_arg_names_direct_field(item, parameter_name, field_name) &&
               (head == "delete" || argument_may_be_cleanup(e, form, i)) {
                return true
            }
        }
    }
    if call_cleans_parameter_field(e, form, parameter_name, field_name, true, depth, cache) {
        return true
    }
    switch head {
    case "defer":
        return forms_definitely_clean_parameter_field(
            form.items[1:],
            parameter_name,
            field_name,
            e, depth+1, cache,
        )
    case "do", "block":
        return forms_definitely_clean_parameter_field(
            form.items[1:],
            parameter_name,
            field_name,
            e, depth+1, cache,
        )
    case "if":
        if len(form.items) != 4 {
            return false
        }
        return form_definitely_cleans_parameter_field(
                   form.items[2],
                   parameter_name,
                   field_name,
                   e, depth+1, cache,
               ) &&
               form_definitely_cleans_parameter_field(
                   form.items[3],
                   parameter_name,
                   field_name,
                   e, depth+1, cache,
               )
    case "let":
        if len(form.items) < 3 {
            return false
        }
        bindings, _, ok_bindings := parse_let_bindings(form.items[1])
        if !ok_bindings {
            return false
        }
        defer delete(bindings)
        mapped_parameter := map_name(parameter_name)
        defer delete(mapped_parameter)
        for binding, i in bindings {
            if returned_record_read(e, bindings[:], i, form.items[2:], mapped_parameter) < 0 &&
               form_definitely_cleans_parameter_field(
                binding.value,
                parameter_name,
                field_name,
                e, depth+1, cache,
            ) {
                return true
            }
            if form_contains_explicit_return(binding.value) {
                return false
            }
            if binding_declares_mapped_name(binding, mapped_parameter) {
                return false
            }
        }
        return forms_definitely_clean_parameter_field(
            form.items[2:],
            parameter_name,
            field_name,
            e, depth+1, cache,
        )
    }
    return false
}

forms_definitely_clean_parameter_field :: proc(
    forms: []CST_Form,
    parameter_name, field_name: string,
    e: ^Emitter = nil,
    depth: int = 0,
    cache: ^Parameter_Field_Cleanup_Query = nil,
) -> bool {
    if depth > 32 { return false }
    for form in forms {
        if form_definitely_cleans_parameter_field(
            form,
            parameter_name,
            field_name,
            e, depth+1, cache,
        ) {
            return true
        }
        if form_contains_explicit_return(form) {
            return false
        }
    }
    return false
}

procedure_definitely_cleans_parameter_field :: proc(
    decl: ^Proc_Decl,
    parameter_index: int,
    field_name: string,
    e: ^Emitter = nil,
    depth: int = 0,
    cache: ^Parameter_Field_Cleanup_Query = nil,
) -> bool {
    if depth > 32 || decl == nil || parameter_index < 0 ||
       parameter_index >= len(decl.params) || field_name == "" {
        return false
    }
    if decl.params[parameter_index].ownership == .Owned {
        return true
    }
    if cache == nil {
        // Lookups may initialize persistent emitter indexes; keep them outside
        // the query scope. All remaining work returns only a boolean fact.
        if e != nil { ensure_emitter_indexes(e) }
        temp_scope := runtime.default_temp_allocator_temp_begin()
        defer runtime.default_temp_allocator_temp_end(temp_scope)
        previous_allocator := context.allocator
        context.allocator = context.temp_allocator
        defer context.allocator = previous_allocator
        query_cache := Parameter_Field_Cleanup_Query{definite = make(map[Parameter_Field_Cleanup_Key]bool)}
        defer delete(query_cache.definite)
        return procedure_definitely_cleans_parameter_field(
            decl, parameter_index, field_name, e, depth, &query_cache,
        )
    }
    key := Parameter_Field_Cleanup_Key{decl, parameter_index, field_name, true, depth}
    if cleaned, found := cache.definite[key]; found { return cleaned }
    cleaned := forms_definitely_clean_parameter_field(
        decl.body[:], decl.params[parameter_index].name, field_name, e, depth+1, cache,
    )
    cache.definite[key] = cleaned
    return cleaned
}

// Record the innermost visible guard while unwinding the successful
// may-clean path. The lookup uses the actual declaration, including when
// a wrapper forwarded a sub-record from another source file.
parameter_cleanup_witness :: proc(
    e: ^Emitter, decl: ^Proc_Decl, site: Parameter_Cleanup_Site, cache: ^Parameter_Field_Cleanup_Query,
) {
    if cache.witness == nil || cache.witness.span.end != 0 || e == nil ||
       site.guard.span.end <= site.guard.span.start { return }
    i, known := e.proc_indices[decl.name]
    if !known || &e.decls[i].proc_decl != decl || site.guard.span.end > len(e.decls[i].source_file) { return }
    cache.witness^ = site.guard
    cache.witness.decl_index = i
}

procedure_may_clean_parameter_field :: proc(
    decl: ^Proc_Decl,
    parameter_index: int,
    field_name: string,
    e: ^Emitter = nil,
    depth: int = 0,
    cache: ^Parameter_Field_Cleanup_Query = nil,
    witness: ^Parameter_Cleanup_Guard = nil,
) -> bool {
    if depth > 32 || decl == nil || parameter_index < 0 ||
       parameter_index >= len(decl.params) || field_name == "" {
        return false
    }
    if decl.params[parameter_index].ownership == .Owned {
        return true
    }
    if cache == nil {
        if e != nil { ensure_emitter_indexes(e) }
        temp_scope := runtime.default_temp_allocator_temp_begin()
        defer runtime.default_temp_allocator_temp_end(temp_scope)
        previous_allocator := context.allocator
        context.allocator = context.temp_allocator
        defer context.allocator = previous_allocator
        query_cache := Parameter_Field_Cleanup_Query{
            visited = make(map[Parameter_Field_Cleanup_Key]int), witness = witness,
        }
        defer delete(query_cache.visited)
        return procedure_may_clean_parameter_field(
            decl, parameter_index, field_name, e, depth, &query_cache,
        )
    }
    // May-clean is a single reachability question. Any successful path
    // ends the entire query. A shorter visit has already searched every
    // continuation available here, or is doing so on the active stack.
    // Revisit if this path leaves more depth for a nested cleanup.
    key := Parameter_Field_Cleanup_Key{decl, parameter_index, field_name, false, 0}
    if previous, seen := cache.visited[key]; seen && previous <= depth { return false }
    cache.visited[key] = depth
    name := decl.params[parameter_index].name
    for site in parameter_cleanup_sites(e, decl, parameter_index) {
        if depth+site.depth > 32 { continue }
        head := site.form.items[0].text
        if head == "delete" || cleanup_name_hint(head) {
            for item, i in site.form.items[1:] {
                if cleanup_arg_names_direct_field(item, name, field_name) &&
                   (head == "delete" || argument_may_be_cleanup(e, site.form, i)) {
                    parameter_cleanup_witness(e, decl, site, cache)
                    return true
                }
            }
        }
        if len(site.let_items) > 0 {
            bindings, _, ok := parse_let_bindings(site.let_items[1])
            defer delete(bindings)
            if ok && returned_record_read(e, bindings[:], site.binding_index, site.let_items[2:], name) >= 0 {
                continue
            }
        }
        if call_cleans_parameter_field(e, site.form, name, field_name, false, depth+site.depth, cache) {
            parameter_cleanup_witness(e, decl, site, cache)
            return true
        }
    }
    return false
}

form_is_delete_of_name :: proc(e: ^Emitter, form: CST_Form, name: string) -> bool {
    head, ok := form_head_symbol_text(form)
    if !ok {
        return false
    }
    if head == "delete" && len(form.items) == 2 && form.items[1].kind == .Symbol {
        return map_name(form.items[1].text) == name
    }
    if cleanup_name_hint(head) {
        for item, i in form.items[1:] {
            if cleanup_arg_names_value(item, name) && argument_may_be_cleanup(e, form, i) {
                return true
            }
        }
    }
    if head == "defer" {
        for item in form.items[1:] {
            if form_is_delete_of_name(e, item, name) {
                return true
            }
        }
    }
    return false
}

body_deletes_name :: proc(e: ^Emitter, forms: []CST_Form, name: string) -> bool {
    for form in forms {
        if form_contains_delete_of_name(e, form, name) {
            return true
        }
    }
    return false
}

form_assigns_name :: proc(form: CST_Form, name: string) -> bool {
    if form.kind != .List &&
       form.kind != .Vector &&
       form.kind != .Brace &&
       form.kind != .Set {
        return false
    }
    if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
        head := form.items[0].text
        if head == "fn" || head == "quote" || head == "quasiquote" {
            return false
        }
        mutation_arity_matches :=
            ((head == "set!" || head == "mut!") &&
             len(form.items) == (3 if head == "set!" else 4)) ||
            ((head == "inc!" || head == "dec!" ||
              head == "toggle!" || head == "negate!") &&
             len(form.items) == 2)
        if mutation_arity_matches && form.items[1].kind == .Symbol {
            target := map_name(form.items[1].text)
            matches := target == name
            delete(target)
            if matches {
                return true
            }
        }
    }
    for item in form.items {
        if form_assigns_name(item, name) {
            return true
        }
    }
    return false
}

body_assigns_name :: proc(forms: []CST_Form, name: string) -> bool {
    for form in forms {
        if form_assigns_name(form, name) {
            return true
        }
    }
    return false
}

form_may_mutate_name :: proc(form: CST_Form, name: string) -> bool {
    if form_assigns_name(form, name) {
        return true
    }
    if form.kind != .List &&
       form.kind != .Vector &&
       form.kind != .Brace &&
       form.kind != .Set {
        return false
    }
    if form.kind == .List && len(form.items) > 0 &&
       form.items[0].kind == .Symbol {
        head := form.items[0].text
        if head == "fn" || head == "quote" || head == "quasiquote" {
            return false
        }
        if head == "addr" && len(form.items) == 2 &&
           form.items[1].kind == .Symbol {
            target := map_name(form.items[1].text)
            matches := target == name
            delete(target)
            if matches {
                return true
            }
        }
    }
    for item in form.items {
        if form_may_mutate_name(item, name) {
            return true
        }
    }
    return false
}

body_may_mutate_name :: proc(forms: []CST_Form, name: string) -> bool {
    for form in forms {
        if form_may_mutate_name(form, name) {
            return true
        }
    }
    return false
}

later_bindings_transfer_name :: proc(
    e: ^Emitter,
    bindings: []Binding,
    binding_index: int,
    name: string,
) -> bool {
    for later_index := binding_index + 1; later_index < len(bindings); later_index += 1 {
        later := bindings[later_index]
        if form_transfers_owned_name(e, later.value, name, false) ||
           composite_literal_transfers_owned_name(e, later.value, name) {
            return true
        }
        if binding_declares_mapped_name(later, name) {
            return false
        }
    }
    return false
}

form_contains_delete_of_name :: proc(e: ^Emitter, form: CST_Form, name: string) -> bool {
    if form_is_delete_of_name(e, form, name) {
        return true
    }
    if form.kind != .List &&
       form.kind != .Vector &&
       form.kind != .Brace &&
       form.kind != .Set {
        return false
    }
    if form.kind == .List &&
       len(form.items) > 0 &&
       form.items[0].kind == .Symbol &&
       (form.items[0].text == "fn" ||
        form.items[0].text == "quote" ||
        form.items[0].text == "quasiquote") {
        return false
    }
    for item in form.items {
        if form_contains_delete_of_name(e, item, name) {
            return true
        }
    }
    return false
}

borrow_source_type :: proc(e: ^Emitter, ty, param: string) -> bool {
    if type_text_can_borrow_return_from_param(ty, native_array_type(e, param)) { return true }
    if type_text_is_string(ty) && param == "Data" { return true }
    if !type_text_is_slice(ty) { return false }
    if record, found := find_struct_decl(e, param); found {
        for field in record.fields { if type_text_is_slice(field.ty) { return true } }
    }
    return false
}

// Preserve all compatible origins until the callee's return paths prove
// otherwise. The first slice in the signature may only supply a bound.
// Positions here refer to the actual call, including named arguments.
borrowed_call_arguments :: proc(e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form, result_index := -1) -> []CST_Form {
    ty, known := borrowed_return_type_text(e, decl.returns)
    if result_index >= 0 {
        ty = result_dependency_type(decl, result_index)
        known = type_text_is_slice(ty) || type_text_is_string(ty)
    }
    if !known || len(args) == 0 { return nil }
    params := selected_arguments(decl, args, e)
    first, multiple := -1, false
    for _, i in args {
        index, found := call_parameter_index(params, i)
        if !found || !borrow_source_type(e, ty, decl.params[index].ty) { continue }
        if first >= 0 { multiple = true; break }
        first = i
    }
    if first < 0 { return nil }
    // Managed Data follows the retain/release contract. Its dependency
    // query intentionally treats a retained result as independent.
    if ty == "Data" || (!multiple && result_index < 0) { return args[first:first+1] }
    // An opaque call can still alias its input. Drop only a proven
    // independent candidate, never an uncertain one.
    result := make([dynamic]CST_Form, context.temp_allocator)
    for arg, i in args {
        index, found := call_parameter_index(params, i)
        if !found || !borrow_source_type(e, ty, decl.params[index].ty) { continue }
        if len(decl.params) > 64 { append(&result, arg); continue }
        query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State), projected = true}
        defer delete(query.states)
        for slot in 0..<result_dependency_count(decl) {
            if result_index >= 0 && slot != result_index { continue }
            if native_array_type(e, result_dependency_type(decl, slot)) != ty { continue }
            if result_dependency_proc(e, decl, slot, u64(1) << uint(index), &query, 0) || query.uncertain {
                append(&result, arg)
                break
            }
        }
    }
    return result[:]
}

form_borrow_owner_args :: proc(form: CST_Form, e: ^Emitter = nil) -> []CST_Form {
    if form.kind != .List || len(form.items) < 2 || form.items[0].kind != .Symbol || form.items[0].local_call { return nil }
    if native_split_projection(e, form) { return form.items[1].items[1:2] }
    if decl, ok := proc_decl_borrowed_view_decl(e, form.items[0].text); ok {
        return borrowed_call_arguments(e, decl, form.items[1:])
    }
    if form_is_borrowed_interop_view_result(e, form) { return form.items[1:2] }
    return nil
}

form_direct_borrow_owner_name :: proc(form: CST_Form, e: ^Emitter = nil) -> (string, bool) {
    owners := form_borrow_owner_args(form, e)
    if len(owners) != 1 || owners[0].kind != .Symbol { return "", false }
    return map_name(owners[0].text), true
}

// Only native append stores its trailing arguments and preserves
// ownership of the destination. A shadowing procedure has its own contract.
form_is_native_append :: proc(e: ^Emitter, form: CST_Form) -> bool {
    head, ok := form_head_symbol_text(form)
    if !ok { return false }
    if head == "kvist.append" { return true }
    return head == "append" && native_call_is_unshadowed(e, form.items[0])
}

native_call_is_unshadowed :: proc(e: ^Emitter, head: CST_Form, check_raw_decls := false) -> bool {
    if head.local_call { return false }
    if e == nil { return true }
    name := escaped_odin_keyword(head.text)
    if name == "" { name = head.text }
    if _, local := lookup_local_type(e, name); local { return false }
    ensure_emitter_indexes(e)
    _, declared := e.decl_indices[name]
    if declared { return false }
    if !check_raw_decls { return true }
    // Raw Odin declarations do not appear in the Kvist declaration index.
    for decl in e.decls {
        if decl.kind != .Raw || !strings.contains(decl.raw_text, head.text) { continue }
        names := collect_raw_odin_decl_names_from_source(strings.trim_space(decl.raw_text))
        defer delete_string_slice(&names)
        if contains_text(names[:], head.text) { return false }
    }
    return true
}

// The reader preserves omitted bounds in attached syntax. Only a full
// view can carry the original allocation's deletion duty to the caller.
native_slice_is_complete :: proc(form: CST_Form) -> bool {
    if is_symbol(form.items[0], "__kvist_slice") {
        if len(form.items) != 4 || !form_is_omitted_slice_bound(form.items[3]) { return false }
        if form_is_omitted_slice_bound(form.items[2]) { return true }
    } else {
        if len(form.items) == 2 { return true }
        if len(form.items) != 3 { return false }
    }
    return form.items[2].kind == .Number && form.items[2].text == "0"
}

// Follow only values carried by a result, rather than treating every nested
// argument as escaping. Bound procedure recursion, including wrapper cycles.
native_result_carries_name :: proc(e: ^Emitter, form: CST_Form, name: string, depth := 0) -> bool {
    if depth > 24 || !form_mentions_binding_name(form, name) { return false }
    if form.kind == .Symbol {
        mapped := map_name(form.text)
        defer delete(mapped)
        return mapped == name
    }
    head, known := form_head_symbol_text(form)
    if !known { return false }
    switch head {
    case "slice", "odin-slice", "__kvist_slice":
        return native_slice_is_complete(form) && native_result_carries_name(e, form.items[1], name, depth+1)
    case "return", "do", "block":
        return len(form.items) > 1 && native_result_carries_name(e, form.items[len(form.items)-1], name, depth+1)
    case "if":
        return len(form.items) == 4 &&
            native_result_carries_name(e, form.items[2], name, depth+1) &&
            native_result_carries_name(e, form.items[3], name, depth+1)
    case "let":
        if len(form.items) < 3 { return false }
        bindings, _, parsed := parse_let_bindings(form.items[1])
        if !parsed { return false }
        defer delete(bindings)
        names := make([dynamic]string)
        append(&names, strings.clone(name))
        defer { for local in names { delete(local) }; delete(names) }
        for binding in bindings {
            carries := false
            for local in names {
                if native_result_carries_name(e, binding.value, local, depth+1) { carries = true; break }
            }
            for index := len(names)-1; index >= 0; index -= 1 {
                if binding_declares_mapped_name(binding, names[index]) {
                    delete(names[index]); ordered_remove(&names, index)
                }
            }
            if carries && !binding.is_destructure && !binding.is_result_binding {
                append(&names, strings.clone(binding.name))
            }
        }
        for local in names {
            if native_result_carries_name(e, form.items[len(form.items)-1], local, depth+1) { return true }
        }
        return false
    }
    constructor := form_is_struct_or_union_constructor(e, form)
    _, called, resolved := resolve_proc_call_decl(e, head)
    args := form.items[1:]
    params := selected_arguments(called, args, e)
    for arg, index in args {
        // Prove that this argument carries the source before traversing its
        // callee. Most arguments do not; exploring them grows exponentially
        // through large wrapper graphs.
        if !native_result_carries_name(e, arg, name, depth+1) { continue }
        if constructor {
            field, found := ownership_ir_struct_field_for_call_arg(e, form, index+1)
            if !found || type_text_has_data_lifecycle(e, field.ty) { continue }
            _, nested_struct := find_struct_decl(e, field.ty)
            if !nested_struct && !ownership_type_has_destructor(e, field.ty) { continue }
        } else {
            if !resolved || called == nil || len(called.body) == 0 { continue }
            parameter, found := call_parameter_index(params, index)
            if !found || type_text_has_data_lifecycle(e, called.params[parameter].ty) { continue }
            if !native_result_carries_name(e, called.body[len(called.body)-1], called.params[parameter].name, depth+1) { continue }
        }
        return true
    }
    return false
}

proc_decl_transfers_param_in_result :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, param_index: int) -> bool {
    if proc_decl == nil ||
       param_index < 0 ||
       param_index >= len(proc_decl.params) ||
       len(proc_decl.body) == 0 {
        return false
    }
    // Sharing a Data payload is not consumption: managed returns retain a
    // borrowed input at the public return boundary. Explicit consuming
    // parameters are handled separately by the caller.
    param := proc_decl.params[param_index]
    if type_text_has_data_lifecycle(e, param.ty) || parameter_returns_view(param) {
        return false
    }
    // A borrowed slice aliases storage. Keeping its descriptor does not
    // transfer the caller's dynamic array or its deletion obligation.
    if proc_decl.returns.kind == .Single && type_text_is_slice(proc_decl.returns.single_ty) &&
       proc_decl.borrows_result { return false }
    // Following a forwarded parameter may specialize another generic call.
    // Resolve its arguments against this declaration, even if the caller
    // happens to have a different local with the same name.
    scoped := CORE_COLLECTIONS && e != nil
    if scoped {
        push_local_type_scope(e)
        for p in proc_decl.params { bind_local_type(e, extension_type_name(p.name), p.ty, p.ownership) }
    }
    defer if scoped { pop_local_type_scope(e) }
    name := map_name(proc_decl.params[param_index].name)
    defer delete(name)
    final := proc_decl.body[len(proc_decl.body)-1]
    // A borrowed identity copies the array descriptor, including its
    // pointer. The caller remains responsible for the original allocation.
    if param.ownership != .Owned && proc_decl.returns.kind == .Single &&
       type_text_is_dynamic_array(native_array_type(e, param.ty)) &&
       result_symbol_maps_to_name(final, name) &&
       borrowed_source_param_tracked(e, final, proc_decl.returns.single_ty, proc_decl.params[:]) {
        return false
    }
    if form_transfers_owned_name(e, final, name, true) {
        return !record_forward_can_be_skipped(e, proc_decl.body[:], param)
    }
    // Refine container adoption through wrappers. Borrowed text and native
    // aggregate siblings retain their existing parameter contracts.
    ty := proc_decl.params[param_index].ty
    return (type_text_is_dynamic_array(ty) || type_text_is_slice(ty) || type_text_is_map(ty)) &&
           native_result_carries_name(e, final, name)
}

call_arg_targets_owned_param :: proc(e: ^Emitter, form: CST_Form, arg_index: int) -> bool {
    if e == nil ||
       form.kind != .List ||
       len(form.items) == 0 ||
       form.items[0].kind != .Symbol ||
       arg_index <= 0 {
        return false
    }
    _, proc_decl, ok_proc := resolve_call_with_args(e, form.items[0].text, form.items[1:])
    if !ok_proc || proc_decl == nil {
        return false
    }
    if concrete, specialized := managed_proc_specialization_for_args(e, proc_decl, form.items[1:]); specialized {
        proc_decl = concrete
    }
    arg := call_argument(selected_arguments(proc_decl, form.items[1:], e), arg_index-1)
    return arg.decl != nil && arg.decl.params[arg.slot].ownership == .Owned
}

ownership_overload_accepts_known_data_args :: proc(e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form) -> bool {
    for arg, index in args {
        if index >= len(decl.params) { return false }
        actual, known := obvious_form_type(e, arg)
        if !known || !type_text_is_managed_value(e, actual) { continue }
        expected := decl.params[index].ty
        if type_text_is_managed_value(e, expected) { continue }
        // Unknown/generic types and unions stay conservative. Concrete native
        // structs, collections, enums, and scalars cannot receive shared Data.
        _, native_struct := find_struct_decl(e, expected)
        _, native_enum := find_enum_decl(e, expected)
        if native_struct || native_enum || type_text_is_map(expected) ||
           type_text_is_dynamic_array(expected) || type_text_is_slice_or_fixed_array(expected) ||
           is_numeric_scalar_type(expected) || expected == "bool" ||
           expected == "string" || expected == "keyword" {
            return false
        }
    }
    return true
}

call_arg_transfers_owned_result :: proc(e: ^Emitter, form: CST_Form, arg_index: int) -> bool {
    if e == nil ||
       form.kind != .List ||
       len(form.items) == 0 ||
       form.items[0].kind != .Symbol ||
       arg_index <= 0 {
        return false
    }
    if form.items[0].local_call { return false }
    name, proc_decl, result_slot := resolve_source_call(e, form.items[0].text, form.items[1:])
    if result_slot != 0 && arg_index != result_slot { return false }
    if proc_decl != nil {
        if concrete, specialized := managed_proc_specialization_for_args(e, proc_decl, form.items[1:]); specialized {
            proc_decl = concrete
        }
        arg := call_argument(selected_arguments(proc_decl, form.items[1:], e), arg_index-1)
        if arg.decl != nil && arg.decl.params[arg.slot].ownership == .Owned {
            return true
        }
        if arg_ty, known := obvious_form_type(e, form.items[arg_index]);
           known && type_text_has_data_lifecycle(e, arg_ty) {
            return false
        }
        if fresh_string_constructor_field(e, form, proc_decl, arg_index) != nil { return true }
        // A named unary argument occupies the second source slot. Its
        // temporary must survive the call just as a positional one does.
        if result_slot == 2 {
            if _, forwarded := forwarded_native_buffer(e, form); forwarded { return true }
        }
        return arg.decl != nil && proc_decl_transfers_param_in_result(e, arg.decl, arg.slot)
    }
    overload_decl, ok_overload := find_overload_decl(e, name)
    if !ok_overload {
        return false
    }
    param_index := arg_index-1
    applicable := 0
    for member in overload_decl.overload_members {
        member_decl, ok_member := find_proc_decl(e, member)
        if !ok_member ||
           !proc_accepts_positional_arg_count(member_decl, len(form.items)-1) ||
           param_index >= len(member_decl.params) {
            continue
        }
        if concrete, specialized := managed_proc_specialization_for_args(e, member_decl, form.items[1:]); specialized {
            member_decl = concrete
        }
        if !ownership_overload_accepts_known_data_args(e, member_decl, form.items[1:]) {
            continue
        }
        applicable += 1
        if member_decl.params[param_index].ownership != .Owned {
            if arg_ty, known := obvious_form_type(e, form.items[arg_index]);
               known && type_text_has_data_lifecycle(e, arg_ty) {
                return false
            }
        }
        if member_decl.params[param_index].ownership != .Owned &&
           !proc_decl_transfers_param_in_result(e, member_decl, param_index) {
            return false
        }
    }
    return applicable > 0
}

binding_declares_mapped_name :: proc(binding: Binding, name: string) -> bool {
    names: [dynamic]string
    defer delete(names)
    binding_declared_names_append(binding, &names)
    return binding_names_contain(names[:], name)
}

let_scope_transfers_owned_name :: proc(
    e: ^Emitter,
    bindings: []Binding,
    body: []CST_Form,
    name: string,
    can_transfer_final: bool, can_transfer_return := true,
) -> bool {
    for binding, binding_index in bindings {
        // A binding value is evaluated before its target enters scope, so an
        // explicit delete or return here still refers to the outer binding.
        // A bare final symbol only moves into the new local and is not, by
        // itself, proof that the value is eventually cleaned up.
        if form_transfers_owned_name(e, binding.value, name, false, can_transfer_return) &&
           returned_record_read(e, bindings, binding_index, body, name) < 0 {
            return true
        }
        if !binding.is_destructure && binding.name != "" &&
           binding.value.kind == .Symbol {
            source_name := map_name(binding.value.text)
            aliases_name := source_name == name
            delete(source_name)
            if aliases_name && let_scope_transfers_owned_name(
                e,
                bindings[binding_index+1:],
                body,
                binding.name,
                can_transfer_final, can_transfer_return,
            ) {
                return true
            }
        }
        if binding_declares_mapped_name(binding, name) {
            return false
        }
    }
    return body_deletes_or_returns_name(e, body, name, can_transfer_final, can_transfer_return)
}

type_case_transfers_owned_name :: proc(
    e: ^Emitter, form: CST_Form, name: string,
    can_transfer_final, can_transfer_return: bool,
) -> bool {
    if len(form.items) < 5 || len(form.items)%2 == 0 {
        return false
    }
    for i := 2; i < len(form.items)-1; i += 2 {
        _, binding, ignored, _, ok_pattern :=
            case_type_payload_pattern(form.items[i])
        if !ok_pattern || (!ignored && binding == name) {
            return false
        }
        if !form_transfers_owned_name(e, form.items[i+1], name, can_transfer_final, can_transfer_return) {
            return false
        }
    }
    return form_transfers_owned_name(
        e,
        form.items[len(form.items)-1],
        name,
        can_transfer_final, can_transfer_return,
    )
}

// A local owner can move through an explicit return from any position.
// Parameter inference can still track actual consumption without assuming
// that a returned view owns its backing storage.
form_transfers_owned_name :: proc(
    e: ^Emitter, form: CST_Form, name: string,
    can_transfer_final: bool, can_transfer_return := true,
) -> bool {
    if form_is_delete_of_name(e, form, name) {
        return true
    }

    head, ok := form_head_symbol_text(form)
    if ok && head == "return" && can_transfer_return {
        for item in form.items[1:] {
            if item.kind == .Symbol && map_name(item.text) == name {
                return true
            }
            if composite_literal_transfers_owned_name(e, item, name) {
                return true
            }
        }
    }

    if ok && form_is_native_append(e, form) {
        for item in form.items[2:] {
            if item.kind == .Symbol && map_name(item.text) == name {
                return true
            }
        }
    }

    if ok && e != nil {
        for item, item_index in form.items[1:] {
            if item.kind == .Symbol &&
               map_name(item.text) == name &&
               call_arg_targets_owned_param(e, form, item_index+1) {
                return true
            }
        }
    }

    if ok && head == "let" && len(form.items) >= 3 {
        bindings, _, ok_bindings := parse_let_bindings(form.items[1])
        if !ok_bindings {
            return false
        }
        defer delete(bindings)
        return let_scope_transfers_owned_name(
            e,
            bindings[:],
            form.items[2:],
            name,
            can_transfer_final, can_transfer_return,
        )
    }

    if ok && head == "do" && len(form.items) >= 2 {
        return body_deletes_or_returns_name(e, form.items[1:], name, can_transfer_final, can_transfer_return)
    }

    if ok && head == "if" {
        if len(form.items) < 4 {
            return false
        }
        return form_transfers_owned_name(e, form.items[2], name, can_transfer_final, can_transfer_return) &&
            form_transfers_owned_name(e, form.items[3], name, can_transfer_final, can_transfer_return)
    }

    if ok && head == "type-case" {
        return type_case_transfers_owned_name(e, form, name, can_transfer_final, can_transfer_return)
    }

    if ok && head == "match" {
        if len(form.items) < 4 {
            return false
        }
        for i := 2; i+1 < len(form.items); i += 2 {
            names: [dynamic]string
            _, ok_pattern := validate_match_pattern(form.items[i], &names)
            shadows_name := binding_names_contain(names[:], name)
            delete(names)
            if !ok_pattern || shadows_name {
                return false
            }
            if !form_transfers_owned_name(e, form.items[i+1], name, can_transfer_final, can_transfer_return) {
                return false
            }
        }
        return true
    }

    if can_transfer_final && form.kind == .Symbol && map_name(form.text) == name {
        return true
    }

    if can_transfer_final && composite_literal_transfers_owned_name(e, form, name) {
        return true
    }

    return false
}

body_deletes_or_returns_name :: proc(
    e: ^Emitter, forms: []CST_Form, name: string,
    can_transfer_final: bool, can_transfer_return := true,
) -> bool {
    for form, idx in forms {
        if form_transfers_owned_name(e, form, name, can_transfer_final && idx == len(forms)-1, can_transfer_return) {
            return true
        }
    }
    return false
}

// Data aliases and returns acquire independent references. Only destruction
// or an actually consuming call transfers a borrowed managed parameter.
body_consumes_data_parameter :: proc(e: ^Emitter, forms: []CST_Form, name: string) -> bool {
    for form in forms {
        if form.kind != .List || len(form.items) == 0 { continue }
        head, known := form_head_symbol_text(form)
        if !known || head == "quote" || head == "quasiquote" || head == "fn" { continue }
        if form_is_delete_of_name(e, form, name) { return true }
        if head == "let" && len(form.items) >= 3 {
            bindings, _, parsed := parse_let_bindings(form.items[1])
            if !parsed { continue }
            shadowed := false
            for binding in bindings {
                if body_consumes_data_parameter(e, []CST_Form{binding.value}, name) {
                    delete(bindings)
                    return true
                }
                if binding_declares_mapped_name(binding, name) { shadowed = true; break }
            }
            delete(bindings)
            if !shadowed && body_consumes_data_parameter(e, form.items[2:], name) { return true }
            continue
        }
        for item, idx in form.items[1:] {
            if item.kind == .Symbol && map_name(item.text) == name &&
               call_arg_targets_owned_param(e, form, idx+1) {
                return true
            }
        }
        if body_consumes_data_parameter(e, form.items[1:], name) { return true }
    }
    return false
}

form_all_explicit_managed_returns_owned :: proc(
    e: ^Emitter,
    form: CST_Form,
    return_ty: string,
    depth: int = 0,
) -> bool {
    if depth > 16 || form.kind != .List || len(form.items) == 0 {
        return true
    }
    if form.items[0].kind == .Symbol {
        switch form.items[0].text {
        case "return":
            if len(form.items) != 2 {
                return false
            }
            return form_produces_owned_managed_type(e, form.items[1], return_ty)
        case "fn", "quote", "quasiquote":
            return true
        }
    }
    for item in form.items[1:] {
        if !form_all_explicit_managed_returns_owned(e, item, return_ty, depth+1) {
            return false
        }
    }
    return true
}

proc_decl_infers_owned_managed_result :: proc(e: ^Emitter, proc_decl: ^Proc_Decl) -> bool {
    if proc_decl == nil || len(proc_decl.body) == 0 {
        return false
    }
    return_ty := ""
    ok_return_ty := false
    if proc_decl.returns.kind == .Single {
        return_ty = proc_decl.returns.single_ty
        ok_return_ty = true
    } else if proc_decl.returns.kind == .Named && len(proc_decl.returns.named) == 1 {
        return_ty = proc_decl.returns.named[0].ty
        ok_return_ty = true
    }
    if !ok_return_ty || !type_text_has_managed_lifecycle(e, return_ty) {
        return false
    }
    if !form_produces_owned_managed_type(
        e,
        proc_decl.body[len(proc_decl.body)-1],
        return_ty,
    ) {
        return false
    }
    for form in proc_decl.body {
        if !form_all_explicit_managed_returns_owned(e, form, return_ty) {
            return false
        }
    }
    return true
}

owned_result_field_indices_equal :: proc(left, right: []int) -> bool {
    if len(left) != len(right) {
        return false
    }
    for value, index in left {
        if value != right[index] {
            return false
        }
    }
    return true
}

Aggregate_Result_Local_Field :: struct {
    name:        string,
    field_index: int,
}

aggregate_result_local_remove :: proc(
    name: string,
    known_names: ^[dynamic]string,
    fields: ^[dynamic]Aggregate_Result_Local_Field,
    uncertain_names: ^[dynamic]string,
) {
    for i := len(known_names[:]) - 1; i >= 0; i -= 1 {
        if known_names[i] == name {
            ordered_remove(known_names, i)
        }
    }
    for i := len(fields[:]) - 1; i >= 0; i -= 1 {
        if fields[i].name == name {
            ordered_remove(fields, i)
        }
    }
    for i := len(uncertain_names[:]) - 1; i >= 0; i -= 1 {
        if uncertain_names[i] == name {
            ordered_remove(uncertain_names, i)
        }
    }
}

aggregate_result_local_set :: proc(
    name: string,
    owned_fields: []int,
    known, uncertain: bool,
    known_names: ^[dynamic]string,
    fields: ^[dynamic]Aggregate_Result_Local_Field,
    uncertain_names: ^[dynamic]string,
) {
    if name == "" {
        return
    }
    aggregate_result_local_remove(
        name,
        known_names,
        fields,
        uncertain_names,
    )
    if known {
        append(known_names, name)
        for field_index in owned_fields {
            append(
                fields,
                Aggregate_Result_Local_Field{
                    name = name,
                    field_index = field_index,
                },
            )
        }
    } else if uncertain {
        append(uncertain_names, name)
    }
}

aggregate_result_local_has_owned_fields :: proc(
    name: string,
    fields: []Aggregate_Result_Local_Field,
) -> bool {
    for field in fields {
        if field.name == name {
            return true
        }
    }
    return false
}

aggregate_result_name_use_is_unsafe :: proc(
    e: ^Emitter,
    form: CST_Form,
    name: string,
) -> bool {
    return form_assigns_name(form, name) ||
           form_contains_delete_of_name(e, form, name) ||
           form_transfers_owned_name(e, form, name, false) ||
           composite_literal_transfers_owned_name(e, form, name) ||
           body_contains_result_capture([]CST_Form{form}, name)
}

aggregate_result_tail_context_use_is_unsafe :: proc(
    e: ^Emitter,
    form: CST_Form,
    name: string,
    depth: int = 0,
) -> bool {
    if depth > 16 || form.kind == .Symbol {
        return false
    }
    if form.kind == .Vector || form.kind == .Set {
        for item in form.items {
            if aggregate_result_tail_context_use_is_unsafe(
                e,
                item,
                name,
                depth+1,
            ) {
                return true
            }
        }
        return false
    }
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return aggregate_result_name_use_is_unsafe(e, form, name)
    }
    switch form.items[0].text {
    case "return":
        if len(form.items) != 2 {
            return aggregate_result_name_use_is_unsafe(e, form, name)
        }
        return aggregate_result_tail_context_use_is_unsafe(
            e,
            form.items[1],
            name,
            depth+1,
        )
    case "do", "block":
        return aggregate_result_body_before_return_use_is_unsafe(
            e,
            form.items[1:],
            name,
            depth+1,
        )
    case "if":
        if len(form.items) != 4 ||
           aggregate_result_name_use_is_unsafe(e, form.items[1], name) {
            return true
        }
        return aggregate_result_tail_context_use_is_unsafe(
                   e,
                   form.items[2],
                   name,
                   depth+1,
               ) ||
               aggregate_result_tail_context_use_is_unsafe(
                   e,
                   form.items[3],
                   name,
                   depth+1,
               )
    case "let":
        if len(form.items) < 3 {
            return true
        }
        bindings, _, ok_bindings := parse_let_bindings(form.items[1])
        if !ok_bindings {
            return true
        }
        defer delete(bindings)
        for binding in bindings {
            if aggregate_result_name_use_is_unsafe(
                e,
                binding.value,
                name,
            ) {
                return true
            }
        }
        return aggregate_result_body_before_return_use_is_unsafe(
            e,
            form.items[2:],
            name,
            depth+1,
        )
    }
    return aggregate_result_name_use_is_unsafe(e, form, name)
}

aggregate_result_body_before_return_use_is_unsafe :: proc(
    e: ^Emitter,
    body: []CST_Form,
    name: string,
    depth: int = 0,
) -> bool {
    if depth > 16 || len(body) == 0 {
        return depth > 16
    }
    for form in body[:len(body)-1] {
        if aggregate_result_name_use_is_unsafe(e, form, name) {
            return true
        }
    }
    return aggregate_result_tail_context_use_is_unsafe(
        e,
        body[len(body)-1],
        name,
        depth+1,
    )
}

aggregate_result_local_use_is_unsafe :: proc(
    e: ^Emitter,
    form: CST_Form,
    name: string,
    return_struct: ^Struct_Decl,
    fields: []Aggregate_Result_Local_Field,
) -> bool {
    if aggregate_result_name_use_is_unsafe(e, form, name) {
        return true
    }
    for field in fields {
        if field.name != name || field.field_index < 0 ||
           field.field_index >= len(return_struct.fields) {
            continue
        }
        place_name := fmt.tprintf(
            "%s.%s",
            name,
            return_struct.fields[field.field_index].name,
        )
        unsafe := aggregate_result_name_use_is_unsafe(
            e,
            form,
            place_name,
        )
        delete(place_name)
        if unsafe {
            return true
        }
    }
    return false
}

aggregate_result_value_is_owned :: proc(
    e: ^Emitter,
    form: CST_Form,
    owned_names: []string,
) -> bool {
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        return string_slice_contains_name(owned_names, name)
    }
    if form.kind == .List && len(form.items) > 0 &&
       form.items[0].kind == .Symbol {
        head := form.items[0].text
        if head == "if" && len(form.items) == 4 {
            return aggregate_result_value_is_owned(
                       e,
                       form.items[2],
                       owned_names,
                   ) &&
                   aggregate_result_value_is_owned(
                       e,
                       form.items[3],
                       owned_names,
                   )
        }
        if (head == "do" || head == "block") && len(form.items) >= 2 {
            return aggregate_result_value_is_owned(
                e,
                form.items[len(form.items)-1],
                owned_names,
            )
        }
    }
    lifecycle, known_lifecycle := infer_result_lifecycle(e, form, 0, 1)
    if known_lifecycle {
        owned := result_lifecycle_is_owned(lifecycle)
        result_lifecycle_delete(&lifecycle)
        if owned {
            return true
        }
    } else {
        result_lifecycle_delete(&lifecycle)
    }
    return form_produces_owned_value(form, e)
}

ownership_type_contains_automatic_native_delete :: proc(
    e: ^Emitter,
    ty: string,
    depth := 0,
) -> bool {
    if type_supports_automatic_native_delete(ty) {
        return true
    }
    if depth > 16 {
        return false
    }
    struct_decl, ok_struct := find_struct_decl(e, strings.trim_space(ty))
    if !ok_struct || type_text_has_managed_lifecycle(e, struct_decl.name) {
        return false
    }
    for field in struct_decl.fields {
        if ownership_type_contains_automatic_native_delete(
            e,
            field.ty,
            depth+1,
        ) {
            return true
        }
    }
    return false
}

append_automatic_native_delete_leaf_names :: proc(
    e: ^Emitter,
    ty, prefix: string,
    names: ^[dynamic]string,
    depth := 0,
) {
    if names == nil || prefix == "" || depth > 16 {
        return
    }
    if type_supports_automatic_native_delete(ty) {
        append(names, strings.clone(prefix))
        return
    }
    if e == nil {
        return
    }
    struct_decl, ok_struct := find_struct_decl(e, strings.trim_space(ty))
    if !ok_struct || type_text_has_managed_lifecycle(e, struct_decl.name) {
        return
    }
    for field in struct_decl.fields {
        field_name := fmt.tprintf("%s.%s", prefix, field.name)
        append_automatic_native_delete_leaf_names(
            e,
            field.ty,
            field_name,
            names,
            depth+1,
        )
        delete(field_name)
    }
}

proc_parameter_transfers_all_owned_leaves :: proc(
    e: ^Emitter,
    proc_decl: ^Proc_Decl,
    parameter_index: int,
) -> bool {
    if e == nil || proc_decl == nil || parameter_index < 0 ||
       parameter_index >= len(proc_decl.params) {
        return false
    }
    param := proc_decl.params[parameter_index]
    if type_supports_automatic_native_delete(param.ty) {
        return false
    }
    leaf_names: [dynamic]string
    defer {
        for name in leaf_names {
            delete(name)
        }
        delete(leaf_names)
    }
    append_automatic_native_delete_leaf_names(
        e,
        param.ty,
        param.name,
        &leaf_names,
    )
    if len(leaf_names) == 0 {
        return false
    }
    for form in proc_decl.body {
        if form_contains_explicit_return(form) {
            return false
        }
    }
    for name in leaf_names {
        if !body_deletes_or_returns_name(
            e,
            proc_decl.body[:],
            name,
            true,
        ) {
            return false
        }
    }
    return true
}

aggregate_result_value_contains_owned_for_type :: proc(
    e: ^Emitter,
    form: CST_Form,
    ty: string,
    owned_names: []string,
    depth := 0,
) -> bool {
    if depth > 16 {
        return false
    }
    if type_supports_automatic_native_delete(ty) {
        // A directly constructed slice owns its buffer. A slice expression
        // can be an interior view, and an explicit allocator may require a
        // different release. Neither is covered by this proof.
        if type_text_is_slice(ty) && decl_head_name(form) == "make" && len(form.items) == 3 {
            made, _, parsed := parse_type_text(form.items[1])
            defer delete(made)
            return parsed && made == ty
        }
        return aggregate_result_value_is_owned(e, form, owned_names)
    }
    struct_decl, ok_struct := find_struct_decl(e, strings.trim_space(ty))
    if !ok_struct || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    head := map_name(form.items[0].text)
    defer delete(head)
    if head != struct_decl.name {
        if _, called_proc, ok_proc := resolve_proc_call_decl(
            e,
            form.items[0].text,
        ); ok_proc && called_proc != nil {
            called_struct, ok_called_struct := proc_single_struct_return(
                e,
                called_proc,
            )
            return ok_called_struct && called_struct.name == struct_decl.name &&
                   len(called_proc.owned_result_fields) > 0
        }
        return false
    }
    for item, item_index in form.items[1:] {
        field, ok_field := ownership_ir_struct_field_for_call_arg(
            e,
            form,
            item_index+1,
        )
        if !ok_field {
            continue
        }
        if aggregate_result_value_contains_owned_for_type(
            e,
            item,
            field.ty,
            owned_names,
            depth+1,
        ) {
            return true
        }
    }
    return false
}

aggregate_result_value_ownership_is_uncertain :: proc(
    e: ^Emitter,
    form: CST_Form,
    ty: string,
    owned_names: []string,
    depth := 0,
) -> bool {
    if depth > 16 {
        return true
    }
    if type_supports_automatic_native_delete(ty) {
        if form.kind != .List || len(form.items) == 0 ||
           form.items[0].kind != .Symbol {
            return false
        }
        head := form.items[0].text
        if head == "if" && len(form.items) == 4 {
            then_owned := aggregate_result_value_is_owned(
                e,
                form.items[2],
                owned_names,
            )
            else_owned := aggregate_result_value_is_owned(
                e,
                form.items[3],
                owned_names,
            )
            return then_owned != else_owned ||
                   aggregate_result_value_ownership_is_uncertain(
                       e,
                       form.items[2],
                       ty,
                       owned_names,
                       depth+1,
                   ) ||
                   aggregate_result_value_ownership_is_uncertain(
                       e,
                       form.items[3],
                       ty,
                       owned_names,
                       depth+1,
                   )
        }
        if (head == "do" || head == "block") && len(form.items) >= 2 {
            return aggregate_result_value_ownership_is_uncertain(
                e,
                form.items[len(form.items)-1],
                ty,
                owned_names,
                depth+1,
            )
        }
        return false
    }
    struct_decl, ok_struct := find_struct_decl(e, strings.trim_space(ty))
    if !ok_struct || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    head := map_name(form.items[0].text)
    defer delete(head)
    if head != struct_decl.name {
        if _, called_proc, ok_proc := resolve_proc_call_decl(
            e,
            form.items[0].text,
        ); ok_proc && called_proc != nil {
            called_struct, ok_called_struct := proc_single_struct_return(
                e,
                called_proc,
            )
            return ok_called_struct && called_struct.name == struct_decl.name &&
                   called_proc.owned_result_fields_uncertain
        }
        return false
    }
    relevant_fields := 0
    for field in struct_decl.fields {
        if ownership_type_contains_automatic_native_delete(e, field.ty) {
            relevant_fields += 1
        }
    }
    seen_relevant_fields := 0
    any_owned := false
    any_borrowed := false
    for item, item_index in form.items[1:] {
        field, ok_field := ownership_ir_struct_field_for_call_arg(
            e,
            form,
            item_index+1,
        )
        if !ok_field ||
           !ownership_type_contains_automatic_native_delete(
               e,
               field.ty,
           ) {
            continue
        }
        seen_relevant_fields += 1
        if aggregate_result_value_ownership_is_uncertain(
            e,
            item,
            field.ty,
            owned_names,
            depth+1,
        ) {
            return true
        }
        child_owned := aggregate_result_value_contains_owned_for_type(
            e,
            item,
            field.ty,
            owned_names,
            depth+1,
        )
        any_owned = any_owned || child_owned
        any_borrowed = any_borrowed || !child_owned
    }
    any_borrowed = any_borrowed || seen_relevant_fields < relevant_fields
    return any_owned && any_borrowed
}

form_contains_explicit_return :: proc(form: CST_Form, depth: int = 0) -> bool {
    if depth > 32 || form.kind != .List || len(form.items) == 0 {
        return false
    }
    if form.items[0].kind == .Symbol {
        switch form.items[0].text {
        case "return":
            return true
        case "fn", "quote", "quasiquote":
            return false
        }
    }
    for item in form.items[1:] {
        if form_contains_explicit_return(item, depth+1) {
            return true
        }
    }
    return false
}

aggregate_result_form_returns_name :: proc(
    form: CST_Form,
    name: string,
    depth: int = 0,
) -> bool {
    if depth > 16 {
        return false
    }
    if form.kind == .Symbol {
        mapped := map_name(form.text)
        defer delete(mapped)
        return mapped == name
    }
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    switch form.items[0].text {
    case "return":
        return len(form.items) == 2 &&
               aggregate_result_form_returns_name(
                   form.items[1],
                   name,
                   depth+1,
               )
    case "do", "block":
        return len(form.items) > 1 &&
               aggregate_result_form_returns_name(
                   form.items[len(form.items)-1],
                   name,
                   depth+1,
               )
    case "if":
        return len(form.items) == 4 &&
               aggregate_result_form_returns_name(
                   form.items[2],
                   name,
                   depth+1,
               ) &&
               aggregate_result_form_returns_name(
                   form.items[3],
                   name,
                   depth+1,
               )
    case "let":
        if len(form.items) < 3 {
            return false
        }
        bindings, _, ok_bindings := parse_let_bindings(form.items[1])
        if !ok_bindings {
            return false
        }
        defer delete(bindings)
        for binding in bindings {
            if binding_declares_mapped_name(binding, name) {
                return false
            }
        }
        return aggregate_result_form_returns_name(
            form.items[len(form.items)-1],
            name,
            depth+1,
        )
    }
    return false
}

aggregate_result_body_returns_name :: proc(
    body: []CST_Form,
    name: string,
) -> bool {
    return len(body) > 0 &&
           aggregate_result_form_returns_name(body[len(body)-1], name)
}

aggregate_result_body_transfers_name :: proc(
    e: ^Emitter,
    body: []CST_Form,
    name: string,
) -> bool {
    if len(body) == 0 {
        return false
    }
    tail := body[len(body)-1]
    return form_transfers_owned_name(e, tail, name, true) ||
           composite_value_transfers_owned_name(e, tail, name)
}

proc_struct_return_at :: proc(
    e: ^Emitter,
    proc_decl: ^Proc_Decl,
    result_index, result_count: int,
) -> (^Struct_Decl, bool) {
    if proc_decl == nil || result_index < 0 || result_index >= result_count {
        return nil, false
    }
    return_ty := ""
    if proc_decl.returns.kind == .Single && result_count == 1 &&
       result_index == 0 {
        return_ty = proc_decl.returns.single_ty
    } else if proc_decl.returns.kind == .Named &&
              len(proc_decl.returns.named) == result_count {
        return_ty = proc_decl.returns.named[result_index].ty
    } else {
        return nil, false
    }
    struct_decl, ok_struct := find_struct_decl(e, strings.trim_space(return_ty))
    if !ok_struct || type_text_has_managed_lifecycle(e, struct_decl.name) {
        return nil, false
    }
    return struct_decl, true
}

proc_single_struct_return :: proc(
    e: ^Emitter,
    proc_decl: ^Proc_Decl,
) -> (^Struct_Decl, bool) {
    return proc_struct_return_at(e, proc_decl, 0, 1)
}

proc_union_return_at :: proc(
    e: ^Emitter,
    proc_decl: ^Proc_Decl,
    result_index, result_count: int,
) -> (^Union_Decl, bool) {
    if proc_decl == nil || result_index < 0 || result_index >= result_count {
        return nil, false
    }
    return_ty := ""
    if proc_decl.returns.kind == .Single && result_count == 1 &&
       result_index == 0 {
        return_ty = proc_decl.returns.single_ty
    } else if proc_decl.returns.kind == .Named &&
              len(proc_decl.returns.named) == result_count {
        return_ty = proc_decl.returns.named[result_index].ty
    } else {
        return nil, false
    }
    return find_union_decl(e, strings.trim_space(return_ty))
}

infer_owned_union_result_variant :: proc(
    e: ^Emitter,
    form: CST_Form,
    return_union: ^Union_Decl,
    result_index, result_count: int,
    depth: int = 0,
) -> (^Union_Variant, bool) {
    if depth > 16 || return_union == nil || result_index < 0 ||
       result_index >= result_count || form.kind != .List ||
       len(form.items) == 0 || form.items[0].kind != .Symbol {
        return nil, false
    }
    head := form.items[0].text
    switch head {
    case "return":
        returned_value_index := 1
        if len(form.items) == result_count+1 {
            returned_value_index = result_index+1
        } else if len(form.items) != 2 || result_count != 1 {
            return nil, false
        }
        return infer_owned_union_result_variant(
            e,
            form.items[returned_value_index],
            return_union,
            result_index,
            result_count,
            depth+1,
        )
    case "do", "block":
        if len(form.items) < 2 {
            return nil, false
        }
        for prefix_form in form.items[1:len(form.items)-1] {
            if result_form_contains_return(prefix_form) {
                return nil, false
            }
        }
        return infer_owned_union_result_variant(
            e,
            form.items[len(form.items)-1],
            return_union,
            result_index,
            result_count,
            depth+1,
        )
    case "if":
        if len(form.items) != 4 || result_form_contains_return(form.items[1]) {
            return nil, false
        }
        then_variant, then_known := infer_owned_union_result_variant(
            e,
            form.items[2],
            return_union,
            result_index,
            result_count,
            depth+1,
        )
        if !then_known {
            return nil, false
        }
        else_variant, else_known := infer_owned_union_result_variant(
            e,
            form.items[3],
            return_union,
            result_index,
            result_count,
            depth+1,
        )
        return then_variant,
               else_known && then_variant.name == else_variant.name &&
               then_variant.ty == else_variant.ty
    }

    mapped_head := map_name(head)
    defer delete(mapped_head)
    if mapped_head != return_union.name {
        return nil, false
    }
    value_index := 1
    variant: ^Union_Variant
    if len(form.items) == 3 {
        variant_name, ok_name := brace_key_name(form.items[1])
        if !ok_name {
            return nil, false
        }
        value_index = 2
        for &candidate in return_union.variants {
            if candidate.name == variant_name {
                variant = &candidate
                break
            }
        }
    } else if len(form.items) == 2 {
        matches := 0
        for &candidate in return_union.variants {
            if literal_matches_struct_field_type(e, candidate.ty, form.items[1]) {
                variant = &candidate
                matches += 1
            }
        }
        if matches != 1 {
            return nil, false
        }
    } else {
        return nil, false
    }
    if variant == nil ||
       !ownership_type_contains_automatic_native_delete(e, variant.ty) ||
       !aggregate_result_value_contains_owned_for_type(
           e,
           form.items[value_index],
           variant.ty,
           nil,
       ) {
        return nil, false
    }
    return variant, true
}

aggregate_result_owned_fields :: proc(
    e: ^Emitter,
    form: CST_Form,
    return_struct: ^Struct_Decl,
    owned_names: []string,
    aggregate_names: []string,
    aggregate_fields: []Aggregate_Result_Local_Field,
    uncertain_aggregate_names: []string,
    uncertain: ^bool,
    depth: int = 0,
    result_index: int = 0,
    result_count: int = 1,
) -> (fields: [dynamic]int, known: bool) {
    if depth > 16 || return_struct == nil || result_index < 0 ||
       result_index >= result_count {
        return fields, false
    }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        if string_slice_contains_name(uncertain_aggregate_names, name) {
            uncertain^ = true
            return fields, false
        }
        if !string_slice_contains_name(aggregate_names, name) {
            return fields, false
        }
        for field in aggregate_fields {
            if field.name == name {
                append(&fields, field.field_index)
            }
        }
        return fields, true
    }
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return fields, false
    }
    head := form.items[0].text
    switch head {
    case "return":
        returned_value_index := 1
        if len(form.items) == result_count+1 {
            returned_value_index = result_index+1
        } else if len(form.items) != 2 || result_count != 1 {
            return fields, false
        }
        return aggregate_result_owned_fields(
            e,
            form.items[returned_value_index],
            return_struct,
            owned_names,
            aggregate_names,
            aggregate_fields,
            uncertain_aggregate_names,
            uncertain,
            depth+1,
            result_index,
            result_count,
        )
    case "do", "block":
        if len(form.items) < 2 {
            return fields, false
        }
        for item in form.items[1:len(form.items)-1] {
            if form_contains_explicit_return(item) {
                uncertain^ = true
                return fields, false
            }
            for name in owned_names {
                if form_transfers_owned_name(e, item, name, false) {
                    return fields, false
                }
            }
            for name in aggregate_names {
                if aggregate_result_local_has_owned_fields(
                    name,
                    aggregate_fields,
                ) && aggregate_result_local_use_is_unsafe(
                    e,
                    item,
                    name,
                    return_struct,
                    aggregate_fields,
                ) {
                    uncertain^ = true
                    return fields, false
                }
            }
        }
        return aggregate_result_owned_fields(
            e,
            form.items[len(form.items)-1],
            return_struct,
            owned_names,
            aggregate_names,
            aggregate_fields,
            uncertain_aggregate_names,
            uncertain,
            depth+1,
            result_index,
            result_count,
        )
    case "if":
        if len(form.items) != 4 {
            return fields, false
        }
        for name in aggregate_names {
            if aggregate_result_local_has_owned_fields(
                name,
                aggregate_fields,
            ) && aggregate_result_local_use_is_unsafe(
                e,
                form.items[1],
                name,
                return_struct,
                aggregate_fields,
            ) {
                uncertain^ = true
                return fields, false
            }
        }
        then_fields, then_known := aggregate_result_owned_fields(
            e,
            form.items[2],
            return_struct,
            owned_names,
            aggregate_names,
            aggregate_fields,
            uncertain_aggregate_names,
            uncertain,
            depth+1,
            result_index,
            result_count,
        )
        defer delete(then_fields)
        if !then_known {
            return fields, false
        }
        else_fields, else_known := aggregate_result_owned_fields(
            e,
            form.items[3],
            return_struct,
            owned_names,
            aggregate_names,
            aggregate_fields,
            uncertain_aggregate_names,
            uncertain,
            depth+1,
            result_index,
            result_count,
        )
        defer delete(else_fields)
        if !else_known ||
           !owned_result_field_indices_equal(then_fields[:], else_fields[:]) {
            if else_known {
                uncertain^ = true
            }
            return fields, false
        }
        append(&fields, ..then_fields[:])
        return fields, true
    case "let":
        if len(form.items) < 3 {
            return fields, false
        }
        bindings, _, ok_bindings := parse_let_bindings(form.items[1])
        if !ok_bindings {
            return fields, false
        }
        defer delete(bindings)
        scoped_names: [dynamic]string
        defer delete(scoped_names)
        append(&scoped_names, ..owned_names)
        scoped_aggregate_names: [dynamic]string
        defer delete(scoped_aggregate_names)
        append(&scoped_aggregate_names, ..aggregate_names)
        scoped_aggregate_fields: [dynamic]Aggregate_Result_Local_Field
        defer delete(scoped_aggregate_fields)
        append(&scoped_aggregate_fields, ..aggregate_fields)
        scoped_uncertain_aggregate_names: [dynamic]string
        defer delete(scoped_uncertain_aggregate_names)
        append(
            &scoped_uncertain_aggregate_names,
            ..uncertain_aggregate_names,
        )
        for binding in bindings {
            for name in scoped_aggregate_names {
                if aggregate_result_local_has_owned_fields(
                    name,
                    scoped_aggregate_fields[:],
                ) && aggregate_result_local_use_is_unsafe(
                    e,
                    binding.value,
                    name,
                    return_struct,
                    scoped_aggregate_fields[:],
                ) {
                    uncertain^ = true
                    return fields, false
                }
            }
            if binding.is_destructure || binding.is_result_binding {
                for name, result_index in binding.pattern {
                    if name == "" {
                        continue
                    }
                    aggregate_result_local_remove(
                        name,
                        &scoped_aggregate_names,
                        &scoped_aggregate_fields,
                        &scoped_uncertain_aggregate_names,
                    )
                    lifecycle, lifecycle_known := infer_result_lifecycle(
                        e,
                        binding.value,
                        result_index,
                        len(binding.pattern),
                    )
                    if lifecycle_known && result_lifecycle_is_owned(lifecycle) {
                        append(&scoped_names, name)
                    }
                    result_lifecycle_delete(&lifecycle)
                }
                continue
            }
            binding_fields, binding_known := aggregate_result_owned_fields(
                e,
                binding.value,
                return_struct,
                scoped_names[:],
                scoped_aggregate_names[:],
                scoped_aggregate_fields[:],
                scoped_uncertain_aggregate_names[:],
                uncertain,
                depth+1,
            )
            binding_uncertain := uncertain^ && !binding_known
            if binding.name != "" {
                aggregate_result_local_set(
                    binding.name,
                    binding_fields[:],
                    binding_known,
                    binding_uncertain,
                    &scoped_aggregate_names,
                    &scoped_aggregate_fields,
                    &scoped_uncertain_aggregate_names,
                )
            }
            delete(binding_fields)
            if binding.name != "" &&
               aggregate_result_value_is_owned(
                   e,
                   binding.value,
                   scoped_names[:],
               ) {
                append(&scoped_names, binding.name)
            }
        }
        body := form.items[2:]
        for item in body[:len(body)-1] {
            if form_contains_explicit_return(item) {
                uncertain^ = true
                return fields, false
            }
            for name in scoped_names {
                if form_transfers_owned_name(e, item, name, false) {
                    return fields, false
                }
            }
            for name in scoped_aggregate_names {
                if aggregate_result_local_has_owned_fields(
                    name,
                    scoped_aggregate_fields[:],
                ) && aggregate_result_local_use_is_unsafe(
                    e,
                    item,
                    name,
                    return_struct,
                    scoped_aggregate_fields[:],
                ) {
                    uncertain^ = true
                    return fields, false
                }
            }
        }
        return aggregate_result_owned_fields(
            e,
            body[len(body)-1],
            return_struct,
            scoped_names[:],
            scoped_aggregate_names[:],
            scoped_aggregate_fields[:],
            scoped_uncertain_aggregate_names[:],
            uncertain,
            depth+1,
            result_index,
            result_count,
        )
    }

    mapped_head := map_name(head)
    defer delete(mapped_head)
    if mapped_head == return_struct.name {
        for item, item_index in form.items[1:] {
            field, ok_field := ownership_ir_struct_field_for_call_arg(
                e,
                form,
                item_index+1,
            )
            if !ok_field {
                continue
            }
            if aggregate_result_value_ownership_is_uncertain(
                   e,
                   item,
                   field.ty,
                   owned_names,
               ) {
                uncertain^ = true
                return fields, false
            }
            if !aggregate_result_value_contains_owned_for_type(
                   e,
                   item,
                   field.ty,
                   owned_names,
               ) {
                continue
            }
            for candidate, field_index in return_struct.fields {
                if candidate.name == field.name {
                    append(&fields, field_index)
                    break
                }
            }
        }
        return fields, true
    }
    if _, called_proc, ok_proc := resolve_proc_call_decl(e, head);
       ok_proc && called_proc != nil {
        called_struct, ok_called_struct := proc_single_struct_return(e, called_proc)
        if ok_called_struct && called_struct.name == return_struct.name {
            append(&fields, ..called_proc.owned_result_fields[:])
            for _, i in form.items[1:] {
                if field := fresh_string_constructor_field(e, form, called_proc, i+1); field != nil {
                    for candidate, index in return_struct.fields {
                        if candidate.name == field.name { append(&fields, index); break }
                    }
                }
            }
            if len(fields) > 0 { return fields, true }
        }
        if ok_called_struct &&
           called_struct.name == return_struct.name &&
           called_proc.owned_result_fields_uncertain {
            uncertain^ = true
        }
    }
    return fields, false
}

proc_decl_infer_owned_result_fields_at :: proc(
    e: ^Emitter,
    proc_decl: ^Proc_Decl,
    result_index, result_count: int,
) -> (fields: [dynamic]int, known, uncertain: bool) {
    return_struct, ok_struct := proc_struct_return_at(
        e,
        proc_decl,
        result_index,
        result_count,
    )
    if !ok_struct || len(proc_decl.body) == 0 {
        return fields, false, uncertain
    }
    has_ownership_relevant_field := false
    for field in return_struct.fields {
        if ownership_type_contains_automatic_native_delete(e, field.ty) {
            has_ownership_relevant_field = true
            break
        }
    }
    if !has_ownership_relevant_field {
        return fields, true, false
    }
    owned_names: [dynamic]string
    defer delete(owned_names)
    for param in proc_decl.params {
        if param.ownership == .Owned {
            append(&owned_names, param.name)
        }
    }
    prefix := proc_decl.body[:len(proc_decl.body)-1]
    early := false
    for item in prefix {
        if form_contains_explicit_return(item) {
            early = true
        }
    }
    if result_count > 1 {
        if early { return named_record_result_fields(e, proc_decl, return_struct, result_index) }
        tail := proc_decl.body[len(prefix)]
        if decl_head_name(tail) == "let" && len(tail.items) > 3 {
            for stmt in tail.items[2:len(tail.items)-1] {
                if form_contains_explicit_return(stmt) {
                    return named_record_result_fields(e, proc_decl, return_struct, result_index)
                }
            }
        }
    }
    for item in prefix {
        for name in owned_names {
            if form_transfers_owned_name(e, item, name, false) {
                return fields, false, early
            }
        }
    }
    inferred_fields, inferred := aggregate_result_owned_fields(
        e,
        proc_decl.body[len(proc_decl.body)-1],
        return_struct,
        owned_names[:],
        nil,
        nil,
        nil,
        &uncertain,
        result_index = result_index,
        result_count = result_count,
    )
    if early {
        agree := inferred && !uncertain
        if agree && len(inferred_fields) == 0 {
            agree = borrowed_result_constructor(proc_decl.body[len(prefix)], return_struct, proc_decl)
        }
        for item in prefix {
            if !agree { break }
            agree = result_exits_match(e, item, proc_decl, return_struct, inferred_fields[:])
        }
        if !agree {
            delete(inferred_fields)
            return fields, false, true
        }
    }
    return inferred_fields, inferred, uncertain
}

proc_decl_infer_owned_result_fields :: proc(
    e: ^Emitter,
    proc_decl: ^Proc_Decl,
) -> (fields: [dynamic]int, known, uncertain: bool) {
    return proc_decl_infer_owned_result_fields_at(e, proc_decl, 0, 1)
}

Lifetime_Reads :: struct {
    seen:    []bool,
    indices: [dynamic]int,
}

Lifetime_Revision :: struct {
    checked: int,
    changed: int,
    dependencies: [dynamic]int,
}

lifetime_needs_update :: proc(revisions: []Lifetime_Revision, idx: int) -> bool {
    revision := revisions[idx]
    if revision.checked == 0 { return true }
    // Equality with the current revision covers recursive calls and a
    // procedure that has learned one of its own parameters is consumed.
    for dependency in revision.dependencies {
        if revisions[dependency].changed >= revision.checked { return true }
    }
    return false
}

infer_proc_lifetime_facts :: proc(e: ^Emitter) {
    // Keep the original fixed-point order and iteration bound. A procedure
    // can be skipped only if all facts it observed are still current.
    ensure_emitter_indexes(e)
    // Cleanup queries rewind the temporary allocator. Keep only the site
    // lists outside those scopes, with borrowed forms from the current IR.
    sites := make(Parameter_Cleanup_Sites, runtime.heap_allocator())
    previous_sites := e.cleanup_sites
    e.cleanup_sites = &sites
    defer {
        e.cleanup_sites = previous_sites
        for _, list in sites { delete(list) }
        delete(sites)
    }
    revisions := make([]Lifetime_Revision, len(e.decls))
    reads := Lifetime_Reads{
        seen = make([]bool, len(e.decls)),
        indices = make([dynamic]int, 0, len(e.decls)),
    }
    previous := e.lifetime_reads
    e.lifetime_reads = &reads
    defer {
        e.lifetime_reads = previous
        delete(reads.indices)
        delete(reads.seen)
        for revision in revisions { delete(revision.dependencies) }
        delete(revisions)
    }
    clock := 0
    for _ in 0..<8 {
        changed := false
        for &decl, idx in e.decls {
            if decl.kind != .Proc || !lifetime_needs_update(revisions, idx) { continue }
            clock += 1
            revision := &revisions[idx]
            revision.checked = clock
            updated, new_input := infer_proc_lifetime_step(e, &decl.proc_decl)
            if updated {
                revision.changed = clock
                changed = true
            }
            clear(&revision.dependencies)
            append(&revision.dependencies, ..reads.indices[:])
            // Parameters are inputs to result inference, which ran before
            // the parameter checks. Revisit a new input even without a call.
            if new_input && !reads.seen[idx] { append(&revision.dependencies, idx) }
            for dependency in reads.indices { reads.seen[dependency] = false }
            clear(&reads.indices)
        }
        if !changed { break }
    }
}

// A known allocator in tail position cannot establish the lifetime of
// a different value returned earlier in the same procedure.
proc_decl_tail_allocation :: proc(e: ^Emitter, decl: ^Proc_Decl) -> bool {
    if len(decl.body) == 0 { return false }
    tail := decl.body[len(decl.body)-1]
    if !form_produces_owned_value(tail, e) &&
       !form_infers_known_foreign_lifetime(tail, .Owned, 0, e) { return false }
    for form in decl.body {
        if form_contains_explicit_return(form) { return false }
    }
    return true
}

infer_proc_lifetime_step :: proc(e: ^Emitter, proc_decl: ^Proc_Decl) -> (changed, parameters_changed: bool) {
    // Resolve overloaded return expressions with the same parameter
    // types that are in scope while emitting the procedure.
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for param in proc_decl.params {
        bind_local_type(e, param.name, param.ty, param.ownership)
    }
    borrows_result := proc_decl_infers_borrowed_tail_call(e, proc_decl, 0)
    owns_result := !borrows_result &&
                   (proc_decl_infers_owned_result(e, proc_decl) ||
                    proc_decl_infers_owned_managed_result(e, proc_decl) ||
                    proc_decl_tail_allocation(e, proc_decl))
    // A literal nil on one exit needs no cleanup. Use the per-path
    // proof only for wrappers, after the producer proved outer ownership.
    if EXPERIMENTAL_EXTENSIONS && !owns_result && !borrows_result &&
       proc_decl.returns.kind == .Single && nested_array_type(proc_decl.returns.single_ty) &&
       !nested_cleanup_marker(proc_decl^) {
        cleanup, _ := nested_result_slot_cleanup(e, proc_decl, 0)
        owns_result = cleanup != ""
    }
    if owns_result && !proc_decl.owns_result {
        proc_decl.owns_result = true
        changed = true
    }
    if borrows_result && !proc_decl.borrows_result {
        proc_decl.borrows_result = true
        changed = true
    }
    result_uncertain := !owns_result && !borrows_result &&
                        proc_decl_may_return_owned_result(
                            e,
                            proc_decl,
                        )
    if result_uncertain != proc_decl.owned_result_uncertain {
        proc_decl.owned_result_uncertain = result_uncertain
        changed = true
    }
    if len(proc_decl.owned_result_fields) == 0 {
        owned_fields, known_owned_fields, uncertain_owned_fields :=
            proc_decl_infer_owned_result_fields(e, proc_decl)
        if known_owned_fields && len(owned_fields) > 0 {
            // A later inference pass can discharge a previously unknown exit.
            proc_decl.owned_result_fields_uncertain = false
            append(
                &proc_decl.owned_result_fields,
                ..owned_fields[:],
            )
            changed = true
        }
        if uncertain_owned_fields &&
           !proc_decl.owned_result_fields_uncertain {
            proc_decl.owned_result_fields_uncertain = true
            changed = true
        }
        delete(owned_fields)
    }
    for &param, param_index in proc_decl.params {
        if param.ownership == .Owned {
            continue
        }
        if procedure_body_consumes_parameter(e, proc_decl.body[:], param, proc_decl.owns_result) ||
           proc_parameter_transfers_all_owned_leaves(e, proc_decl, param_index) ||
           proc_native_factory_consumes_parameter(e, proc_decl, param_index) {
            param.ownership = .Owned
            parameters_changed = true
            changed = true
        }
    }
    leaves := infer_proc_native_result_leaves(e, proc_decl)
    if !ownership_ir_struct_fields_match(leaves[:], proc_decl.owned_result_leaf_fields[:]) {
        delete_struct_field_slice(&proc_decl.owned_result_leaf_fields)
        proc_decl.owned_result_leaf_fields = leaves
        changed = true
    } else {
        delete_struct_field_slice(&leaves)
    }
    return
}

infer_decoded_struct_lifetime :: proc(e: ^Emitter, type_name: string, depth: int = 0) {
    if depth > 16 {
        return
    }
    if elem_ty, ok_elem := dynamic_array_element_type(strings.trim_space(type_name)); ok_elem {
        infer_decoded_struct_lifetime(e, elem_ty, depth+1)
        return
    }
    struct_decl, ok_struct := find_struct_decl(e, strings.trim_space(type_name))
    if !ok_struct {
        return
    }
    for &field in struct_decl.fields {
        if field.ty == "string" {
            field.owns_string = true
            continue
        }
        if type_text_is_dynamic_array(field.ty) {
            field.owns_dynamic_array = true
            if elem_ty, ok_elem := dynamic_array_element_type(field.ty); ok_elem {
                infer_decoded_struct_lifetime(e, elem_ty, depth+1)
            }
            continue
        }
        infer_decoded_struct_lifetime(e, field.ty, depth+1)
    }
}

infer_decoded_struct_lifetimes_form :: proc(e: ^Emitter, form: CST_Form) {
    if form.kind == .List &&
       len(form.items) >= 2 &&
       form.items[0].kind == .Symbol {
        // Name mapping only rewrites punctuation or escapes a keyword.
        // The decoder and validator spellings always start with d or v.
        raw := form.items[0].text
        if len(raw) > 0 && (raw[0] == 'd' || raw[0] == 'v') {
            head_name := map_name(form.items[0].text)
            if head_name == "decode_data" || head_name == "decode_data_strict" ||
               head_name == "validate_data" || head_name == "validate_data_strict" ||
               head_name == "data_decode" ||
               head_name == "data_validate" ||
               head_name == "data_decode_strict" ||
               head_name == "data_validate_strict" ||
               head_name == "data.decode" ||
               head_name == "data.validate" ||
               head_name == "data.decode_strict" ||
               head_name == "data.validate_strict" {
                if target_ty, _, ok_target := parse_type_text(form.items[1]); ok_target {
                    infer_decoded_struct_lifetime(e, target_ty)
                }
            }
            delete(head_name)
        }
    }
    for item in form.items {
        infer_decoded_struct_lifetimes_form(e, item)
    }
}

infer_decoded_struct_lifetimes :: proc(e: ^Emitter, extra_form: ^CST_Form = nil) {
    for decl in e.decls {
        #partial switch decl.kind {
        case .Proc:
            for form in decl.proc_decl.body {
                infer_decoded_struct_lifetimes_form(e, form)
            }
        case .Source:
            for form in decl.source_decl.body {
                infer_decoded_struct_lifetimes_form(e, form)
            }
        case .Const:
            infer_decoded_struct_lifetimes_form(e, decl.const_decl.value)
        case .Var:
            if decl.var_decl.has_value {
                infer_decoded_struct_lifetimes_form(e, decl.var_decl.value)
            }
        case:
        }
    }
    if extra_form != nil {
        infer_decoded_struct_lifetimes_form(e, extra_form^)
    }
}
