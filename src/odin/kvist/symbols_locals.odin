package kvist

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

// Record writes while the lexical environment still identifies the exact
// destination. The borrow graph can split a single RHS into multiple origins
// or replace a forwarding call with its argument.
Inspected_Local_Write :: struct {
    place, block: int,
    value: Span,
    target: Span,
    binding: Local_Binding,
}

Local_Binding :: struct {
    span: Span,
    name: string,
}

inspect_local_binding :: proc(writes: ^[dynamic]Inspected_Local_Write, b: Binding, block: int) {
    if b.is_data_destructure { return }
    if b.is_destructure || b.is_result_binding {
        for item in b.target.items {
            if item.kind != .Symbol || is_discard_binding_name(item.text) { continue }
            append(writes, Inspected_Local_Write{-1, block, b.value.span, b.target_span, {item.span, item.text}})
        }
    } else if b.name != "" {
        name := strings.trim_suffix(b.target.text, ":")
        append(writes, Inspected_Local_Write{-1, block, b.value.span, b.target_span, {b.target_span, name}})
    }
}

Local_Inspection :: struct {
    path, source: string,
    names: map[string]string,
    starts: [dynamic]int,
    rows: [dynamic]Inspection_Row,
}

inspecting_local_source :: proc(e: ^Emitter) -> bool {
    return e.local_inspection != nil && e.current_source_path != "" &&
           e.current_source_path == e.local_inspection.path
}

local_position :: proc(r: ^Local_Inspection, offset: int) -> (int, int) {
    i, exact := slice.binary_search(r.starts[:], offset)
    if !exact { i -= 1 }
    return i+1, offset-r.starts[i]+1
}

local_inspection_row :: proc(
    r: ^Local_Inspection, decl, local: string, binding, site: Span, kind: string, detail := "",
) {
    if local == "" || local == "_" { return }
    for pos in ([2]Span{binding, site}) {
        if pos.start < 0 || pos.start >= pos.end || pos.end > len(r.source) || pos.source != .File { return }
    }
    line, col := local_position(r, site.start)
    bl, bc := local_position(r, binding.start)
    text := detail
    if text == "" {
        text = r.source[site.start:site.end]
        for c, i in text {
            if c == '\n' || c == '\r' || c == '\t' || i >= 80 {
                text = fmt.tprintf("%s…", text[:i])
                break
            }
        }
    }
    row := fmt.tprintf("%s\t%d\t%d\t%s\t%s\t%d\t%d\t%s\t%s\n",
                       r.path, line, col, decl, local, bl, bc, kind, text)
    append(&r.rows, Inspection_Row{site.start, row})
}

inspect_local_plan :: proc(
    r: ^Local_Inspection, shadow: Ownership_IR_Shadow_Proc, analysis: Ownership_IR_Analysis,
    plan: Ownership_IR_Cleanup_Plan, writes: []Inspected_Local_Write,
) {
    decl, found := r.names[shadow.name]
    if !found { decl = shadow.name }
    // The ownership and borrow places for one binding can have different
    // spellings. Pattern siblings share a target span, so keep the name too.
    bindings := make(map[Local_Binding]Local_Binding)
    for write in writes {
        if write.place >= 0 || !analysis.blocks[write.block].reachable { continue }
        b := write.binding
        bindings[Local_Binding{write.target, b.name}] = b
        bindings[Local_Binding{write.target, map_name(b.name)}] = b
        local_inspection_row(r, decl, b.name, b.span, write.value, "initializer")
    }
    places := make([]Local_Binding, len(shadow.places))
    for p, i in shadow.places {
        if p.transient { continue }
        root := p.name
        if dot := strings.index_byte(root, '.'); dot > 0 { root = root[:dot] }
        if b, found := bindings[Local_Binding{p.span, root}]; found {
            if len(root) < len(p.name) { b.name = fmt.tprintf("%s%s", b.name, p.name[len(root):]) }
            places[i] = b
        }
    }
    for write in writes {
        if write.place < 0 || !analysis.blocks[write.block].reachable { continue }
        b := places[write.place]
        local_inspection_row(r, decl, b.name, b.span, write.value, "reassign")
    }
    last := make(map[Local_Binding]Span)
    for block, i in shadow.graph.blocks {
        if !analysis.blocks[i].reachable { continue }
        for ev in block.events {
            id := ev.place
            if ev.kind == .Borrow_Escape && id < 0 { id = ev.target }
            if id < 0 || id >= len(shadow.places) || ev.kind == .Call { continue }
            p := places[id]
            if p.name == "" { continue }
            kind, detail := "", ""
            read := false
            #partial switch ev.kind {
            case .Borrow_Assign, .Borrow_Copy:
                if ev.target < 0 || ev.target >= len(shadow.places) { continue }
                kind = "borrow" if ev.kind == .Borrow_Assign else "copy"
                if ev.target == id && ev.kind == .Borrow_Assign {
                    detail = "untracked origin"
                } else {
                    src := &shadow.places[ev.target]
                    if src.span.start < 0 || src.span.end <= src.span.start || src.span.end > len(r.source) { continue }
                    other := places[ev.target]
                    line, col := local_position(r, other.span.start if other.name != "" else src.span.start)
                    target := other.name if other.name != "" else src.name
                    detail = fmt.tprintf("%s at %d:%d", target, line, col)
                    if src.local_array_storage { detail = fmt.tprintf("local storage of %s", detail) }
                    if ev.inferred_owner { detail = fmt.tprintf("possible origin %s", detail) }
                    if other.name != "" && ev.span.start > last[other].start { last[other] = ev.span }
                }
            case .Borrow, .Borrow_Use: read = true
            case .Borrow_Escape: kind, read = "escape", true
            case .Acquire: kind = "acquire"
            case .Destroy: kind = "delete"
            case .Schedule_Destroy: kind = "defer"
            case .Move, .Store, .Return, .Transfer:
                kind, read = "transfer", true
                detail = fmt.tprintf("%v", ev.kind)
            case .Refresh, .May_Relocate:
                kind, read = "invalidate", true
                detail = "storage replaced" if ev.kind == .Refresh else "storage may move"
            }
            if read && ev.span.start > last[p].start { last[p] = ev.span }
            if kind != "" { local_inspection_row(r, decl, p.name, p.span, ev.span, kind, detail) }
        }
    }
    for binding, site in last {
        local_inspection_row(r, decl, binding.name, binding.span, site, "last-use")
    }
    for action in plan.actions {
        if !action.reachable || action.need == .None { continue }
        p := places[action.place]
        if p.name != "" {
            site := action.span
            if action.exit_source == .Synthetic { site = p.span }
            detail := fmt.tprintf("%v on %v (%v)", action.need, action.exit_kind, action.exit_source)
            local_inspection_row(r, decl, p.name, p.span, site, "cleanup-needed", detail)
        }
    }
    for d in plan.diagnostics {
        if d.kind != .Local_Storage_Escape && d.kind != .Borrowed_Escape { continue }
        detail := "KVO005 possible escape"
        if d.certainty == .Definite { detail = "KVO005 definite local storage escape" }
        local_inspection_row(r, decl, d.subject, d.origin, d.span, "diagnostic", detail)
    }
}

lifetimes_locals_source :: proc(path, source: string) -> (string, Compile_Error, bool) {
    result_allocator := context.allocator
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator

    expanded: []CST_Top_Form
    buffer := source
    program, issue, ok := load_path_program(path, expanded_out = &expanded, root_source = &buffer)
    if !ok { return "", clone_compile_error(issue, result_allocator), false }
    lowered, problem, valid := lower_program(program)
    if !valid { return "", clone_compile_error(problem, result_allocator), false }

    report := Local_Inspection{path = path, source = source, names = make(map[string]string)}
    append(&report.starts, 0)
    for c, i in source { if c == '\n' { append(&report.starts, i+1) } }
    // The root overlay keeps the exact input path even for an unsaved
    // buffer whose file does not exist yet.
    for top in expanded {
        if top.source_path != path || len(top.form.items) < 2 { continue }
        if decl_head_name(top.form) == "defn" || decl_head_name(top.form) == "defn-" {
            name := top.form.items[1].text
            report.names[map_name(name)] = name
        }
    }
    decls := lowered.decls[:]
    _, err, emitted := emit_selected_decls_with_source_map(
        decls, decls, flat_collections = true, local_inspection = &report, direct_returns = lowered.direct_returns,
    )
    if !emitted { return "", clone_compile_error(err, result_allocator), false }
    header := "file\tline\tcolumn\tdeclaration\tlocal\tbinding_line\tbinding_column\tkind\tdetail\n"
    return inspection_output(header, report.rows[:], result_allocator), {}, true
}
