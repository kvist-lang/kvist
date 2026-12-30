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

Inspected_Local_Flow :: struct {
    elements: [dynamic]Inspected_Element,
    writes: [dynamic]Inspected_Local_Write,
    arms: [dynamic]Inspected_Local_Arm,
    // An external store and a consuming call have no destination place.
    destinations: map[Span]Span,
}

Inspected_Local_Arm :: struct {
    block: int,
    source: Span,
    outcome: string,
}

inspect_local_arm :: proc(flow: ^Inspected_Local_Flow, block: int, source: Span, outcome: string) {
    if flow != nil { append(&flow.arms, Inspected_Local_Arm{block, source, outcome}) }
}

local_inspection_excerpt :: proc(r: ^Local_Inspection, site: Span) -> string {
    text := r.source[site.start:site.end]
    for c, i in text {
        if c == '\n' || c == '\r' || c == '\t' || i >= 80 { return fmt.tprintf("%s…", text[:i]) }
    }
    return text
}

// Only source branches have labels. The graph also forks to model possible
// borrow origins, which do not correspond to a decision in the program.
// Keep the arms shared by every incoming path. A guard that returns in one
// arm therefore labels the continuation, while a full join drops the guard.
// Loop back edges can only remove labels, so no path enumeration is needed.
local_inspection_paths :: proc(r: ^Local_Inspection, graph: Ownership_IR_Proc, arms: []Inspected_Local_Arm) -> []string {
    n := len(graph.blocks)
    paths := make([]string, n)
    if len(arms) == 0 || n == 0 { return paths }
    labels := make([]string, n)
    for arm in arms {
        site := arm.source
        if !local_source_span(r, site) { continue }
        line, col := local_position(r, site.start)
        if arm.outcome == "arm" {
            labels[arm.block] = fmt.tprintf(" [arm at %d:%d]", line, col)
        } else {
            text := local_inspection_excerpt(r, site)
            labels[arm.block] = fmt.tprintf(" [%s at %d:%d %s]", text, line, col, arm.outcome)
        }
    }

    incoming := make([][]int, n)
    seen := make([]bool, n)
    marked := make([]int, n)
    seen[graph.entry] = true
    todo: [dynamic]int
    append(&todo, graph.entry)
    for i := 0; i < len(todo); i += 1 {
        id := todo[i]
        active := incoming[id]
        if labels[id] != "" {
            next := make([]int, len(active)+1)
            copy(next, active)
            next[len(active)] = id
            active = next
        }
        for key in active { marked[key] = i+1 }
        for dest in graph.blocks[id].successors {
            if !seen[dest] {
                seen[dest] = true
                incoming[dest] = active
            } else {
                previous := incoming[dest]
                if len(previous) == 0 { continue }
                kept: [dynamic]int
                for key in previous {
                    if marked[key] == i+1 { append(&kept, key) }
                }
                if len(kept) == len(previous) { continue }
                incoming[dest] = kept[:]
            }
            append(&todo, dest)
        }
    }
    for prior, block in incoming {
        if len(prior) == 0 && labels[block] == "" { continue }
        line := strings.builder_make()
        for key in prior { strings.write_string(&line, labels[key]) }
        strings.write_string(&line, labels[block])
        paths[block] = strings.to_string(line)
    }
    return paths
}

local_inspection_row :: proc(
    r: ^Local_Inspection, decl, local: string, binding, site: Span, kind: string, detail := "", path := "",
) {
    if local == "" || local == "_" { return }
    if !local_source_span(r, binding) || !local_source_span(r, site) { return }
    line, col := local_position(r, site.start)
    bl, bc := local_position(r, binding.start)
    text := detail if detail != "" else local_inspection_excerpt(r, site)
    row := fmt.tprintf("%s\t%d\t%d\t%s\t%s\t%d\t%d\t%s\t%s%s\n",
                       r.path, line, col, decl, local, bl, bc, kind, text, path)
    append(&r.rows, Inspection_Row{site.start, row})
}

inspect_local_plan :: proc(
    r: ^Local_Inspection, shadow: Ownership_IR_Shadow_Proc, analysis: Ownership_IR_Analysis,
    plan: Ownership_IR_Cleanup_Plan, flow: Inspected_Local_Flow,
) {
    decl, found := r.names[shadow.name]
    if !found { decl = shadow.name }
    paths := local_inspection_paths(r, shadow.graph, flow.arms[:])
    // The ownership and borrow places for one binding can have different
    // spellings. Pattern siblings share a target span, so keep the name too.
    bindings := make(map[Local_Binding]Local_Binding)
    for write in flow.writes {
        if write.place >= 0 || !analysis.blocks[write.block].reachable { continue }
        b := write.binding
        bindings[Local_Binding{write.target, b.name}] = b
        bindings[Local_Binding{write.target, map_name(b.name)}] = b
        local_inspection_row(r, decl, b.name, b.span, write.value, "initializer", path=paths[write.block])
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
    for effect in flow.elements {
        if !analysis.blocks[effect.block].reachable { continue }
        b := places[effect.place]
        local_inspection_row(r, decl, b.name, b.span, effect.site, "element-storage",
                             local_element_detail(effect, b.name), paths[effect.block])
    }
    origins := local_inspection_origins(shadow.graph, analysis, flow.writes[:])
    overwrites := make(map[Span]Ownership_IR_Diagnostic_Certainty)
    for d in plan.diagnostics {
        if d.kind == .Overwrite_Before_Cleanup { overwrites[d.span] = d.certainty }
    }
    for write in flow.writes {
        if write.place < 0 || !analysis.blocks[write.block].reachable { continue }
        b := places[write.place]
        local_inspection_row(r, decl, b.name, b.span, write.value, "reassign", path=paths[write.block])
    }
    Read :: struct {site: Span, block: int}
    last := make(map[Local_Binding]Read)
    escapes := make(map[Span]string)
    for block, i in shadow.graph.blocks {
        if !analysis.blocks[i].reachable { continue }
        for ev, index in block.events {
            // Diagnostics at the same site can be coalesced by the plan.
            if ev.kind == .Borrow_Escape || ev.kind == .Borrow_Owner_Exit {
                if prior, present := escapes[ev.span]; present && prior != paths[i] {
                    escapes[ev.span] = ""
                } else {
                    escapes[ev.span] = paths[i]
                }
            }
            id := ev.place
            if ev.kind == .Borrow_Escape && id < 0 { id = ev.target }
            if id < 0 || id >= len(shadow.places) || ev.kind == .Call { continue }
            p := places[id]
            if p.name == "" || !local_source_span(r, ev.span) { continue }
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
                    if other.name != "" && ev.span.start > last[other].site.start { last[other] = {ev.span, i} }
                }
            case .Borrow, .Borrow_Use: read = true
            case .Borrow_Escape: kind, read = "escape", true
            case .Acquire: kind = "acquire"
            case .Reassign:
                if certainty, found := overwrites[ev.span]; found {
                    kind = "diagnostic"
                    detail = "KVO004 possible overwrite"
                    if certainty == .Definite { detail = "KVO004 definite overwrite" }
                }
            case .Destroy: kind = "delete"
            case .Schedule_Destroy: kind = "defer"
            case .Move, .Store, .Return, .Transfer:
                kind, read = "transfer", true
                detail = local_transfer_detail(r, ev, places, flow.destinations)
            case .Refresh, .May_Relocate:
                kind, read = "invalidate", true
                detail = "storage replaced" if ev.kind == .Refresh else "storage may move"
            }
            if kind == "transfer" || kind == "delete" || kind == "diagnostic" {
                if suffix := local_origin_detail(r, &origins, i, index, id); suffix != "" {
                    if detail == "" { detail = local_inspection_excerpt(r, ev.span) }
                    detail = fmt.tprintf("%s%s", detail, suffix)
                }
            }
            if read && ev.span.start > last[p].site.start { last[p] = {ev.span, i} }
            if kind != "" { local_inspection_row(r, decl, p.name, p.span, ev.span, kind, detail, paths[i]) }
        }
    }
    for binding, read in last {
        local_inspection_row(r, decl, binding.name, binding.span, read.site, "last-use", path=paths[read.block])
    }
    for action in plan.actions {
        if !action.reachable || action.need == .None { continue }
        p := places[action.place]
        if p.name != "" {
            site := action.span
            if action.exit_source == .Synthetic { site = p.span }
            before := len(shadow.graph.blocks[action.block].events)
            suffix := local_origin_detail(r, &origins, action.block, before, action.place)
            detail := fmt.tprintf("%v on %v (%v)%s", action.need, action.exit_kind, action.exit_source, suffix)
            local_inspection_row(r, decl, p.name, p.span, site, "cleanup-needed", detail, paths[action.block])
        }
    }
    for d in plan.diagnostics {
        if d.kind == .Unreleased_Local {
            // This fact applies to the binding as a whole. Each reachable
            // exit has its own cleanup-needed row and possible origins.
            for raw, id in shadow.places {
                if raw.span != d.span || raw.name != d.subject { continue }
                p := places[id]
                detail := "KVO002 possibly unreleased local"
                if d.certainty == .Definite { detail = "KVO002 unreleased local" }
                local_inspection_row(r, decl, p.name, p.span, p.span, "diagnostic", detail)
                break
            }
            continue
        }
        if d.kind != .Local_Storage_Escape && d.kind != .Borrowed_Escape { continue }
        detail := "KVO005 possible escape"
        if d.certainty == .Definite { detail = "KVO005 definite local storage escape" }
        local_inspection_row(r, decl, d.subject, d.origin, d.span, "diagnostic", detail, escapes[d.span])
    }
}

lifetimes_locals_source :: proc(path, source: string, directory := false) -> (string, Compile_Error, bool) {
    result_allocator := context.allocator
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator

    expanded: []CST_Top_Form
    buffer := Root_Source{text = source, directory = directory}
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
