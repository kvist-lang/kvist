package kvist

import "core:strings"

// A direct call can reuse the function's frame only when returning from
// the call would do no more work. Mark calls on a copy of the affected
// paths, leaving the source tree (and ordinary recursive calls) intact.
Tail_Calls :: struct {
    e: ^Emitter,
    p: ^Proc_Decl,
    masked: Flow_Features,
}

tail_call_frame_observed :: proc(form: CST_Form) -> bool {
    if form.kind == .Symbol { return strings.has_prefix(form.text, "&") }
    switch decl_head_name(form) {
    case "quote", "quasiquote", "fn": return false
    case "addr", "odin": return true
    }
    for item in form.items { if tail_call_frame_observed(item) { return true } }
    return false
}

// A view into a parameter survives a jump. A view into an iteration's
// temporary storage could dangle as soon as the current scope closes.
tail_call_argument :: proc(s: Tail_Calls, param: Param, arg: CST_Form) -> bool {
    if param.name == "_" || param.name == "" || param.ownership == .Owned ||
       strings.contains(param.ty, "$") || strings.has_prefix(param.ty, "..") { return false }
    if type_text_is_plain_value(s.e, param.ty) { return true }
    base := arg
    if type_text_is_slice(param.ty) || param.ty == "string" {
        if param.ty == "string" && arg.kind == .String { return true }
        if decl_head_name(arg) == "__kvist_slice" && len(arg.items) >= 2 { base = arg.items[1] }
    } else if !strings.has_prefix(param.ty, "^") && param.ty != "rawptr" &&
              !type_text_is_dynamic_array(param.ty) && !type_text_is_map(param.ty) {
        return false
    }
    if base.kind != .Symbol { return false }
    name := map_name(base.text)
    defer delete(name)
    for source in s.p.params {
        if source.name == name && source.ty == param.ty { return true }
    }
    return false
}

tail_call_matches :: proc(s: Tail_Calls, form: CST_Form) -> bool {
    head := flow_head(form, s.masked)
    if head == "" || len(form.items)-1 != len(s.p.params) || strings.index_any(head, "./") >= 0 { return false }
    name := s.p.name
    if head != name {
        if strings.index_any(head, "-?!") < 0 && escaped_odin_keyword(head) == "" { return false }
        mapped := map_name(head)
        defer delete(mapped)
        if mapped != name { return false }
    }
    callee, found := find_proc_decl(s.e, name)
    if !found || callee != s.p || first_keyword_arg_tail_start(form.items[1:]) >= 0 { return false }
    for param, i in s.p.params {
        if param.name == name || !tail_call_argument(s, param, form.items[i+1]) { return false }
    }
    return true
}

tail_call_shadowed :: proc(s: Tail_Calls, names: []string, pattern := false) -> bool {
    if binding_names_contain(names, s.p.name) { return true }
    for slot in s.p.returns.named {
        if binding_names_contain(names, slot.name) { return true }
    }
    for param in s.p.params {
        if !binding_names_contain(names, param.name) { continue }
        // A let may shadow a scalar slot. recur_jump captures the outer
        // location. Pattern captures have no such location in flow lowering.
        if pattern || !type_text_is_plain_value(s.e, param.ty) { return true }
    }
    return false
}

tail_call_scope_barrier :: proc(form: CST_Form) -> bool {
    // A local declaration can replace the callee or a parameter. Pending
    // defers must run after the recursive invocation returns.
    switch decl_head_name(form) {
    case "defer", "errdefer", "def", "defvar": return true
    }
    return false
}

tail_call_let_safe :: proc(s: Tail_Calls, vector: CST_Form) -> bool {
    bindings, _, valid := parse_let_bindings(vector)
    defer delete(bindings)
    if !valid { return false }
    names: [dynamic]string
    defer delete(names)
    for b in bindings {
        if b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup ||
           binding_value_produces_owned_value(b, s.e) { return false }
        binding_declared_names_append(b, &names)
    }
    return !tail_call_shadowed(s, names[:])
}

tail_call_pattern_safe :: proc(s: Tail_Calls, head: string, pattern: CST_Form) -> bool {
    if head == "type-case" {
        _, name, ignored, _, valid := case_type_payload_pattern(pattern)
        return valid && (ignored || !tail_call_shadowed(s, {name}, true))
    }
    names: [dynamic]string
    defer delete(names)
    _, valid := validate_match_pattern(pattern, &names)
    return valid && !tail_call_shadowed(s, names[:], true)
}

tail_call_form :: proc(s: Tail_Calls, form: CST_Form, tail: bool) -> (CST_Form, bool) {
    head := flow_head(form, s.masked)
    if head == "" { return form, false }
    sequence := false
    start := 2
    switch head {
    case "return":
        if len(form.items) != 2 { return form, false }
        // In the final position the enclosing function already returns
        // every branch. Earlier returns must keep their explicit exit.
        if tail && s.p.returns.kind != .None {
            child, changed := tail_call_form(s, form.items[1], true)
            if changed { return child, true }
            return form, false
        }
        if !tail_call_matches(s, form.items[1]) { return form, false }
        call := form.items[1]
        call.tail_self = true
        return call, true
    case "let": sequence = true
    case "do", "block": sequence = true; start = 1
    case "if", "match", "type-case":
    case:
        if !tail || !tail_call_matches(s, form) { return form, false }
        call := form
        call.tail_self = true
        return call, true
    }

    result := form
    changed := false
    for i in start..<len(form.items) {
        item := form.items[i]
        if sequence {
            if tail_call_scope_barrier(item) { break }
        } else if head != "if" && i%2 == 0 && i != len(form.items)-1 { continue }
        child, ok := tail_call_form(s, item, tail && (!sequence || i == len(form.items)-1))
        if !ok { continue }
        if (head == "match" || head == "type-case") && i%2 == 1 &&
           !tail_call_pattern_safe(s, head, form.items[i-1]) { continue }
        if !changed {
            if head == "let" && !tail_call_let_safe(s, form.items[1]) { return form, false }
            result.items = nil
            append(&result.items, ..form.items[:])
            changed = true
        }
        result.items[i] = child
    }
    return result, changed
}

mark_tail_calls :: proc(e: ^Emitter, p: ^Proc_Decl, masked: Flow_Features) -> bool {
    if p.operation_member { return false }
    for slot in p.returns.named {
        if slot.name == p.name || slot.name == "_" || !type_text_is_plain_value_scalar(slot.ty) { return false }
    }
    s := Tail_Calls{e, p, masked}
    body: [dynamic]CST_Form
    for item, i in p.body {
        if tail_call_scope_barrier(item) { break }
        result, changed := tail_call_form(s, item, i == len(p.body)-1)
        if !changed { continue }
        if body == nil {
            for f in p.body { if tail_call_frame_observed(f) { return false } }
            for param in p.params {
                if body_assigns_name(p.body[:], param.name) { return false }
            }
            append(&body, ..p.body[:])
        }
        body[i] = result
    }
    if body == nil { return false }
    p.body = body
    return true
}
