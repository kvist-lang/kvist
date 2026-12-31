package kvist

import "core:fmt"
import "core:strings"

// Only a tail position has a target. Entering an ordinary argument,
// initializer, condition or loop body drops it. A nested loop or fn
// installs its own target, independent of any generated Odin helpers.
Recur_Exit :: enum {Return, Value, Discard}
Recur_Slot :: struct {
    name, ty: string,
    location: CST_Form,
    owned: bool,
    scope: int,
    indirect: bool,
}
Recur_Target :: struct {
    exit: Recur_Exit,
    sink: ^Flow_Sink,
    slots: [dynamic]Recur_Slot,
}

recur_fresh :: proc(s: ^Flow_Lowering, span: Span) -> CST_Form {
    for {
        s.counter += 1
        name := fmt.aprintf("kvist_recur_%d", s.counter)
        if name not_in s.names { return make_symbol_form(name, span) }
    }
}

recur_non_tail :: proc(s: ^Flow_Lowering, form: CST_Form) -> CST_Form {
    return flow_error(s, form.span, "recur is only valid in tail position of the nearest loop or function")
}

recur_unbound_jump :: proc(form: CST_Form, masked: Flow_Features) -> (CST_Form, bool) {
    switch flow_head(form, masked) {
    case "quote", "quasiquote", "loop", "fn", "while", "for": return {}, false
    case "break", "continue": return form, true
    }
    for item in form.items {
        if bad, found := recur_unbound_jump(item, masked); found { return bad, true }
    }
    return {}, false
}

recur_function :: proc(s: ^Flow_Lowering, params: []Param, body: []CST_Form) -> CST_Form {
    span := body[0].span
    pairs := make_vector_form(nil, span)
    for param in params {
        if param.name == "_" || param.name == "" {
            return flow_error(s, span, "direct recur requires named parameters")
        }
        name := make_symbol_form(param.name, span)
        append(&pairs.items, name, name)
    }
    form := flow_form("loop", span, pairs)
    append(&form.items, ..body)
    return recur_loop(s, form, .Return, function = true)
}

recur_loop :: proc(s: ^Flow_Lowering, form: CST_Form, exit: Recur_Exit, sink: ^Flow_Sink = nil, function := false) -> CST_Form {
    span := form.span
    if len(form.items) < 3 || form.items[1].kind != .Vector {
        return flow_error(s, span, "loop expects a binding vector and a body, use while for a condition loop")
    }
    push_local_type_scope(s.e)
    defer pop_local_type_scope(s.e)
    ends: [dynamic]int
    bindings, issue, parsed := parse_let_bindings(form.items[1], &ends)
    if !parsed { s.error = issue; return {} }
    target := Recur_Target{exit = exit, sink = sink}
    if function { s.function_target = &target }
    defer if function { s.function_target = nil }
    initial := make_vector_form(form.items[1].items[:], form.items[1].span)
    for b, i in bindings {
        if b.name == "" || b.name == "_" || b.is_destructure || b.is_result_binding ||
           b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup {
            return flow_error(s, b.target_span, "loop requires named bindings without cleanup modifiers")
        }
        for slot in target.slots {
            if b.name == slot.name {
                return flow_error(s, b.target_span, fmt.aprintf("duplicate loop binding %s", b.name))
            }
        }
        ty, _ := obvious_binding_type(s.e, b)
        if !b.is_typed && flow_head(b.value, s.masked) == "try" && len(b.value.items) == 2 {
            types := try_call_result_types(s.e, b.value.items[1])
            if len(types) == 2 { ty = types[0] }
        }
        slot := Recur_Slot{name = b.name, ty = ty}
        slot.owned = recur_allocation(s, b.value, ty)
        if type_text_is_slice(ty) && decl_head_name(b.value) == "make" {
            if !slot.owned { return flow_error(s, b.value.span, "loop slice allocation needs the default allocator") }
            initial.items[ends[i]-1].recur_slice = true
        }
        if slot.owned && (type_text_is_dynamic_array(ty) || type_text_is_slice(ty)) {
            elem, ok := collection_element_type(ty)
            if !ok || !type_text_is_plain_value(s.e, elem) {
                return flow_error(s, b.target_span, "loop requires a plain element type for an owned array or slice")
            }
        }
        bind_local_type(s.e, b.name, ty, mutable = true)
        slot.scope = len(s.lexical_names)
        slot.location = make_symbol_form(b.name, b.target_span)
        append(&target.slots, slot)
    }
    for item in form.items[2:] {
        if bad, found := recur_unbound_jump(item, s.masked); found {
            return flow_error(s, bad.span, "break and continue require for or while, use a result or recur in loop")
        }
    }
    body := flow_body(s, form.items[2:], target = &target)
    if s.error.message != "" { return {} }
    // Capture an address only for a moved native owner or a shadowed
    // binding. Ordinary scalar recurrence lowers to direct assignment.
    for slot in target.slots {
        if !slot.indirect { continue }
        ptr := make_symbol_form(strings.trim_suffix(slot.location.text, "^"), slot.location.span)
        addr := flow_form("addr", ptr.span, make_symbol_form(slot.name, ptr.span))
        append(&initial.items, ptr, addr)
    }
    loop := flow_form("while", span, CST_Form{kind = .Bool, text = "true", span = span})
    loop.recur_loop = true
    append(&loop.items, ..body[:])
    block := loop
    if len(initial.items) > 0 {
        block = flow_form("let", span, initial, loop)
        // A checked initializer or a nested loop runs exactly once.
        if flow_present(s, initial) { block = flow_lower_let(s, block) }
    }
    return flow_form("do", span, block)
}

recur_tail :: proc(s: ^Flow_Lowering, target: ^Recur_Target, form: CST_Form) -> CST_Form {
    if s.error.message != "" { return {} }
    head := flow_head(form, s.masked)
    span := form.span
    if form.tail_self { return recur_jump(s, target, form) }
    switch head {
    case "recur": return recur_jump(s, target, form)
    case "loop":
        nested := recur_loop(s, form, target.exit, target.sink)
        if target.exit == .Return { return nested }
        return flow_form("do", span, nested, flow_form("break", span))
    case "return": return flow_statement(s, form)
    case "let": return flow_lower_let(s, form, target = target)
    case "do", "block":
        if len(form.items) < 2 { return flow_error(s, span, "empty block in loop tail") }
        body := flow_body(s, form.items[1:], target = target)
        return flow_form(head, span, ..body[:])
    case "if", "match", "type-case":
        conditional := head == "if"
        if len(form.items) < 3 || (conditional && len(form.items) > 4) {
            return flow_error(s, span, "invalid branch in loop tail")
        }
        steps: [dynamic]Flow_Step
        result := make_list_form(form.items[:], span)
        result.items[1] = flow_value(s, form.items[1], &steps)
        for i in 2..<len(form.items) {
            if conditional || i%2 == 1 || i == len(form.items)-1 {
                result.items[i] = recur_tail(s, target, form.items[i])
            } else if flow_present(s, form.items[i]) {
                return flow_error(s, form.items[i].span, "a pattern cannot contain control flow")
            }
        }
        if conditional && len(form.items) == 3 {
            if target.exit == .Value || (target.exit == .Return && s.returns.kind != .None) {
                return flow_error(s, span, "a value-producing loop needs an else branch")
            }
            append(&result.items, flow_form("break", span))
        }
        return flow_wrap(steps[:], {result}, span)
    }
    switch target.exit {
    case .Return:
        if s.returns.kind != .None {
            return flow_statement(s, flow_form("return", span, form))
        }
    case .Value:
        return flow_form("do", span, flow_assign(s, target.sink, form), flow_form("break", span))
    case .Discard:
    }
    exit := flow_form("return" if target.exit == .Return else "break", span)
    if form.kind == .Nil { return exit }
    ty, known := obvious_form_type(s.e, form)
    if form.kind != .List || (known && type_text_is_plain_value(s.e, ty)) {
        pair := make_vector_form({make_symbol_form("_", span), form}, span)
        return flow_statement(s, flow_form("let", span, pair, exit))
    }
    return flow_form("do", span, flow_statement(s, form), exit)
}

recur_allocation :: proc(s: ^Flow_Lowering, form: CST_Form, ty: string) -> bool {
    if !type_supports_automatic_native_delete(ty) { return false }
    if flow_head(form, s.masked) == "try" && len(form.items) == 2 {
        // Ask for the same per-result proof used by the checked destructure.
        // A success flag by itself says nothing about ownership.
        call := form.items[1]
        call.try_operand = true
        lifecycle, known := infer_result_lifecycle(s.e, call, 0, 2)
        defer result_lifecycle_delete(&lifecycle)
        return known && lifecycle.kind == .Owned_Delete && lifecycle.condition == .Always
    }
    if type_text_is_slice(ty) && decl_head_name(form) == "make" && len(form.items) == 3 {
        made, _, ok := parse_type_text(form.items[1])
        return ok && made == ty
    }
    if type_text_is_dynamic_array(ty) || type_text_is_map(ty) {
        return form_is_owned_allocation_result(form, s.e) || form_is_owned_constructor_result(form, s.e) ||
               form_is_owned_result(form, s.e)
    }
    if ty == "string" { return form_produces_owned_value(form, s.e) }
    return false
}

recur_shadowed :: proc(s: ^Flow_Lowering, slot: Recur_Slot) -> bool {
    return binding_names_contain(s.lexical_names[slot.scope:], slot.name)
}

recur_source :: proc(s: ^Flow_Lowering, target: ^Recur_Target, value: CST_Form) -> int {
    if value.kind != .Symbol { return -1 }
    name := map_name(value.text)
    for slot, i in target.slots {
        if slot.name != name { continue }
        if recur_shadowed(s, slot) { return -1 }
        return i
    }
    return -1
}

// Stage all arguments in order, then release the old owners which were
// not moved. No slot has changed if an argument exits via try.
recur_jump :: proc(s: ^Flow_Lowering, target: ^Recur_Target, form: CST_Form) -> CST_Form {
    span := form.span
    count := len(target.slots)
    if len(form.items)-1 != count {
        return flow_error(s, span, fmt.aprintf("recur expects %d %s, got %d", count, "argument" if count == 1 else "arguments", len(form.items)-1))
    }
    for &slot in target.slots {
        if slot.indirect || (!slot.owned && !recur_shadowed(s, slot)) { continue }
        ptr := recur_fresh(s, slot.location.span)
        slot.indirect = true
        slot.location = make_symbol_form(fmt.aprintf("%s^", ptr.text), ptr.span)
    }
    staged := make_vector_form(nil, span)
    moved := make([]bool, count)
    stores: [dynamic]CST_Form
    for arg, i in form.items[1:] {
        slot := target.slots[i]
        value := arg
        source := recur_source(s, target, arg)
        // A borrowed buffer or a checked initializer carried unchanged
        // remains in place. Creating an alias here would obscure its owner.
        if source == i && !slot.owned && type_supports_automatic_native_delete(slot.ty) { continue }
        if source >= 0 && target.slots[source].owned {
            if moved[source] || !slot.owned || target.slots[source].ty != slot.ty {
                return flow_error(s, arg.span, "recur must move each owned value to a single compatible slot")
            }
            moved[source] = true
            value = target.slots[source].location
        } else if slot.owned {
            if type_text_is_slice(slot.ty) && decl_head_name(arg) == "make" { value.recur_slice = true }
            if !recur_allocation(s, arg, slot.ty) {
                return flow_error(s, arg.span, "recur expects an owned loop value or a fresh allocation")
            }
        } else if ((type_text_is_dynamic_array(slot.ty) || type_text_is_map(slot.ty)) && source < 0) ||
                  ((slot.ty == "string" || type_text_is_slice(slot.ty)) && recur_allocation(s, arg, slot.ty)) {
            return flow_error(s, arg.span, "recur cannot replace a borrowed value with an unproven owner")
        }
        if slot.ty != "" && !strings.contains(slot.ty, "$") {
            ty, known := obvious_form_type(s.e, arg)
            if known && !callback_type_texts_equivalent(s.e, slot.ty, ty) &&
               !(arg.kind == .Number && is_numeric_scalar_type(slot.ty)) &&
               (type_text_is_plain_value_scalar(slot.ty) || slot.ty == "string") {
                return flow_error(s, arg.span, fmt.aprintf("recur argument %d for %s expects %s, got %s", i+1, slot.name, slot.ty, ty))
            }
        }
        temp := recur_fresh(s, arg.span)
        // Preserve the call-site context for enum selectors, fixed array
        // literals and numerics before any destination changes.
        if type_text_is_plain_value(s.e, slot.ty) || slot.ty == "Data" {
            append(&staged.items, make_symbol_form(fmt.aprintf("%s:", temp.text), arg.span), make_symbol_form(slot.ty, arg.span))
        } else {
            append(&staged.items, temp)
        }
        append(&staged.items, value)
        append(&stores, flow_form("set!", arg.span, slot.location, temp))
    }
    // A fresh invocation starts with zeroed result slots. Explicit recur
    // intentionally preserves partial progress, including across try.
    if form.tail_self {
        for result in s.returns.named {
            name := make_symbol_form(result.name, span)
            append(&stores, flow_form("set!", span, name, flow_form("zero-of", span, name)))
        }
    }
    if len(stores) == 0 { return flow_form("continue", span) }
    block := flow_form("do", span)
    if len(staged.items) > 0 { block = flow_form("let", span, staged) }
    for slot, i in target.slots {
        if slot.owned && !moved[i] {
            append(&block.items, flow_form("delete", span, slot.location))
        }
    }
    append(&block.items, ..stores[:])
    append(&block.items, flow_form("continue", span))
    return flow_statement(s, block)
}
