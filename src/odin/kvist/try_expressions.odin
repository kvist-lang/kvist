package kvist

import "core:strings"

// Expression-level blocks would normally become Odin procedures. Materialize
// only their scalar result outside a lexical block so failure still exits
// the source function. Owners acquired inside remain scoped to that block.
Try_Sink :: struct {
    slot: CST_Form,
    ty: string,
}

try_assign :: proc(s: ^Try_Lowering, sink: ^Try_Sink, item: CST_Form) -> CST_Form {
    branch: [dynamic]Try_Step
    value := try_value(s, item, &branch)
    if s.error.message != "" { return {} }
    if t, known := obvious_form_type(s.e, value); known && sink.ty == "" { sink.ty = t }
    assign := try_form("set!", item.span, sink.slot, value)
    return try_wrap(branch[:], {assign}, item.span)
}

try_materialize :: proc(
    s: ^Try_Lowering, steps: ^[dynamic]Try_Step, sink: Try_Sink, block: CST_Form,
) -> CST_Form {
    if s.error.message != "" { return {} }
    span := block.span
    if !type_text_is_plain_value_scalar(sink.ty) {
        return try_error(s, span, "try in a block value requires a known scalar result, or use separate statement branches")
    }
    zero := try_form("zero", span, make_symbol_form(sink.ty, span))
    bind_local_type(s.e, sink.slot.text, sink.ty, mutable = true)
    append(steps, Try_Step{bindings = make_vector_form({sink.slot, zero}, span), statement = block, span = span})
    return sink.slot
}

// Evaluate prefixes only on paths that need them. In particular, a nested
// check must not run before an earlier argument or an unselected branch.
try_conditional :: proc(s: ^Try_Lowering, form: CST_Form, steps: ^[dynamic]Try_Step) -> CST_Form {
    span := form.span
    slot := try_fresh(s, span)
    head := decl_head_name(form)
    if head == "and" || head == "or" {
        if len(form.items) < 3 { return try_error(s, span, "and and or expect at least two arguments") }
        first := head == "and"
        initial := CST_Form{kind = .Bool, text = "true" if first else "false", span = span}
        append(steps, Try_Step{bindings = make_vector_form({slot, initial}, span), span = span})
        bind_local_type(s.e, slot.text, "bool", mutable = true)
        for item in form.items[1:] {
            test := slot if first else try_form("not", span, slot)
            assign := try_statement(s, try_form("set!", item.span, slot, item))
            append(steps, Try_Step{statement = try_form("if", item.span, test, assign), span = item.span})
        }
        return slot
    }
    if len(form.items) != 4 { return try_error(s, span, "if in a try expression requires both branches") }
    cond := try_value(s, form.items[1], steps)
    if !try_present(form.items[2]) && !try_present(form.items[3]) {
        return try_form("if", span, cond, form.items[2], form.items[3])
    }
    arms: [2]CST_Form
    sink := Try_Sink{slot = slot}
    for item, i in form.items[2:] { arms[i] = try_assign(s, &sink, item) }
    return try_materialize(s, steps, sink, try_form("if", span, cond, arms[0], arms[1]))
}

try_value :: proc(s: ^Try_Lowering, form: CST_Form, steps: ^[dynamic]Try_Step) -> CST_Form {
    if s.error.message != "" || !try_present(form) { return form }
    head := decl_head_name(form)
    switch head {
    case "try": return try_bind_call(s, form, steps)
    case "if", "and", "or": return try_conditional(s, form, steps)
    case "let", "do", "block":
        sink := Try_Sink{slot = try_fresh(s, form.span)}
        block: CST_Form
        if head == "let" {
            block = try_lower_let(s, form, &sink)
        } else {
            body := try_body(s, form.items[1:], &sink)
            block = try_form(head, form.span, ..body[:])
        }
        return try_materialize(s, steps, sink, block)
    case "fn":
        parsed, err, valid := parse_proc_literal_form(form)
        if !valid { s.error = err; return {} }
        body, issue := try_procedure(s.e, parsed.params[:], parsed.returns, parsed.body[:])
        if issue.message != "" { s.error = issue; return {} }
        literal := make_list_form(form.items[:len(form.items)-len(parsed.body)], form.span)
        append(&literal.items, ..body[:])
        return literal
    case "match", "type-case", "cond", "loop", "defer", "errdefer", "zero-of", "typeid", "size-of",
         "for", "while", "odin-infix", "quote", "quasiquote":
        return try_error(s, form.span, "try requires a source statement or a supported value expression here")
    }
    if form.kind != .List { return try_error(s, form.span, "bind the result of try before building a collection literal") }
    result := make_list_form(form.items[:], form.span)
    start := 1
    if head == "set!" {
        if len(form.items) < 3 || form.items[1].kind != .Symbol {
            return try_error(s, form.span, "bind the result of try before assigning to a computed location")
        }
        start = 2
    }
    last := start
    for i in start..<len(form.items) {
        if try_present(form.items[i]) { last = i }
    }
    for i in start..<len(form.items) {
        arg := form.items[i]
        value := try_value(s, arg, steps)
        if s.error.message != "" { return {} }
        // Taking the address of a local has no observable side effect.
        // Preserve append's direct target so the lifetime pass can track it.
        direct_append := i == 1 && value.kind == .Symbol && strings.has_prefix(value.text, "&") &&
                         strings.index_any(value.text, ".^[") < 0 && form_is_native_append(s.e, form)
        if i < last && !direct_append && (value.kind == .List || value.kind == .Symbol) && decl_head_name(arg) != "try" {
            temp := try_fresh(s, arg.span)
            append(steps, Try_Step{bindings = make_vector_form({temp, value}, arg.span), span = arg.span})
            if ty, ok := obvious_form_type(s.e, value); ok { bind_local_type(s.e, temp.text, ty) }
            value = temp
        }
        result.items[i] = value
    }
    return result
}

try_statement :: proc(s: ^Try_Lowering, form: CST_Form) -> CST_Form {
    if !try_present(form) || s.error.message != "" { return form }
    steps: [dynamic]Try_Step
    head := decl_head_name(form)
    span := form.span
    switch head {
    case "let": return try_lower_let(s, form)
    case "try":
        _ = try_bind_call(s, form, &steps, statement = true)
        return try_wrap(steps[:], nil, span)
    case "do", "block":
        body := try_body(s, form.items[1:])
        return try_form(head, span, ..body[:])
    case "if":
        if len(form.items) < 3 || len(form.items) > 4 { return try_error(s, span, "if expects a test and one or two branches") }
        test := try_value(s, form.items[1], &steps)
        branches := try_body(s, form.items[2:])
        result := try_form(head, span, test)
        append(&result.items, ..branches[:])
        return try_wrap(steps[:], {result}, span)
    case "match", "type-case":
        if len(form.items) < 4 { return try_error(s, span, "expected a subject and branches") }
        result := make_list_form(form.items[:], span)
        result.items[1] = try_value(s, form.items[1], &steps)
        for i in 2..<len(form.items) {
            if i%2 == 1 || i == len(form.items)-1 {
                result.items[i] = try_statement(s, form.items[i])
            } else if try_present(form.items[i]) {
                return try_error(s, form.items[i].span, "try cannot appear in a pattern")
            }
        }
        return try_wrap(steps[:], {result}, span)
    case "for", "while", "loop":
        if len(form.items) < 3 { return try_error(s, span, "invalid loop with try") }
        clause := form.items[1]
        result := try_form(head, span, clause)
        if try_present(clause) {
            if head == "while" {
                result.items[1] = {kind = .Bool, text = "true", span = clause.span}
                guard := try_form("if", clause.span, try_form("not", span, clause), try_form("break", span))
                append(&result.items, try_statement(s, guard))
            } else if head == "for" && clause.kind == .Vector && len(clause.items) >= 2 &&
                      len(clause.items) <= 3 && try_present(clause.items[len(clause.items)-1]) {
                header := make_vector_form(clause.items[:], clause.span)
                last := len(header.items)-1
                header.items[last] = try_value(s, clause.items[last], &steps)
                result.items[1] = header
            } else {
                return try_error(s, clause.span, "use try before the loop or in its body")
            }
        }
        body := try_body(s, form.items[2:])
        append(&result.items, ..body[:])
        return try_wrap(steps[:], {result}, span)
    }
    value := try_value(s, form, &steps)
    return try_wrap(steps[:], {value}, span)
}
