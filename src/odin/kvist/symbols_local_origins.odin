package kvist

import "core:fmt"
import "core:slice"
import "core:strings"

local_transfer_detail :: proc(
    r: ^Local_Inspection, ev: Ownership_IR_Event, places: []Local_Binding, destinations: map[Span]Span,
) -> string {
    dest: Local_Binding
    if (ev.kind == .Store || ev.kind == .Move) && ev.target >= 0 && ev.target < len(places) {
        dest = places[ev.target]
    }
    if dest.name == "" {
        if ev.kind != .Store && ev.kind != .Transfer { return fmt.tprintf("%v", ev.kind) }
        site, found := destinations[ev.span]
        if !found || !local_source_span(r, site) { return fmt.tprintf("%v", ev.kind) }
        dest = {site, local_inspection_excerpt(r, site)}
    }
    if !local_source_span(r, dest.span) { return fmt.tprintf("%v", ev.kind) }
    line, col := local_position(r, dest.span.start)
    return fmt.tprintf("%v to %s at %d:%d", ev.kind, dest.name, line, col)
}

local_source_span :: proc(r: ^Local_Inspection, site: Span) -> bool {
    return site.source == .File && site.start >= 0 && site.end > site.start && site.end <= len(r.source)
}

Local_Origins :: struct {
    graph: Ownership_IR_Proc,
    predecessors: [][dynamic]int,
    changed: []bool,
    values: map[Span]Span,
}

local_inspection_origins :: proc(
    graph: Ownership_IR_Proc, analysis: Ownership_IR_Analysis, writes: []Inspected_Local_Write,
) -> Local_Origins {
    origins := Local_Origins{graph = graph, changed = make([]bool, graph.place_count)}
    for write in writes {
        if write.place >= 0 { origins.values[write.target] = write.value }
    }
    origins.predecessors = make([][dynamic]int, len(graph.blocks))
    for block, i in graph.blocks {
        if !analysis.blocks[i].reachable { continue }
        for dest in block.successors { append(&origins.predecessors[dest], i) }
        for ev in block.events {
            if ev.kind == .Reassign || ev.kind == .Refresh || ev.kind == .Replace_Value {
                origins.changed[ev.place] = true
            }
            if (ev.kind == .Store || ev.kind == .Move) && ev.target >= 0 {
                origins.changed[ev.target] = true
            }
        }
    }
    return origins
}

// Query just the changing owners at their exits and transfers. Walk backwards
// to the last definition on each incoming edge. The prefix at the query and
// the full block on a back edge can contain different definitions. Visiting
// each cursor once also terminates cycles of moves between multiple locals.
local_origin_detail :: proc(
    r: ^Local_Inspection, origins: ^Local_Origins, block, before, place: int,
) -> string {
    if !origins.changed[place] { return "" }
    Cursor :: struct {block, before, place, via: int}
    Origin :: struct {site, via: int}
    todo: [dynamic]Cursor
    append(&todo, Cursor{block, before, place, -1})
    seen: map[Cursor]bool
    found: map[Origin]bool
    walk: for i := 0; i < len(todo); i += 1 {
        cur := todo[i]
        if seen[cur] { continue }
        seen[cur] = true
        events := origins.graph.blocks[cur.block].events
        scan: for j := cur.before-1; j >= 0; j -= 1 {
            ev := events[j]
            if (ev.kind == .Store || ev.kind == .Move) && ev.target == cur.place {
                cur.place = ev.place
                if cur.via < 0 && local_source_span(r, ev.span) { cur.via = ev.span.start }
                continue
            }
            if ev.kind == .Copy && ev.target == cur.place {
                if local_source_span(r, ev.span) { found[Origin{ev.span.start, cur.via}] = true }
                continue walk
            }
            if ev.place != cur.place { continue }
            site := ev.span
            #partial switch ev.kind {
            case .Reassign:
                // Direct set! emits an external Store followed by Reassign.
                // Only link the two when the stored symbol is the whole RHS.
                site = origins.values[ev.span]
                if j > 0 && events[j-1].kind == .Store && events[j-1].span == site {
                    cur.place = events[j-1].place
                    if cur.via < 0 && local_source_span(r, site) { cur.via = site.start }
                    j -= 1
                    continue scan
                }
            case .Acquire, .Refresh, .Replace_Value:
            case .Destroy, .Move, .Transfer, .Return, .Store, .Discard:
                continue walk
            case:
                continue scan
            }
            if local_source_span(r, site) { found[Origin{site.start, cur.via}] = true }
            continue walk
        }
        for pred in origins.predecessors[cur.block] {
            append(&todo, Cursor{pred, len(origins.graph.blocks[pred].events), cur.place, cur.via})
        }
    }
    if len(found) == 0 { return "" }
    sites: [dynamic]Origin
    for origin in found { append(&sites, origin) }
    slice.sort_by(sites[:], proc(a, b: Origin) -> bool {
        return a.site < b.site || (a.site == b.site && a.via < b.via)
    })
    text := strings.builder_make()
    strings.write_string(&text, " (from ")
    for origin, i in sites {
        if i > 0 { strings.write_string(&text, " or ") }
        line, col := local_position(r, origin.site)
        fmt.sbprintf(&text, "%d:%d", line, col)
        if origin.via >= 0 {
            vl, vc := local_position(r, origin.via)
            fmt.sbprintf(&text, " via %d:%d", vl, vc)
        }
    }
    strings.write_byte(&text, ')')
    return strings.to_string(text)
}
