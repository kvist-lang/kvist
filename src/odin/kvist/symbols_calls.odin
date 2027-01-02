package kvist

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// Only the inspection command installs a collector. Record decisions at
// emission rather than guessing which inference probes became calls.
Call_Inspection :: struct {
    path: string,
    source_path: string,
    heads: map[int]Token,
    declarations: map[string]CST_Form,
    rows: [dynamic]Inspection_Row,
    source_file: string,
    mapping_calls: [dynamic]Inspected_Mapping,
}

Inspection_Row :: struct {
    offset: int,
    text: string,
}

// Source heads keep the spelling used by the caller before qualification,
// threading or expansion. A library step can point at the whole consumer
// form, while a direct call can point at its head.
index_call_heads :: proc(report: ^Call_Inspection, source: string) {
    tokens, _, valid := tokenize(source)
    if !valid { return }
    open := -1
    for token in tokens {
        if token.kind == .Line_Comment { continue }
        if token.kind == .Symbol {
            report.heads[token.span.start] = token
            if open >= 0 { report.heads[open] = token }
        }
        open = token.span.start if token.kind == .L_Paren else -1
    }
}

inspect_call_use :: proc(e: ^Emitter, site: Span, label, target: string, detail := "", symbol := "") {
    report := e.call_inspection
    if report == nil || e.current_source_path == "" || e.current_source_path != report.source_path { return }
    head, found := report.heads[site.start]
    if !found { return }
    ensure_emitter_indexes(e)
    idx, known := e.decl_indices[target]
    if !known { idx, known = e.source_indices[target] }
    if !known { return }
    decl := &e.decls[idx]
    name, pos := target, decl.span.start
    if token, ok := report.declarations[target]; ok {
        name = token.source_text if token.source_text != "" else token.text
        if token.span.start >= 0 && token.span.end <= len(decl.source_file) &&
           token.span.start < token.span.end && decl.source_file[token.span.start:token.span.end] == name {
            pos = token.span.start
        }
    }
    line, column, _, _ := source_position(e.current_source_file, head.span.start)
    target_line, target_column, _, _ := source_position(decl.source_file, pos)
    row := fmt.tprintf("%s\t%d\t%d\t%s\t%s\t%s\t%s\t%d\t%d\t%s\t%s\n",
                       report.path, line, column, head.text, label, name, decl.source_path,
                       target_line, target_column, symbol if symbol != "" else target, detail)
    append(&report.rows, Inspection_Row{head.span.start, row})
}

lifetimes_calls_source :: proc(path, source: string, directory := false) -> (string, Compile_Error, bool) {
    buffer := Root_Source{text = source, directory = directory}
    return lifetimes_calls_path(path, &buffer)
}

lifetimes_calls_path :: proc(path: string, root_source: ^Root_Source = nil) -> (string, Compile_Error, bool) {
    result_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = result_allocator

    expanded: []CST_Top_Form
    program, issue, ok := load_path_program(path, expanded_out = &expanded, root_source = root_source)
    if !ok { return "", clone_compile_error(issue, result_allocator), false }
    lowered, problem, valid := lower_program(program)
    if !valid { return "", clone_compile_error(problem, result_allocator), false }

    report := Call_Inspection{path = path, heads = make(map[int]Token), declarations = make(map[string]CST_Form)}
    // An unsaved buffer can be the first version of a file, so the
    // loader's exact path takes precedence over filesystem lookup.
    canonical, canonical_err := os.get_absolute_path(path, context.allocator)
    seen := make(map[string]bool)
    for top in expanded {
        if report.source_path == "" && top.source_path != "" && !seen[top.source_path] {
            seen[top.source_path] = true
            file, err := os.get_absolute_path(top.source_path, context.allocator)
            if top.source_path == path || (canonical_err == nil && err == nil && file == canonical) {
                report.source_path = top.source_path
                report.source_file = top.source_file
                index_call_heads(&report, top.source_file)
            }
        }
        if len(top.form.items) < 2 || top.form.items[1].kind != .Symbol { continue }
        switch decl_head_name(top.form) {
        case "defn", "defn-", "def", "def-", "defiter", "defiter-":
            symbol := top.form.items[1]
            report.declarations[map_name(symbol.text)] = symbol
        }
    }
    decls := lowered.decls[:]
    _, emit_err, emitted := emit_selected_decls_with_source_map(decls, decls, flat_collections = true, call_inspection = &report, direct_returns = lowered.direct_returns)
    if !emitted { return "", clone_compile_error(emit_err, result_allocator), false }

    header := "file\tline\tcolumn\tcall\tkind\tdeclaration\ttarget_file\ttarget_line\ttarget_column\tsymbol\tdetail\n"
    return inspection_output(header, report.rows[:], result_allocator), {}, true
}

inspection_output :: proc(header: string, rows: []Inspection_Row, allocator: runtime.Allocator) -> string {
    // Nested calls finish first. Sort into source order and coalesce exact
    // repeats when several specializations select the same implementation.
    slice.sort_by(rows[:], proc(a, b: Inspection_Row) -> bool {
        if a.offset != b.offset { return a.offset < b.offset }
        return a.text < b.text
    })
    out := strings.builder_make()
    strings.write_string(&out, header)
    for row, i in rows {
        if i == 0 || row.text != rows[i-1].text { strings.write_string(&out, row.text) }
    }
    return strings.clone(strings.to_string(out), allocator)
}

// The symbol records dispatch. A separate row can point at the single
// declaration that supplies the signature, without claiming a direct call.
inspect_overload_group :: proc(e: ^Emitter, form: CST_Form, source: string) {
    inspect_call_use(e, form.items[0].span, "group", source, "resolved by Odin")
    when EXTERNAL_OWNERS { inspect_external_call(e, form, source, source) }
    decision := overload_results(e, source, form.items[1:])
    if decision.member == nil { return }
    types := make([]string, len(decision.fields), context.temp_allocator)
    for field, i in decision.fields { types[i] = field.ty }
    detail := fmt.tprintf("results (%s)", strings.join(types, ", ", context.temp_allocator))
    inspect_call_use(e, form.items[0].span, "signature", decision.member.name, detail, source)
    if reader := overload_result_reader(e, decision); reader != nil {
        inspect_named_results(e, form, reader, source)
    }
}

// An inference-only candidate is not proof that Kvist selected a member.
// When the generated call still names the group, identify that group.
inspect_resolved_call :: proc(e: ^Emitter, form: CST_Form, source: string, origin: ^Proc_Decl, symbol: string, result_slot: int) {
    head := form.items[0]
    if head.local_call { return }
    when STATIC_PROTOCOLS {
        if trace := e.mapping_trace; trace != nil && source != symbol {
            if op := operation_contract(e, source); op != nil && len(op.inputs) == 0 {
                append(&trace.steps, Mapping_Step{label = mapping_method_label(op), target = origin.name, symbol = symbol})
            }
        }
    }
    if e.current_source_path != e.call_inspection.source_path { return }
    if _, group := find_overload_decl(e, source); group {
        if symbol == source {
            inspect_overload_group(e, form, source)
            return
        }
        inspect_call_use(e, head.span, "selected", origin.name, symbol = symbol)
    } else {
        inspect_call_use(e, head.span, "direct", origin.name, symbol = symbol)
        inspect_map_key_borrow(e, form, origin, symbol)
    }
    when EXTERNAL_OWNERS { inspect_external_call(e, form, origin.name, symbol) }
    if result_slot != 0 {
        arg := form.items[result_slot]
        detail := "result is argument 1"
        // A hoisted argument is a generated symbol with the span of the
        // whole expression. Show only names written at the source site.
        if arg.kind == .Symbol {
            if token, ok := e.call_inspection.heads[arg.span.start]; ok && token.span == arg.span {
                detail = fmt.tprintf("%s (%s)", detail, token.text)
            }
        }
        inspect_call_use(e, head.span, "forward", origin.name, detail, symbol)
    }
    if !inspect_named_results(e, form, origin, symbol) &&
       (origin.borrows_result || proc_decl_infers_borrowed_tail_call(e, origin, 0)) {
        inspect_borrow_arguments(e, form, origin)
    }
    // Describe the obligation attached to the result, even if the caller
    // forwards it and a later consumer will actually run the destructor.
    when EXPERIMENTAL_EXTENSIONS {
        for index in 0..<result_dependency_count(origin) {
            if !nested_array_type(result_dependency_type(origin, index)) { continue }
            cleanup, mixed := nested_result_slot_cleanup(e, origin, index)
            if cleanup == "" || mixed { continue }
            slot := "result"
            if origin.returns.kind == .Named {
                slot = fmt.tprintf("result %s", unescape_odin_keyword(origin.returns.named[index].name))
            }
            inspect_call_use(e, head.span, "cleanup", cleanup, slot)
        }
    }
}

// Use the same argument mapping and return-path analysis as the audit.
// Number arguments in source order and skip the keywords of named calls.
inspect_borrow_arguments :: proc(e: ^Emitter, form: CST_Form, origin: ^Proc_Decl) {
    args := form.items[1:]
    owners := borrowed_call_arguments(e, origin, args)
    named := selected_arguments(origin, args, e).named_start
    position := 0
    for arg, i in args {
        if named >= 0 && i >= named && (i-named)%2 == 0 { continue }
        position += 1
        for owner in owners {
            if owner.span != arg.span { continue }
            detail := fmt.tprintf("result may borrow argument %d", position)
            root := owner
            for decl_head_name(root) == "__kvist_slice" && len(root.items) >= 2 { root = root.items[1] }
            if root.kind == .Symbol {
                detail = fmt.tprintf("%s (%s)", detail, root.text)
            }
            inspect_call_use(e, form.items[0].span, "borrow", origin.name, detail)
            break
        }
    }
}

inspect_map_key_borrow :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, symbol: string) {
    if !direct_map_return(fn) { return }
    if slot := projected_map_slot(e, form, .Value, fn); slot > 0 {
        inspect_result_borrow(e, form, fn, symbol, "result values borrow", slot)
    }
    if slot := projected_map_slot(e, form, .Key, fn); slot > 0 {
        inspect_result_borrow(e, form, fn, symbol, "result keys borrow", slot)
        return
    }
    ty, known := obvious_form_type(e, form)
    if !known { return }
    key, _, table := map_type_parts(ty)
    if !table || key != "string" { return }
    if _, slot, proven := map_key_call_source(e, form, selected = fn); proven {
        inspect_result_borrow(e, form, fn, symbol, "result keys borrow", slot)
    }
}

// Keep the caller's order even when Odin emits named arguments in formal
// order. Only a source symbol can supply a user-visible name.
inspect_result_borrow :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, symbol, label: string, slot: int, field := "") {
    named := selected_arguments(fn, form.items[1:], e).named_start
    detail := inspection_argument_detail(e, projected_key_root(form.items[slot]), label, slot, named)
    if field != "" { detail = fmt.tprintf("%s field %s", detail, field) }
    inspect_call_use(e, form.items[0].span, "borrow", fn.name, detail, symbol)
}

inspection_argument_detail :: proc(e: ^Emitter, root: CST_Form, label: string, slot, named: int, address := false) -> string {
    position := slot
    if named >= 0 && position > named { position = named + (position-named)/2 }
    detail := fmt.tprintf("%s argument %d", label, position)
    if root.kind == .Symbol {
        if token, ok := e.call_inspection.heads[root.span.start]; ok && token.span == root.span {
            name := strings.trim_prefix(token.text, "&") if address else token.text
            return fmt.tprintf("%s (%s)", detail, name)
        }
    }
    return detail
}

inspect_named_results :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, symbol: string) -> bool {
    if !direct_named_return(fn) { return false }
    args := form.items[1:]
    complete := true
    for ret, index in fn.returns.named {
        if !type_text_is_string(ret.ty) && !type_text_is_slice(ret.ty) && !type_text_is_map(ret.ty) { continue }
        origin := direct_named_result(e, fn, args, index)
        label := unescape_odin_keyword(ret.name)
        if origin.changed != "" {
            inspect_call_use(e, form.items[0].span, "uncertain", fn.name, fmt.tprintf("result %s has no fixed origin after set! on %s", label, origin.changed), symbol)
        }
        if origin.kind == .Owned_Delete {
            inspect_call_use(e, form.items[0].span, "owned", fn.name, fmt.tprintf("result %s requires delete", label), symbol)
        } else if origin.sources == 0 && origin.mixed {
            inspect_call_use(e, form.items[0].span, "uncertain", fn.name, fmt.tprintf("result %s may be owned or static", label), symbol)
        } else if origin.sources == 0 && origin.kind == .Borrowed {
            inspect_call_use(e, form.items[0].span, "static", fn.name, fmt.tprintf("result %s has static storage", label), symbol)
        } else if origin.sources != 0 {
            if origin.mixed {
                inspect_call_use(e, form.items[0].span, "uncertain", fn.name, fmt.tprintf("result %s may be owned or borrowed", label), symbol)
            }
            for _, i in args {
                if origin.sources & (u128(1) << uint(i)) == 0 { continue }
                verb := "borrows" if origin.slot != 0 && !origin.alternative && !origin.mixed && origin.changed == "" else "may borrow"
                inspect_result_borrow(e, form, fn, symbol, fmt.tprintf("result %s %s", label, verb), i+1, origin.field)
            }
        } else {
            complete = false
        }
    }
    return complete
}
