package kvist

import "core:strings"

// Expression-level blocks would normally become Odin procedures. Materialize
// only their scalar result outside a lexical block so failure still exits
// the source function. Owners acquired inside remain scoped to that block.
Flow_Sink :: struct {
    slot: CST_Form,
    ty: string,
}

flow_assign :: proc(s: ^Flow_Lowering, sink: ^Flow_Sink, item: CST_Form) -> CST_Form {
    branch: [dynamic]Flow_Step
    value := flow_value(s, item, &branch)
    if s.error.message != "" { return {} }
    if t, known := obvious_form_type(s.e, value); known && sink.ty == "" { sink.ty = t }
    assign := flow_form("set!", item.span, sink.slot, value)
    return flow_wrap(branch[:], {assign}, item.span)
}

flow_materialize :: proc(
    s: ^Flow_Lowering, steps: ^[dynamic]Flow_Step, sink: Flow_Sink, block: CST_Form,
) -> CST_Form {
    if s.error.message != "" { return {} }
    span := block.span
    if !type_text_is_plain_value(s.e, sink.ty) {
        return flow_error(s, span, "a block with try or loop needs a known plain result type, or use separate statement branches")
    }
    zero := flow_form("zero", span, make_symbol_form(sink.ty, span))
    bind_local_type(s.e, sink.slot.text, sink.ty, mutable = true)
    append(steps, Flow_Step{bindings = make_vector_form({sink.slot, zero}, span), statement = block, span = span})
    return sink.slot
}

// Evaluate prefixes only on paths that need them. In particular, a nested
// check must not run before an earlier argument or an unselected branch.
flow_conditional :: proc(s: ^Flow_Lowering, form: CST_Form, steps: ^[dynamic]Flow_Step) -> CST_Form {
    span := form.span
    slot := flow_fresh(s, span)
    head := flow_head(form, s.masked)
    if head == "and" || head == "or" {
        if len(form.items) < 3 { return flow_error(s, span, "and and or expect at least two arguments") }
        first := head == "and"
        initial := CST_Form{kind = .Bool, text = "true" if first else "false", span = span}
        append(steps, Flow_Step{bindings = make_vector_form({slot, initial}, span), span = span})
        bind_local_type(s.e, slot.text, "bool", mutable = true)
        for item in form.items[1:] {
            test := slot if first else flow_form("not", span, slot)
            assign := flow_statement(s, flow_form("set!", item.span, slot, item))
            append(steps, Flow_Step{statement = flow_form("if", item.span, test, assign), span = item.span})
        }
        return slot
    }
    if len(form.items) != 4 { return flow_error(s, span, "if in a try expression requires both branches") }
    cond := flow_value(s, form.items[1], steps)
    if !flow_present(s, form.items[2]) && !flow_present(s, form.items[3]) {
        return flow_form("if", span, cond, form.items[2], form.items[3])
    }
    arms: [2]CST_Form
    sink := Flow_Sink{slot = slot}
    for item, i in form.items[2:] { arms[i] = flow_assign(s, &sink, item) }
    return flow_materialize(s, steps, sink, flow_form("if", span, cond, arms[0], arms[1]))
}

flow_value :: proc(s: ^Flow_Lowering, form: CST_Form, steps: ^[dynamic]Flow_Step) -> CST_Form {
    if s.error.message != "" || !flow_present(s, form) { return form }
    head := flow_head(form, s.masked)
    switch head {
    case "loop":
        sink := Flow_Sink{slot = recur_fresh(s, form.span)}
        block := recur_loop(s, form, .Value, &sink)
        return flow_materialize(s, steps, sink, block)
    case "recur": return recur_non_tail(s, form)
    case "try": return try_bind_call(s, form, steps)
    case "if", "and", "or": return flow_conditional(s, form, steps)
    case "let", "do", "block":
        sink := Flow_Sink{slot = flow_fresh(s, form.span)}
        block: CST_Form
        if head == "let" {
            block = flow_lower_let(s, form, &sink)
        } else {
            body := flow_body(s, form.items[1:], &sink)
            block = flow_form(head, form.span, ..body[:])
        }
        return flow_materialize(s, steps, sink, block)
    case "fn":
        parsed, err, valid := parse_proc_literal_form(form)
        if !valid { s.error = err; return {} }
        body, issue := flow_procedure(s.e, parsed.params[:], parsed.returns, parsed.body[:], s.masked)
        if issue.message != "" { s.error = issue; return {} }
        literal := make_list_form(form.items[:len(form.items)-len(parsed.body)], form.span)
        append(&literal.items, ..body[:])
        return literal
    case "match", "type-case", "cond", "defer", "errdefer", "zero-of", "typeid", "size-of",
         "for", "while", "odin-infix", "quote", "quasiquote":
        features := flow_features(form, s.masked, true)
        if .Recur in features { return recur_non_tail(s, form) }
        if .Loop in features { return flow_error(s, form.span, "bind the loop result before using it here") }
        return flow_error(s, form.span, "try requires a source statement or a supported value expression here")
    }
    if form.kind != .List { return flow_error(s, form.span, "bind the result of try or loop before building a collection literal") }
    result := make_list_form(form.items[:], form.span)
    start := 1
    if head == "set!" {
        if len(form.items) < 3 || form.items[1].kind != .Symbol {
            return flow_error(s, form.span, "bind the result of try or loop before assigning to a computed location")
        }
        start = 2
    }
    last := start
    for i in start..<len(form.items) {
        if flow_present(s, form.items[i]) { last = i }
    }
    for i in start..<len(form.items) {
        arg := form.items[i]
        value := flow_value(s, arg, steps)
        if s.error.message != "" { return {} }
        // Taking the address of a local has no observable side effect.
        // Preserve append's direct target so the lifetime pass can track it.
        direct_append := i == 1 && value.kind == .Symbol && strings.has_prefix(value.text, "&") &&
                         strings.index_any(value.text, ".^[") < 0 && form_is_native_append(s.e, form)
        if i < last && !direct_append && (value.kind == .List || value.kind == .Symbol) && flow_head(arg, s.masked) != "try" {
            temp := flow_fresh(s, arg.span)
            append(steps, Flow_Step{bindings = make_vector_form({temp, value}, arg.span), span = arg.span})
            if ty, ok := obvious_form_type(s.e, value); ok { bind_local_type(s.e, temp.text, ty) }
            value = temp
        }
        result.items[i] = value
    }
    return result
}

flow_statement :: proc(s: ^Flow_Lowering, form: CST_Form) -> CST_Form {
    if !flow_present(s, form) || s.error.message != "" { return form }
    if form.tail_self { return recur_jump(s, s.function_target, form) }
    steps: [dynamic]Flow_Step
    head := flow_head(form, s.masked)
    span := form.span
    switch head {
    case "let": return flow_lower_let(s, form)
    case "try":
        _ = try_bind_call(s, form, &steps, statement = true)
        return flow_wrap(steps[:], nil, span)
    case "do", "block":
        body := flow_body(s, form.items[1:])
        return flow_form(head, span, ..body[:])
    case "if":
        if len(form.items) < 3 || len(form.items) > 4 { return flow_error(s, span, "if expects a test and one or two branches") }
        test := flow_value(s, form.items[1], &steps)
        branches := flow_body(s, form.items[2:])
        result := flow_form(head, span, test)
        append(&result.items, ..branches[:])
        return flow_wrap(steps[:], {result}, span)
    case "match", "type-case":
        if len(form.items) < 4 { return flow_error(s, span, "expected a subject and branches") }
        result := make_list_form(form.items[:], span)
        result.items[1] = flow_value(s, form.items[1], &steps)
        for i in 2..<len(form.items) {
            if i%2 == 1 || i == len(form.items)-1 {
                result.items[i] = flow_statement(s, form.items[i])
            } else if flow_present(s, form.items[i]) {
                return flow_error(s, form.items[i].span, "try cannot appear in a pattern")
            }
        }
        return flow_wrap(steps[:], {result}, span)
    case "loop": return recur_loop(s, form, .Discard)
    case "recur": return recur_non_tail(s, form)
    case "for", "while":
        if len(form.items) < 3 { return flow_error(s, span, "invalid loop with try") }
        clause := form.items[1]
        result := flow_form(head, span, clause)
        if flow_present(s, clause) {
            if head == "while" {
                result.items[1] = {kind = .Bool, text = "true", span = clause.span}
                guard := flow_form("if", clause.span, flow_form("not", span, clause), flow_form("break", span))
                append(&result.items, flow_statement(s, guard))
            } else if head == "for" && clause.kind == .Vector && len(clause.items) >= 2 &&
                      len(clause.items) <= 3 && flow_present(s, clause.items[len(clause.items)-1]) {
                header := make_vector_form(clause.items[:], clause.span)
                last := len(header.items)-1
                header.items[last] = flow_value(s, clause.items[last], &steps)
                result.items[1] = header
            } else {
                return flow_error(s, clause.span, "use try before the loop or in its body")
            }
        }
        body := flow_body(s, form.items[2:])
        append(&result.items, ..body[:])
        return flow_wrap(steps[:], {result}, span)
    }
    value := flow_value(s, form, &steps)
    return flow_wrap(steps[:], {value}, span)
}
