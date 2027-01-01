package kvist

import "core:fmt"
import "core:strings"

// A shared key variable makes a store possible. Require an indexed
// write as well, including writes performed by a helper on the same
// pointer. Merely looking up a projected key does not retain it.
map_pointer_writes_keys :: proc(e: ^Emitter, forms: []CST_Form, dst: string, depth := 0) -> bool {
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
                if map_pointer_writes_keys(e, []CST_Form{b.value}, dst, depth+1) { return true }
                if binding_declares_mapped_name(b, dst) { shadow = true; break }
                if result_symbol_maps_to_name(b.value, dst) &&
                   map_pointer_writes_keys(e, form.items[2:], b.name, depth+1) { return true }
            }
            if !shadow && map_pointer_writes_keys(e, form.items[2:], dst, depth+1) { return true }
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
            if !shadow && map_pointer_writes_keys(e, literal.body[:], dst, depth+1) { return true }
            continue
        }
        if (head == "set!" || head == "mut!") && len(form.items) >= 3 {
            place := form.items[1]
            if (decl_head_name(place) == "odin-get" || decl_head_name(place) == "__kvist_index") && len(place.items) == 3 {
                table := place.items[1]
                if decl_head_name(table) == "deref" && len(table.items) == 2 &&
                   result_symbol_maps_to_name(table.items[1], dst) { return true }
            }
        }
        if head != "" {
            for arg, i in form.items[1:] {
                if !result_symbol_maps_to_name(arg, dst) { continue }
                target := call_argument(direct_arguments(e, form), i)
                if target.decl == nil { continue }
                param := target.decl.params[target.slot]
                if !type_text_is_pointer_to_map(param.ty) { continue }
                record_view_dependency(e, target.decl.name)
                if map_pointer_writes_keys(e, target.decl.body[:], param.name, depth+1) { return true }
            }
        }
        if len(form.items) > 0 && map_pointer_writes_keys(e, form.items[:], dst, depth+1) { return true }
    }
    return false
}

// Slot numbers refer to the original call, even across reordered
// forwarding functions. Match the formal type variable before concrete
// specialization can make two unrelated callback results look identical.
projected_store_slot :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, dst: int, depth := 0) -> int {
    if depth > 12 || fn == nil || dst < 0 || dst >= len(fn.params) || form.items[0].local_call { return 0 }
    param := fn.params[dst]
    if !type_text_is_pointer_to_map(param.ty) { return 0 }
    record_view_dependency(e, fn.name)
    args := form.items[1:]
    key, _, _ := map_type_parts(param.ty[1:])
    if len(fn.params) == len(args) && first_keyword_arg_tail_start(args) < 0 {
        for edge in collection_contracts(e, fn, include_intermediate = true) {
            if edge.callback < 0 || edge.input_type != edge.item || edge.next_type != key { continue }
            cb := args[edge.callback]
            if cb.local_call { continue }
            if reduction_callback_borrows(e, cb, edge.arity, edge.outputs,
                                         selected = collection_callback_member(e, edge, args),
                                         input_index = edge.input, output_index = edge.callback_result, data_views = true) &&
               map_pointer_writes_keys(e, fn.body[:], param.name) { return edge.receiver+1 }
        }
    }
    if len(fn.body) != 1 { return 0 }
    body := fn.body[0]
    if (decl_head_name(body) == "return" || decl_head_name(body) == "discard") && len(body.items) == 2 {
        body = body.items[1]
    }
    return forwarded_store_slot(e, form, fn, body, param.name, false, depth)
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

forwarded_store_slot :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl, expr: CST_Form, dst: string, addressed: bool, depth: int) -> int {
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
        inner := projected_store_slot(e, body, target.decl, target.slot, depth+1)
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

record_projected_stores :: proc(e: ^Emitter, form: CST_Form, fn: ^Proc_Decl) {
    for arg, i in form.items[1:] {
        if decl_head_name(arg) != "addr" || len(arg.items) != 2 || arg.items[1].kind != .Symbol { continue }
        name := map_name(arg.items[1].text)
        defer delete(name)
        ty, known := lookup_local_type(e, name)
        if !known || !strings.has_prefix(ty, "map[string]") { continue }
        dst := call_argument(selected_arguments(fn, form.items[1:]), i)
        if dst.decl == nil { continue }
        slot := projected_store_slot(e, form, fn, dst.slot)
        if slot == 0 { continue }
        source := form.items[slot]
        input, typed := obvious_form_type(e, projected_key_root(source))
        if !typed || !projected_data_source(input) { continue }
        if _, expires := projected_source_expires(e, source); expires {
            // Queries can grow e.local_types, so resolve the binding again.
            if local := lookup_local_binding(e, name); local != nil { local.local_key_borrow = true }
        }
        if e.call_inspection != nil {
            label := fmt.tprintf("keys in %s borrow", arg.items[1].text)
            inspect_result_borrow(e, form, fn, fn.name, label, slot)
        }
    }
}
