package kvist

import "core:fmt"
import "core:strings"

// Lower before ownership inference. A checked call is an ordinary
// destructure and a guarded source-level return. Keeping these statements
// outside expression helpers gives the lifetime pass the real exit edges.
Try_Lowering :: struct {
    e: ^Emitter,
    returns: Return_Spec,
    names: map[string]bool,
    counter: int,
    status_target: string,
    error: Compile_Error,
}

Try_Step :: struct {
    bindings: CST_Form,
    statement: CST_Form,
    span: Span,
}

try_present :: proc(form: CST_Form) -> bool {
    if len(form.items) == 0 { return false }
    if form.kind == .List {
        switch decl_head_name(form) {
        case "quote", "quasiquote": return false
        case "try": return !form.items[0].local_call
        }
    }
    for item in form.items {
        if try_present(item) { return true }
    }
    return false
}

try_collect_names :: proc(s: ^Try_Lowering, form: CST_Form) {
    if form.kind == .Symbol {
        name := strings.trim_suffix(form.text, ":")
        if i := strings.index_any(name, ".^["); i > 0 { name = name[:i] }
        s.names[map_name(name)] = true
    }
    for item in form.items { try_collect_names(s, item) }
}

try_fresh :: proc(s: ^Try_Lowering, span: Span) -> CST_Form {
    for {
        s.counter += 1
        name := fmt.aprintf("kvist_try_%d", s.counter)
        if name not_in s.names { return make_symbol_form(name, span) }
    }
}

try_error :: proc(s: ^Try_Lowering, span: Span, message: string) -> CST_Form {
    if s.error.message == "" { s.error = {message = message, span = span} }
    return {}
}

try_form :: proc(head: string, span: Span, args: ..CST_Form) -> CST_Form {
    result := CST_Form{kind = .List, span = span}
    append(&result.items, make_symbol_form(head, span))
    append(&result.items, ..args)
    return result
}

// Each step scopes the rest of the expression. Consecutive bindings before
// a guard stay in one vector, keeping source visibility and cleanup order.
try_wrap :: proc(steps: []Try_Step, body: []CST_Form, span: Span) -> CST_Form {
    tail := body
    inner: [1]CST_Form
    for i := len(steps)-1; i >= 0; i -= 1 {
        step := steps[i]
        block := try_form("do", step.span)
        if step.bindings.kind == .Vector { block = try_form("let", step.span, step.bindings) }
        if len(step.statement.items) > 0 { append(&block.items, step.statement) }
        append(&block.items, ..tail)
        inner[0] = block
        tail = inner[:]
    }
    if len(tail) == 1 { return tail[0] }
    return try_form("do", span, ..tail)
}

try_bind_call :: proc(
    s: ^Try_Lowering, form: CST_Form, steps: ^[dynamic]Try_Step,
    target: CST_Form = {}, statement := false, markers: []CST_Form = nil, expected := "",
) -> CST_Form {
    if len(form.items) != 2 {
        return try_error(s, form.span, "try expects exactly one call")
    }
    call := try_value(s, form.items[1], steps)
    if s.error.message != "" { return {} }
    contract, issue, valid := try_call_contract(s.e, call, s.returns)
    if !valid { s.error = issue; return {} }
    defer delete(contract.types)
    n := len(contract.types)-1
    if expected != "" && n == 1 && !callback_type_texts_equivalent(s.e, contract.types[0], expected) {
        return try_error(s, target.span, fmt.aprintf("try yields %s, expected %s", contract.types[0], expected))
    }
    if n == 0 && !statement {
        return try_error(s, form.span, "try on an error-only call is a statement and produces no value")
    }
    if n > 0 && statement {
        return try_error(s, form.span, "try produces a value here, bind it with let or use it in an expression")
    }
    status := try_fresh(s, form.span)
    value := target
    pattern := status
    if n > 0 {
        names: [dynamic]CST_Form
        if target.kind == .Vector {
            if len(target.items) != n {
                return try_error(s, target.span, fmt.aprintf("try yields %d values, got %d bindings", n, len(target.items)))
            }
            for name in target.items {
                if name.kind != .Symbol {
                    return try_error(s, name.span, "try expects a name for each returned value")
                }
                // A discarded result can still own a partial allocation.
                append(&names, try_fresh(s, name.span) if name.text == "_" else name)
            }
        } else {
            if n != 1 {
                return try_error(s, form.span, fmt.aprintf("try yields %d values, use a let destructuring vector", n))
            }
            if value.kind != .Symbol || value.text == "_" { value = try_fresh(s, form.span) }
            append(&names, value)
        }
        for name, i in names { bind_local_type(s.e, map_name(name.text), contract.types[i]) }
        append(&names, status)
        pattern = make_vector_form(names[:], form.span)
    }
    call.try_operand = true
    pair: [dynamic]CST_Form
    append(&pair, pattern, call)
    append(&pair, ..markers)
    failed := try_form("not", form.span, status)
    if !contract.boolean {
        failed = try_form("!=", form.span, status, CST_Form{kind = .Nil, text = "nil", span = form.span})
    }
    exit := try_form("return", form.span)
    exit.try_operand = true
    if s.returns.kind == .Named {
        assign := try_form("set!", form.span, make_symbol_form(s.status_target, form.span), status)
        exit = try_form("do", form.span, assign, exit)
    } else {
        append(&exit.items, status)
    }
    guard := try_form("if", form.span, failed, exit)
    append(steps, Try_Step{bindings = make_vector_form(pair[:], form.span), statement = guard, span = form.span})
    return value
}

try_lower_let :: proc(s: ^Try_Lowering, form: CST_Form, sink: ^Try_Sink = nil) -> CST_Form {
    if len(form.items) < 3 { return try_error(s, form.span, "let expects bindings and body") }
    vector := form.items[1]
    ends: [dynamic]int
    bindings, issue, valid := parse_let_bindings(vector, &ends)
    if !valid { s.error = issue; return {} }
    push_local_type_scope(s.e)
    defer pop_local_type_scope(s.e)
    steps: [dynamic]Try_Step
    start := 0
    group: [dynamic]CST_Form
    for b, i in bindings {
        end := ends[i]
        stop := end
        if b.defer_with_cleanup { stop -= 2 }
        if b.deferred_delete || b.err_deferred_delete { stop -= 1 }
        if b.is_result_binding { stop -= 1 }
        if try_present(b.value) {
            if len(group) > 0 {
                append(&steps, Try_Step{bindings = make_vector_form(group[:], form.span), span = form.span})
                group = nil
            }
            if decl_head_name(b.value) == "try" {
                if b.is_result_binding || b.is_data_destructure {
                    return try_error(s, b.target_span, "try expects a name or a vector of names without an or-* guard")
                }
                target := b.target
                if b.is_typed { target.text = strings.trim_suffix(target.text, ":") }
                _ = try_bind_call(s, b.value, &steps, target, markers = vector.items[stop:end], expected = b.ty)
                if s.error.message != "" { return {} }
                start = end
                continue
            }
            value := try_value(s, b.value, &steps)
            if s.error.message != "" { return {} }
            append(&group, ..vector.items[start:stop-1])
            append(&group, value)
            append(&group, ..vector.items[stop:end])
            updated := b
            updated.value = value
            bind_obvious_binding_types(s.e, updated)
        } else {
            append(&group, ..vector.items[start:end])
            bind_obvious_binding_types(s.e, b)
        }
        start = end
    }
    if len(group) > 0 { append(&steps, Try_Step{bindings = make_vector_form(group[:], form.span), span = form.span}) }
    body := try_body(s, form.items[2:], sink)
    return try_wrap(steps[:], body[:], form.span)
}

try_body :: proc(s: ^Try_Lowering, body: []CST_Form, sink: ^Try_Sink = nil) -> (result: [dynamic]CST_Form) {
    for item, i in body {
        if sink != nil && i == len(body)-1 {
            append(&result, try_assign(s, sink, item))
            return
        }
        if s.error.message != "" { return }
        append(&result, try_statement(s, item))
    }
    return
}

try_procedure :: proc(
    e: ^Emitter, params: []Param, returns: Return_Spec, body: []CST_Form,
) -> ([dynamic]CST_Form, Compile_Error) {
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    s := Try_Lowering{e = e, returns = returns}
    for param in params {
        bind_local_type(e, param.name, param.ty, param.ownership)
        s.names[param.name] = true
    }
    for form in body { try_collect_names(&s, form) }
    nested_scope := false
    capture: CST_Form
    for slot, i in returns.named {
        // Protect a named status from shadowing in a nested source scope.
        // Capture its address before introducing any of the local names.
        used := slot.name in s.names
        nested_scope = nested_scope || used
        s.names[slot.name] = true
        bind_local_type(e, slot.name, slot.ty)
        if i == len(returns.named)-1 {
            s.status_target = slot.name
            if used {
                span := body[0].span
                ptr := try_fresh(&s, span)
                addr := try_form("addr", span, make_symbol_form(slot.name, span))
                capture = make_vector_form({ptr, addr}, span)
                s.status_target = fmt.aprintf("%s^", ptr.text)
            }
        }
    }
    result := try_body(&s, body)
    if s.error.message != "" { return nil, s.error }
    if nested_scope {
        span := body[0].span
        block := try_form("do", span, ..result[:])
        if capture.kind == .Vector { block = try_form("let", span, capture, block) }
        result = nil
        append(&result, block)
    }
    return result, {}
}

lower_try_declarations :: proc(decls: []IR_Decl) -> (Compile_Error, bool) {
    for decl in decls {
        if decl.kind == .Proc && decl.proc_decl.name == "try" { return {}, true }
    }
    features: Emitter_Features
    cache: Emitter_Import_Cache
    e := Emitter{decls = decls, features = &features, import_cache = &cache}
    initialized := false
    defer if initialized { emitter_import_cache_delete(&cache) }
    for &decl in decls {
        if decl.kind == .Const && try_present(decl.const_decl.value) ||
           decl.kind == .Var && try_present(decl.var_decl.value) {
            return {message = "try requires an enclosing function returning a status", span = decl.span,
                    source_file = decl.source_file, source_path = decl.source_path}, false
        }
        if decl.kind != .Proc { continue }
        p := &decl.proc_decl
        found := false
        for f in p.body { if try_present(f) { found = true; break } }
        if !found { continue }
        if !initialized {
            emitter_import_cache_init(&cache)
            for other in decls {
                if other.kind == .Struct { append(&e.structs, other.struct_decl) }
                if other.kind == .Union { append(&e.unions, other.union_decl) }
            }
            initialized = true
        }
        result, issue := try_procedure(&e, p.params[:], p.returns, p.body[:])
        if issue.message != "" {
            issue.source_path, issue.source_file = decl.source_path, decl.source_file
            return issue, false
        }
        p.body = result
    }
    return {}, true
}
