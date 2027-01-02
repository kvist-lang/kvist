package kvist

import "core:fmt"
import "core:strings"

// Lower before ownership inference. A checked call is an ordinary
// destructure and a guarded source-level return. Keeping these statements
// outside expression helpers gives the lifetime pass the real exit edges.
Flow_Lowering :: struct {
    e: ^Emitter,
    procedure: ^Proc_Decl,
    masked: Flow_Features,
    returns: Return_Spec,
    names: map[string]bool,
    counter: int,
    status_target: string,
    function_target: ^Recur_Target,
    lexical_names: [dynamic]string,
    error: Compile_Error,
}

Flow_Step :: struct {
    bindings: CST_Form,
    statement: CST_Form,
    span: Span,
}

Flow_Feature :: enum {Try, Loop, Recur}
Flow_Features :: bit_set[Flow_Feature; u8]

flow_head :: proc(form: CST_Form, masked: Flow_Features) -> string {
    head := decl_head_name(form)
    if head == "" || form.items[0].local_call { return "" }
    if (head == "try" && .Try in masked) || (head == "loop" && .Loop in masked) ||
       (head == "recur" && .Recur in masked) { return "" }
    return head
}

// The enclosing target cannot see recurrence inside a nested loop or fn.
flow_features :: proc(form: CST_Form, masked: Flow_Features, current := false) -> (result: Flow_Features) {
    if form.tail_self { result += {.Recur} }
    if len(form.items) == 0 { return }
    switch flow_head(form, masked) {
    case "quote", "quasiquote": return
    case "try": result += {.Try}
    case "loop":
        result += {.Loop}
        if current { return }
    case "fn": if current { return }
    case "recur": result += {.Recur}
    }
    for item in form.items { result += flow_features(item, masked, current) }
    return
}

flow_present :: proc(s: ^Flow_Lowering, form: CST_Form) -> bool {
    return flow_features(form, s.masked) != {}
}

flow_collect_names :: proc(s: ^Flow_Lowering, form: CST_Form) {
    if form.kind == .Symbol {
        name := strings.trim_suffix(form.text, ":")
        if i := strings.index_any(name, ".^["); i > 0 { name = name[:i] }
        s.names[map_name(name)] = true
    }
    for item in form.items { flow_collect_names(s, item) }
}

flow_fresh :: proc(s: ^Flow_Lowering, span: Span) -> CST_Form {
    for {
        s.counter += 1
        name := fmt.aprintf("kvist_try_%d", s.counter)
        if name not_in s.names { return make_symbol_form(name, span) }
    }
}

flow_error :: proc(s: ^Flow_Lowering, span: Span, message: string) -> CST_Form {
    if s.error.message == "" { s.error = {message = message, span = span} }
    return {}
}

flow_form :: proc(head: string, span: Span, args: ..CST_Form) -> CST_Form {
    result := CST_Form{kind = .List, span = span}
    append(&result.items, make_symbol_form(head, span))
    append(&result.items, ..args)
    return result
}

// Each step scopes the rest of the expression. Consecutive bindings before
// a guard stay in one vector, keeping source visibility and cleanup order.
flow_wrap :: proc(steps: []Flow_Step, body: []CST_Form, span: Span) -> CST_Form {
    tail := body
    inner: [1]CST_Form
    for i := len(steps)-1; i >= 0; i -= 1 {
        step := steps[i]
        block := flow_form("do", step.span)
        if step.bindings.kind == .Vector { block = flow_form("let", step.span, step.bindings) }
        if len(step.statement.items) > 0 { append(&block.items, step.statement) }
        append(&block.items, ..tail)
        inner[0] = block
        tail = inner[:]
    }
    if len(tail) == 1 { return tail[0] }
    return flow_form("do", span, ..tail)
}

// Look up the actual binding in the current sequence of lowered lets.
// No fact crosses a shadow, a write, an address escape or opaque code.
flow_fixed_record :: proc(s: ^Flow_Lowering, steps: []Flow_Step, arg: CST_Form) -> bool {
    if arg.kind != .Symbol || s.procedure == nil { return false }
    name := map_name(arg.text)
    defer delete(name)
    for i := len(steps)-1; i >= 0; i -= 1 {
        vector := steps[i].bindings
        if vector.kind != .Vector || len(vector.items) < 2 { continue }
        target := vector.items[0]
        if target.kind == .Vector && vector.items[1].try_operand {
            for item in target.items {
                if !result_symbol_maps_to_name(item, name) { continue }
                if !item.fixed_record || storage_has_opaque_code(s.procedure.body[:]) { return false }
                ty, known := lookup_local_type(s.e, name)
                if !known { return false }
                proof := Result_Path_Proof{e = s.e, fixed_record = true, seen = make(map[Result_Dependency_Key]bool)}
                defer delete(proof.seen)
                frame := Result_Path_Frame{proof = &proof, key = {decl = s.procedure}}
                return result_path_stable(frame, name, ty, s.procedure.body[:])
            }
            continue
        }
        bindings, _, parsed := parse_let_bindings(vector)
        defer delete(bindings)
        if !parsed { return false }
        for binding in bindings {
            if binding_declares_mapped_name(binding, name) { return false }
        }
    }
    return false
}

try_bind_call :: proc(
    s: ^Flow_Lowering, form: CST_Form, steps: ^[dynamic]Flow_Step,
    target: CST_Form = {}, statement := false, markers: []CST_Form = nil, expected := "",
) -> CST_Form {
    if len(form.items) != 2 {
        return flow_error(s, form.span, "try expects exactly one call")
    }
    call := flow_value(s, form.items[1], steps)
    if s.error.message != "" { return {} }
    copied := false
    if len(steps^) > 0 && len(call.items) > 1 {
        for arg, i in call.items[1:] {
            if !flow_fixed_record(s, steps^[:], arg) { continue }
            if !copied {
                items := call.items
                call.items = nil
                append(&call.items, ..items[:])
                copied = true
            }
            call.items[i+1].fixed_record = true
        }
    }
    contract, issue, valid := try_call_contract(s.e, call, s.returns, s.procedure)
    if !valid { s.error = issue; return {} }
    defer delete(contract.types)
    n := len(contract.types)-1
    if expected != "" && n == 1 && !callback_type_texts_equivalent(s.e, contract.types[0], expected) {
        return flow_error(s, target.span, fmt.aprintf("try yields %s, expected %s", contract.types[0], expected))
    }
    if n == 0 && !statement {
        return flow_error(s, form.span, "try on an error-only call is a statement and produces no value")
    }
    if n > 0 && statement {
        return flow_error(s, form.span, "try produces a value here, bind it with let or use it in an expression")
    }
    status := flow_fresh(s, form.span)
    value := target
    pattern := status
    if n > 0 {
        names: [dynamic]CST_Form
        if target.kind == .Vector {
            if len(target.items) != n {
                return flow_error(s, target.span, fmt.aprintf("try yields %d values, got %d bindings", n, len(target.items)))
            }
            for name in target.items {
                if name.kind != .Symbol {
                    return flow_error(s, name.span, "try expects a name for each returned value")
                }
                // A discarded result can still own a partial allocation.
                append(&names, flow_fresh(s, name.span) if name.text == "_" else name)
            }
        } else {
            if n != 1 {
                return flow_error(s, form.span, fmt.aprintf("try yields %d values, use a let destructuring vector", n))
            }
            if value.kind != .Symbol || value.text == "_" { value = flow_fresh(s, form.span) }
            append(&names, value)
        }
        for &name, i in names {
            name.fixed_record = i < 64 && contract.fixed_records & (u64(1) << uint(i)) != 0
            bind_local_type(s.e, map_name(name.text), contract.types[i])
        }
        append(&names, status)
        pattern = make_vector_form(names[:], form.span)
    }
    call.try_operand = true
    pair: [dynamic]CST_Form
    append(&pair, pattern, call)
    append(&pair, ..markers)
    failed := flow_form("not", form.span, status)
    if !contract.boolean {
        failed = flow_form("!=", form.span, status, CST_Form{kind = .Nil, text = "nil", span = form.span})
    }
    exit := flow_form("return", form.span)
    exit.try_operand = true
    if s.returns.kind == .Named {
        assign := flow_form("set!", form.span, make_symbol_form(s.status_target, form.span), status)
        exit = flow_form("do", form.span, assign, exit)
    } else {
        append(&exit.items, status)
    }
    guard := flow_form("if", form.span, failed, exit)
    append(steps, Flow_Step{bindings = make_vector_form(pair[:], form.span), statement = guard, span = form.span})
    return value
}

flow_lower_let :: proc(s: ^Flow_Lowering, form: CST_Form, sink: ^Flow_Sink = nil, target: ^Recur_Target = nil) -> CST_Form {
    if len(form.items) < 3 { return flow_error(s, form.span, "let expects bindings and body") }
    vector := form.items[1]
    ends: [dynamic]int
    bindings, issue, valid := parse_let_bindings(vector, &ends)
    if !valid { s.error = issue; return {} }
    push_local_type_scope(s.e)
    defer pop_local_type_scope(s.e)
    steps: [dynamic]Flow_Step
    start := 0
    group: [dynamic]CST_Form
    for b, i in bindings {
        end := ends[i]
        stop := end
        if b.defer_with_cleanup { stop -= 2 }
        if b.deferred_delete || b.err_deferred_delete { stop -= 1 }
        if b.is_result_binding { stop -= 1 }
        if flow_present(s, b.value) {
            if len(group) > 0 {
                append(&steps, Flow_Step{bindings = make_vector_form(group[:], form.span), span = form.span})
                group = nil
            }
            if flow_head(b.value, s.masked) == "try" {
                if b.is_result_binding || b.is_data_destructure {
                    return flow_error(s, b.target_span, "try expects a name or a vector of names without an or-* guard")
                }
                target := b.target
                if b.is_typed { target.text = strings.trim_suffix(target.text, ":") }
                _ = try_bind_call(s, b.value, &steps, target, markers = vector.items[stop:end], expected = b.ty)
                if s.error.message != "" { return {} }
                start = end
                continue
            }
            value := flow_value(s, b.value, &steps)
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
    if len(group) > 0 { append(&steps, Flow_Step{bindings = make_vector_form(group[:], form.span), span = form.span}) }
    // A foreign call may have unknown result types. Its destructured
    // names still shadow parameters and loop slots in the body.
    mark := len(s.lexical_names)
    defer resize(&s.lexical_names, mark)
    if target != nil || s.function_target != nil {
        names: [dynamic]string
        defer delete(names)
        for b in bindings { binding_declared_names_append(b, &names) }
        append(&s.lexical_names, ..names[:])
    }
    body := flow_body(s, form.items[2:], sink, target)
    return flow_wrap(steps[:], body[:], form.span)
}

flow_body :: proc(s: ^Flow_Lowering, body: []CST_Form, sink: ^Flow_Sink = nil, target: ^Recur_Target = nil) -> (result: [dynamic]CST_Form) {
    for item, i in body {
        if target != nil && i == len(body)-1 {
            append(&result, recur_tail(s, target, item))
            return
        }
        if sink != nil && i == len(body)-1 {
            append(&result, flow_assign(s, sink, item))
            return
        }
        if s.error.message != "" { return }
        append(&result, flow_statement(s, item))
    }
    return
}

flow_procedure :: proc(
    e: ^Emitter, params: []Param, returns: Return_Spec, body: []CST_Form, masked: Flow_Features, procedure: ^Proc_Decl = nil,
) -> ([dynamic]CST_Form, Compile_Error) {
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    s := Flow_Lowering{e = e, returns = returns, masked = masked, procedure = procedure}
    features: Flow_Features
    for form in body { features += flow_features(form, masked, true) }
    for param in params {
        name := param.name
        when EXPERIMENTAL_EXTENSIONS {
            // The $ on a static procedure parameter belongs to its
            // declaration. The body calls it by its ordinary name.
            if static_proc_param(param) { name = extension_type_name(name) }
        }
        bind_local_type(e, name, param.ty, param.ownership)
        s.names[name] = true
    }
    for form in body { flow_collect_names(&s, form) }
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
            if used && .Try not_in masked && "try" in s.names {
                span := body[0].span
                ptr := flow_fresh(&s, span)
                addr := flow_form("addr", span, make_symbol_form(slot.name, span))
                capture = make_vector_form({ptr, addr}, span)
                s.status_target = fmt.aprintf("%s^", ptr.text)
            }
        }
    }
    result: [dynamic]CST_Form
    if .Recur in features {
        append(&result, recur_function(&s, params, body))
    } else if .Loop in features && returns.kind != .None {
        target := Recur_Target{exit = .Return}
        result = flow_body(&s, body, target = &target)
    } else {
        result = flow_body(&s, body)
    }
    if s.error.message != "" { return nil, s.error }
    if nested_scope {
        span := body[0].span
        block := flow_form("do", span, ..result[:])
        if capture.kind == .Vector { block = flow_form("let", span, capture, block) }
        result = nil
        append(&result, block)
    }
    return result, {}
}

flow_mask :: proc(decls: []IR_Decl) -> Flow_Features {
    masked: Flow_Features
    for decl in decls {
        if decl.kind != .Proc { continue }
        switch decl.proc_decl.name {
        case "try": masked += {.Try}
        case "loop": masked += {.Loop}
        case "recur": masked += {.Recur}
        }
    }
    return masked
}

// An interactive expression has no enclosing source function. Materialize
// its value once, before the REPL chooses a result slot and rendering path.
lower_eval_flow :: proc(e: ^Emitter, form: CST_Form, discard: bool) -> (CST_Form, Compile_Error) {
    if flow_features(form, {}) == {} { return form, {} }
    s := Flow_Lowering{e = e, masked = flow_mask(e.decls)}
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    flow_collect_names(&s, form)
    if discard {
        statement := flow_statement(&s, form)
        return statement, s.error
    }
    steps: [dynamic]Flow_Step
    value := flow_value(&s, form, &steps)
    if s.error.message != "" { return {}, s.error }
    return flow_wrap(steps[:], {value}, form.span), {}
}

lower_flow_declarations :: proc(decls: []IR_Decl) -> (Compile_Error, bool) {
    masked := flow_mask(decls)
    features: Emitter_Features
    cache: Emitter_Import_Cache
    e := Emitter{decls = decls, features = &features, import_cache = &cache}
    // Tail-call resolution can build the declaration indexes before a
    // procedure containing explicit flow forms is encountered.
    for decl in decls {
        if decl.kind == .Struct { append(&e.structs, decl.struct_decl) }
        if decl.kind == .Union { append(&e.unions, decl.union_decl) }
    }
    emitter_import_cache_init(&cache)
    defer emitter_import_cache_delete(&cache)
    for &decl in decls {
        if decl.kind == .Const || decl.kind == .Var {
            value := decl.const_decl.value if decl.kind == .Const else decl.var_decl.value
            features := flow_features(value, masked)
            if features == {} { continue }
            message := "loop and recur require an enclosing function"
            if .Try in features { message = "try requires an enclosing function returning a status" }
            return {message = message, span = decl.span,
                    source_file = decl.source_file, source_path = decl.source_path}, false
        }
        if decl.kind != .Proc { continue }
        p := &decl.proc_decl
        found := mark_tail_calls(&e, p, masked)
        if !found {
            for f in p.body { if flow_features(f, masked) != {} { found = true; break } }
        }
        if !found { continue }
        result, issue := flow_procedure(&e, p.params[:], p.returns, p.body[:], masked, p)
        if issue.message != "" {
            issue.source_path, issue.source_file = decl.source_path, decl.source_file
            return issue, false
        }
        p.body = result
    }
    return {}, true
}
