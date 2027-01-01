package kvist

import "core:fmt"
import "core:strings"

// Both surface spellings of a pointer dereference name the same
// destination. Keep the original source span for diagnosis.
indexed_map_target :: proc(place: CST_Form) -> (CST_Form, bool) {
    head := decl_head_name(place)
    if (head != "__kvist_index" && head != "odin-get") || len(place.items) != 3 { return {}, false }
    table := place.items[1]
    if decl_head_name(table) == "deref" && len(table.items) == 2 { return table.items[1], true }
    if table.kind == .Symbol && strings.has_suffix(table.text, "^") {
        table.text = strings.trim_suffix(table.text, "^")
        return table, true
    }
    return table, false
}

// A shared type variable makes a store possible. Require an indexed
// write as well, including writes performed by a helper on the same
// pointer. Merely looking up a projected key does not retain it.
map_pointer_writes_entry :: proc(e: ^Emitter, forms: []CST_Form, dst: string, depth := 0) -> bool {
    if depth > 24 { return false }
    for form in forms {
        head := decl_head_name(form)
        if head == "quote" || head == "quasiquote" { continue }
        if head == "let" && len(form.items) >= 3 {
            bindings, _, ok := parse_let_bindings(form.items[1])
            if !ok { continue }
            defer delete(bindings)
            shadow := false
            for b in bindings {
                if map_pointer_writes_entry(e, []CST_Form{b.value}, dst, depth+1) { return true }
                if binding_declares_mapped_name(b, dst) { shadow = true; break }
                if result_symbol_maps_to_name(b.value, dst) &&
                   map_pointer_writes_entry(e, form.items[2:], b.name, depth+1) { return true }
            }
            if !shadow && map_pointer_writes_entry(e, form.items[2:], dst, depth+1) { return true }
            continue
        }
        if head == "fn" {
            literal, _, ok := parse_proc_literal_form(form)
            if !ok { continue }
            defer delete(literal.params)
            defer delete(literal.body)
            defer delete(literal.returns.named)
            shadow := false
            for p in literal.params { if p.name == dst { shadow = true } }
            if !shadow && map_pointer_writes_entry(e, literal.body[:], dst, depth+1) { return true }
            continue
        }
        if (head == "set!" || head == "mut!") && len(form.items) >= 3 {
            table, pointer := indexed_map_target(form.items[1])
            if pointer && result_symbol_maps_to_name(table, dst) { return true }
        }
        if head != "" {
            for arg, i in form.items[1:] {
                if !result_symbol_maps_to_name(arg, dst) { continue }
                target := call_argument(direct_arguments(e, form), i)
                if target.decl == nil { continue }
                param := target.decl.params[target.slot]
                if !type_text_is_pointer_to_map(param.ty) { continue }
                record_view_dependency(e, target.decl.name)
                if map_pointer_writes_entry(e, target.decl.body[:], param.name, depth+1) { return true }
            }
        }
        if len(form.items) > 0 && map_pointer_writes_entry(e, form.items[:], dst, depth+1) { return true }
    }
    return false
}

// Slot numbers refer to the original call, even across reordered
// forwarding functions. Match the formal type variable before concrete
// specialization can make two unrelated callback results look identical.
projected_store_slot :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, dst: int, part: Map_Part, depth := 0) -> int {
    if depth > 12 || fn == nil || dst < 0 || dst >= len(fn.params) || form.items[0].local_call { return 0 }
    param := fn.params[dst]
    if !type_text_is_pointer_to_map(param.ty) { return 0 }
    record_view_dependency(e, fn.name)
    args := form.items[1:]
    key, value, _ := map_type_parts(param.ty[1:])
    target := key if part == .Key else value
    if len(fn.params) == len(args) && first_keyword_arg_tail_start(args) < 0 {
        facts := collection_contracts(e, fn, include_intermediate = true, store_type = target)
        live: []bool
        defer delete(live)
        for fact, i in facts {
            if fact.callback < 0 || fact.next_type != target { continue }
            if live == nil { live = collection_borrow_inputs(e, facts, args, data_views = true) }
            if live[i] && collection_callback_borrows(e, fact, args, data_views = true) &&
               map_pointer_writes_entry(e, fn.body[:], param.name) { return fact.receiver+1 }
        }
    }
    if len(fn.mapping_requirements) == 0 {
        if slot := direct_map_source(e, form, fn, dst, part); slot != 0 { return slot }
    }
    if len(fn.body) != 1 { return 0 }
    body := fn.body[0]
    if (decl_head_name(body) == "return" || decl_head_name(body) == "discard") && len(body.items) == 2 {
        body = body.items[1]
    }
    return forwarded_store_slot(e, form, fn, body, param.name, false, part, depth)
}

// Substitute only the callback arguments. Preserve the local source
// symbols so the selected receiver maps back to its caller's slot.
forwarded_callbacks :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, body: CST_Form) -> CST_Form {
    call := body
    for p, i in fn.params {
        if !type_text_is_proc(p.ty) { continue }
        positions, scratch := direct_call_arguments(e, fn, form.items[1:])
        defer delete(scratch)
        if i >= len(positions) || positions[i] == 0 { continue }
        for arg, j in body.items {
            if j == 0 || !result_symbol_maps_to_name(arg, strings.trim_prefix(p.name, "$")) { continue }
            if &call.items[0] == &body.items[0] {
                call.items = make([dynamic]CST_Form, len(body.items), context.temp_allocator)
                copy(call.items[:], body.items[:])
            }
            call.items[j] = form.items[positions[i]]
        }
    }
    return call
}

forwarded_store_slot :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, expr: CST_Form, dst: string, addressed: bool, part: Map_Part, depth: int) -> int {
    body := forwarded_callbacks(e, form, fn, expr)
    for actual, i in body.items {
        arg := actual
        if addressed {
            if decl_head_name(arg) != "addr" || len(arg.items) != 2 { continue }
            arg = arg.items[1]
        }
        if i == 0 || !result_symbol_maps_to_name(arg, dst) { continue }
        target := call_argument(direct_arguments(e, body), i-1)
        if target.decl == nil { return 0 }
        inner := projected_store_slot(e, body, target.decl, target.slot, part, depth+1)
        if inner == 0 { return 0 }
        return forwarded_key_source(e, form, fn, body.items[inner])
    }
    return 0
}

forwarded_key_source :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, source: CST_Form) -> int {
    positions, scratch := direct_call_arguments(e, fn, form.items[1:])
    defer delete(scratch)
    for slot, i in positions {
        if result_symbol_maps_to_name(projected_key_root(source), fn.params[i].name) { return slot }
    }
    return 0
}

// Writes through a caller's pointer escape immediately. For a local
// table the store is safe until the table itself escapes. A subsequent
// write may replace a different entry and cannot clear earlier borrows.
record_map_text :: proc(e: ^Emitter, name: string, part: Map_Part, source: CST_Form) -> Compile_Error {
    origin := projected_source_origin(e, source)
    if origin == .None { return {} }
    // Queries can grow e.local_types, so resolve the binding again.
    local := lookup_local_binding(e, name)
    if local == nil { return {} }
    if local.value_parameter && type_text_is_pointer_to_map(local.ty) {
        return map_borrow_error("caller-owned", part, origin, source.span)
    }
    local.map_borrows[part] = origin
    return {}
}

record_projected_stores :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl) -> Compile_Error {
    has_table := false
    for p in fn.params {
        if type_text_is_pointer_to_map(p.ty) { has_table = true; break }
    }
    if !has_table { return {} }
    call := selected_arguments(fn, form.items[1:], e)
    for arg, i in form.items[1:] {
        by_address := decl_head_name(arg) == "addr" && len(arg.items) == 2
        table := arg.items[1] if by_address else arg
        if table.kind != .Symbol { continue }
        dst := call_argument(call, i)
        if dst.decl == nil || !type_text_is_pointer_to_map(fn.params[dst.slot].ty) { continue }
        name := map_name(table.text)
        defer delete(name)
        ty, known := lookup_local_type(e, name)
        if !known { continue }
        if !by_address {
            if !type_text_is_pointer_to_map(ty) { continue }
            ty = ty[1:]
        }
        for part in Map_Part {
            if !map_contains_text(ty, part) { continue }
            slot := projected_store_slot(e, form, fn, dst.slot, part)
            if slot == 0 { continue }
            source := form.items[slot]
            if source.kind == .String { continue }
            input, typed := obvious_form_type(e, projected_key_root(source))
            if !typed || !(projected_data_source(input) || input == "string") { continue }
            if issue := record_map_text(e, name, part, source); issue.message != "" { return issue }
            if e.call_inspection != nil {
                label := fmt.tprintf("%s in %s borrow", map_part_name(part), table.text)
                inspect_result_borrow(e, form, fn, fn.name, label, slot)
            }
        }
    }
    return {}
}

record_indexed_store :: proc(e: ^Emitter, place, value: CST_Form) -> Compile_Error {
    table, pointer := indexed_map_target(place)
    if table.kind != .Symbol { return {} }
    name := map_name(table.text)
    defer delete(name)
    ty, known := lookup_local_type(e, name)
    if !known { return {} }
    if pointer {
        if !type_text_is_pointer_to_map(ty) { return {} }
        ty = ty[1:]
    }
    for part in Map_Part {
        if !map_contains_text(ty, part) { continue }
        source := place.items[2] if part == .Key else value
        if issue := record_map_text(e, name, part, source); issue.message != "" { return issue }
    }
    return {}
}
