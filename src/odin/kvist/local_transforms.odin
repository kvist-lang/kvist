package kvist

import "core:fmt"
import "core:strings"

// Transform names exist only during lowering. Materialize configuration
// as ordinary lexical bindings before flow and ownership analysis. Each
// consumer then sees inline steps and creates its own mutable state.
Local_Transform :: struct {
    slot: int,
    spec: CST_Form,
}

Transform_Scope :: struct {
    e: ^Emitter,
    owner: string,
    transforms: [dynamic]Local_Transform,
    rules: [dynamic]Local_Rule,
    names: Flow_Lowering,
    error: Compile_Error,
}

Transform_Captures :: struct {
    outer: int,
    bindings: ^[dynamic]CST_Form,
    names: map[int]string,
}

transform_binding_candidate :: proc(e: ^Emitter, form: CST_Form, owner: string) -> bool {
    if decl_head_name(form) == "quote" { return false }
    if decl_head_name(form) == "let" && len(form.items) >= 3 && form.items[1].kind == .Vector {
        for child in form.items[1].items {
            if child.local_rule { return true }
            if child.kind == .Symbol && len(e.transform_indices) > 0 {
                name := map_name(child.text)
                defer delete(name)
                if name in e.transform_indices { return true }
            }
            if child.kind == .List && transform_binding_head(e, child, owner) { return true }
        }
    }
    for child in form.items {
        if transform_binding_candidate(e, child, owner) { return true }
    }
    return false
}

transform_fresh_symbol :: proc(s: ^Transform_Scope, span: Span) -> CST_Form {
    for {
        s.names.counter += 1
        name := fmt.aprintf("kvist_bound_%d", s.names.counter)
        if name in s.names.names || name in s.e.decl_indices { continue }
        return make_symbol_form(name, span)
    }
}

transform_binding_temp :: proc(s: ^Transform_Scope, value: CST_Form, bindings: ^[dynamic]CST_Form) -> CST_Form {
    sym := transform_fresh_symbol(s, value.span)
    append(bindings, sym, value)
    return sym
}

transform_local_slot :: proc(s: ^Transform_Scope, name: string) -> int {
    for i := len(s.e.local_types)-1; i >= 0; i -= 1 {
        if s.e.local_types[i].name == name { return i }
    }
    return -1
}

local_transform_spec :: proc(s: ^Transform_Scope, slot: int) -> (CST_Form, bool) {
    for i := len(s.transforms)-1; i >= 0; i -= 1 {
        if s.transforms[i].slot == slot { return s.transforms[i].spec, true }
    }
    return {}, false
}

// A static Odin procedure sees itself in its own body. A Kvist let
// initializer instead sees the previous binding. Use a fresh name for
// each lexical rule, including when a later scope shadows a saved step.
Local_Rule :: struct {
    slot: int,
    name: string,
    literal: CST_Form,
}

local_rule_reference :: proc(s: ^Transform_Scope, slot: int, source: CST_Form) -> (CST_Form, bool) {
    for i := len(s.rules)-1; i >= 0; i -= 1 {
        rule := s.rules[i]
        if rule.slot != slot { continue }
        if rule.name != "" { return make_symbol_form(rule.name, source.span), true }
        result := transform_copy_form(rule.literal)
        result.span = source.span
        return result, true
    }
    return {}, false
}

transform_runtime_error :: proc(form: CST_Form) -> Compile_Error {
    return {message = fmt.tprintf("transform %s cannot be used as a runtime value. Use it with comp, into, transduce, arr.into! or for :transform", form.text), span = form.span}
}

// A callback closes over the values visible at the binding. Its parameters,
// inner lets and loop variables hide outer slots, even when names coincide.
transform_local_symbol :: proc(s: ^Transform_Scope, form: CST_Form, captures: ^Transform_Captures) -> CST_Form {
    root := proc_literal_capture_root(form.text)
    name := map_name(root)
    defer delete(name)
    slot := transform_local_slot(s, name)
    if slot < 0 {
        if captures == nil { return form }
        // A package reference must not become a capture at a later use.
        global := form
        global.bound_transform = true
        return global
    }
    if rule, found := local_rule_reference(s, slot, form); found { return rule }
    if _, found := local_transform_spec(s, slot); found {
        s.error = transform_runtime_error(form)
        return form
    }
    if captures == nil || slot >= captures.outer { return form }
    temp, saved := captures.names[slot]
    if !saved {
        temp = transform_binding_temp(s, make_symbol_form(root, form.span), captures.bindings).text
        captures.names[slot] = temp
    }
    if len(root) < len(form.text) { temp = strings.concatenate({temp, form.text[len(root):]}) }
    return make_symbol_form(temp, form.span)
}

transform_copy_form :: proc(form: CST_Form) -> CST_Form {
    result := form
    result.items = nil
    append(&result.items, ..form.items[:])
    return result
}

// A nil capture context denotes a consumer. Inline configuration there
// keeps its existing per-use evaluation rules.
resolve_bound_transform :: proc(s: ^Transform_Scope, form: CST_Form, config: ^Transform_Captures) -> CST_Form {
    if s.error.message != "" { return form }
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        if slot := transform_local_slot(s, name); slot >= 0 {
            if spec, found := local_transform_spec(s, slot); found {
                // A consumer gets its own outer span. Keep the original
                // step and callback spans for errors in the definition.
                if config == nil { spec.span = form.span }
                return spec
            }
            s.error = {message = fmt.tprintf("local %s is not a transform", form.text), span = form.span}
        } else if name in s.e.transform_indices {
            ref := form
            ref.bound_transform = true
            return ref
        } else {
            s.error = {message = fmt.tprintf("unknown transform: %s", form.text), span = form.span}
        }
        return form
    }
    if decl_head_name(form) == "comp" {
        result := transform_copy_form(form)
        for &item in result.items[1:] { item = resolve_bound_transform(s, item, config) }
        return result
    }
    if len(form.items) != 2 { return form }
    if config == nil {
        if len(s.rules) == 0 { return form }
        result := transform_copy_form(form)
        result.items[1] = lower_transform_expr(s, form.items[1])
        return result
    }
    result := transform_copy_form(form)
    kind, step := transform_step_kind(decl_head_name(form), s.e)
    if !step { return form }
    arg := form.items[1]
    if kind == .Library {
        if issue, ok := library_stage_shape(form); !ok { s.error = issue; return form }
        result.items[1] = transform_copy_form(arg)
        config_arg := &result.items[1].items[4]
        if config_arg.kind != .Number {
            value := lower_transform_expr(s, config_arg^, nil)
            config_arg^ = transform_binding_temp(s, value, config.bindings)
        }
    } else if transform_count_step(kind) {
        if arg.kind != .Number {
            value := lower_transform_expr(s, arg, nil)
            result.items[1] = transform_binding_temp(s, value, config.bindings)
        }
    } else if arg.kind == .Symbol {
        name := map_name(arg.text)
        defer delete(name)
        if slot := transform_local_slot(s, name); slot >= 0 {
            if rule, found := local_rule_reference(s, slot, arg); found {
                result.items[1] = rule
                return result
            }
            if s.e.local_types[slot].static_callback && unary_transform_callback(kind) {
                // A static parameter has no runtime slot. A later local
                // of the same type must not silently replace it.
                result.items[1].bound_static_callback = true
                return result
            }
            if scalar_transform_step(kind) {
                // Save the actual value before any consumer can shadow
                // it. Let inference will know its signature at emission.
                result.items[1] = transform_local_symbol(s, arg, config)
                result.items[1].source_text = arg.text
                return result
            }
            s.error = {message = fmt.tprintf("transform callback %s is a local binding. Use a typed fn literal to call it", arg.text), span = arg.span}
        }
        result.items[1].bound_transform = true
    } else if decl_head_name(arg) == "fn" {
        result.items[1] = lower_transform_expr(s, arg, config)
    }
    return result
}

is_transform_initializer :: proc(s: ^Transform_Scope, value: CST_Form) -> bool {
    if value.kind != .Symbol { return transform_binding_head(s.e, value, s.owner) }
    name := map_name(value.text)
    defer delete(name)
    if slot := transform_local_slot(s, name); slot >= 0 {
        _, found := local_transform_spec(s, slot)
        return found
    }
    return name in s.e.transform_indices
}

// Splice only the generated initializer into the enclosing let. The
// snapshots are ordinary bindings for flow, lifetime and cleanup analysis.
// Each callback use gets the same saved values through the existing
// non-escaping fn path, including when stored inside a transform.
lower_rule_initializer :: proc(s: ^Transform_Scope, init: CST_Form, vector: ^CST_Form, captures: ^Transform_Captures) -> CST_Form {
    saved, err, ok := parse_let_bindings(init.items[1])
    defer delete(saved)
    if !ok { s.error = err; return {} }
    literal := clone_cst_form(init.items[2])
    invalid := Compile_Error{message = "invalid local rule initializer", span = init.span}
    if len(literal.items) != 5 || len(saved) == 0 { s.error = invalid; return {} }
    body := &literal.items[4]
    literal.runtime_capture = true
    literal.captured_constant = body.kind == .Symbol
    if !literal.captured_constant && (body.kind != .List || len(body.items) < 3) {
        s.error = invalid
        return {}
    }
    if !literal.captured_constant {
        // A later local with the same name must not redirect a direct call.
        callee := body.items[0]
        callee.local_rule = true
        body.items[0] = transform_binding_temp(s, callee, &vector.items)
        body.items[0].bound_transform = true
    }
    for b in saved {
        value := lower_transform_expr(s, b.value, captures)
        sym := transform_fresh_symbol(s, value.span)
        target := sym
        target.runtime_capture = true
        if literal.captured_constant {
            if len(saved) != 1 || b.is_typed || !is_symbol(body^, b.name) { s.error = invalid; return {} }
            body^ = sym
            append(&vector.items, target, value)
        } else {
            if !b.is_typed { s.error = invalid; return {} }
            target.text = strings.concatenate({target.text, ":"})
            append(&vector.items, target, make_symbol_form(b.ty, value.span), value)
            for &arg in body.items[1:len(body.items)-1] {
                if is_symbol(arg, b.name) { arg = sym }
            }
        }
    }
    return literal
}

lower_local_rule_call :: proc(s: ^Transform_Scope, literal, form: CST_Form, captures: ^Transform_Captures) -> CST_Form {
    if len(form.items) != 2 {
        s.error = {message = fmt.tprintf("%s expects one argument", form.items[0].text), span = form.span}
        return form
    }
    arg := lower_transform_expr(s, form.items[1], captures)
    body := literal.items[4]
    if literal.captured_constant {
        // An ignored input can still produce an owned temporary.
        return flow_form("do", form.span, flow_form("discard", arg.span, arg), body)
    }
    result := transform_copy_form(body)
    result.span = form.span
    result.items[len(result.items)-1] = arg
    return result
}

lower_transform_let :: proc(s: ^Transform_Scope, form: CST_Form, captures: ^Transform_Captures) -> CST_Form {
    ends: [dynamic]int
    defer delete(ends)
    bindings, issue, ok := parse_let_bindings(form.items[1], &ends)
    defer delete(bindings)
    if !ok { s.error = issue; return form }
    result := transform_copy_form(form)
    vector := &result.items[1]
    vector.items = nil
    start := 0
    for b, i in bindings {
        end := ends[i]
        if b.value.local_rule && decl_head_name(b.value) == "let" {
            literal := lower_rule_initializer(s, b.value, vector, captures)
            if s.error.message != "" { return form }
            if !is_discard_binding_name(b.name) {
                append(&s.rules, Local_Rule{slot = len(s.e.local_types), literal = literal})
                bind_local_type(s.e, b.name, "")
            }
        } else if b.value.local_rule && !is_discard_binding_name(b.name) {
            literal, err, valid := parse_proc_literal_form(b.value)
            if !valid { s.error = err; return form }
            params: [dynamic]string
            defer delete(params)
            for p in literal.params { append(&params, p.name) }
            captures := collect_proc_literal_captures(s.e, literal.body[:], params[:])
            defer delete(captures)
            if len(captures) > 0 {
                s.error = {message = fmt.tprintf("local rule cannot capture %s. Use a typed fn in the callback position", captures[0].name), span = b.value.span}
                return form
            }
            if len(literal.params) == 1 && literal.params[0].ty == "$T" && len(literal.body) == 1 &&
               (literal.body[0].kind == .Number || literal.body[0].kind == .Bool) {
                constant := b.value
                constant.local_rule = false
                constant.captured_constant = true
                append(&s.rules, Local_Rule{slot = len(s.e.local_types), literal = constant})
            } else {
                sym := transform_binding_temp(s, b.value, &vector.items)
                append(&s.rules, Local_Rule{slot = len(s.e.local_types), name = sym.text})
            }
            bind_local_type(s.e, b.name, "")
        } else if is_symbol(form.items[0], "let") && is_transform_initializer(s, b.value) {
            if b.is_typed || b.is_destructure || b.is_result_binding || end-start != 2 {
                s.error = {message = "a transform needs a simple untyped let binding without cleanup markers", span = b.target_span}
                return form
            }
            config := Transform_Captures{outer = len(s.e.local_types), bindings = &vector.items}
            defer delete(config.names)
            spec := resolve_bound_transform(s, b.value, &config)
            append(&s.transforms, Local_Transform{slot = len(s.e.local_types), spec = spec})
            bind_local_type(s.e, b.name, "")
        } else {
            at := end-1
            if b.deferred_delete || b.err_deferred_delete { at -= 1 }
            if b.is_result_binding { at -= 1 }
            if b.defer_with_cleanup { at -= 2 }
            append(&vector.items, ..form.items[1].items[start:at])
            append(&vector.items, lower_transform_expr(s, b.value, captures))
            append(&vector.items, ..form.items[1].items[at+1:end])
            names: [dynamic]string
            binding_declared_names_append(b, &names)
            for name in names { bind_local_type(s.e, name, "") }
            delete(names)
        }
        start = end
    }
    for &item in result.items[2:] { item = lower_transform_expr(s, item, captures) }
    return result
}

lower_transform_expr :: proc(s: ^Transform_Scope, form: CST_Form, captures: ^Transform_Captures = nil) -> CST_Form {
    if s.error.message != "" { return form }
    if form.kind == .Symbol { return transform_local_symbol(s, form, captures) }
    if len(form.items) == 0 { return form }
    head := decl_head_name(form)
    if head == "quote" || head == "quasiquote" { return form }
    depth, saved := len(s.e.local_types), len(s.transforms)
    defer resize(&s.e.local_types, depth)
    defer resize(&s.transforms, saved)
    saved_rules := len(s.rules)
    defer resize(&s.rules, saved_rules)
    if (head == "let" || head == "loop") && len(form.items) >= 3 && form.items[1].kind == .Vector {
        return lower_transform_let(s, form, captures)
    }
    if head != "" && len(s.rules) > 0 {
        name := map_name(head)
        defer delete(name)
        if slot := transform_local_slot(s, name); slot >= 0 {
            if rule, found := local_rule_reference(s, slot, form.items[0]); found && rule.kind == .List {
                return lower_local_rule_call(s, rule, form, captures)
            }
        }
    }
    result := transform_copy_form(form)
    start, xf := 0, -1
    switch head {
    case "transduce": if len(form.items) == 5 { xf = 1 }
    case "into", "transform-into!": if len(form.items) >= 4 { xf = len(form.items)-2 }
    case "fn":
        fn, _, valid := parse_proc_literal_form(form)
        if !valid { return form }
        for param in fn.params { bind_local_type(s.e, param.name, param.ty) }
        start = len(form.items)-len(fn.body)
    case "for":
        if len(form.items) < 3 || form.items[1].kind != .Vector { return form }
        binding := transform_copy_form(form.items[1])
        source := len(binding.items)-1
        if source >= 3 && binding.items[source-1].text == ":transform" {
            binding.items[source] = resolve_bound_transform(s, binding.items[source], nil)
            source -= 2
        }
        if source < 1 { return form }
        binding.items[source] = lower_transform_expr(s, binding.items[source], captures)
        for target in binding.items[:source] {
            names: [dynamic]string
            binding_declared_names_append({target = target, name = map_name(target.text)}, &names)
            for name in names { bind_local_type(s.e, name, "") }
            delete(names)
        }
        result.items[1] = binding
        start = 2
    case "match":
        if len(form.items) < 4 { return form }
        result.items[1] = lower_transform_expr(s, form.items[1], captures)
        for i := 2; i+1 < len(form.items); i += 2 {
            names: [dynamic]string
            _, _ = validate_match_pattern(form.items[i], &names)
            for name in names { bind_local_type(s.e, name, "") }
            delete(names)
            result.items[i+1] = lower_transform_expr(s, form.items[i+1], captures)
            resize(&s.e.local_types, depth)
        }
        return result
    }
    for i := start; i < len(form.items); i += 1 {
        if i == xf {
            result.items[i] = resolve_bound_transform(s, form.items[i], nil)
        } else {
            result.items[i] = lower_transform_expr(s, form.items[i], captures)
        }
    }
    return result
}

lower_transform_body :: proc(e: ^Emitter, params: []Param, body: []CST_Form, owner := "") -> (result: [dynamic]CST_Form, issue: Compile_Error) {
    ensure_emitter_indexes(e)
    for form in body {
        if !transform_binding_candidate(e, form, owner) { continue }
        s := Transform_Scope{e = e, owner = owner}
        defer delete(s.transforms)
        defer delete(s.rules)
        defer delete(s.names.names)
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        for param in params {
            name := extension_type_name(param.name)
            bind_local_type(e, name, param.ty, static_callback = static_proc_param(param))
            s.names.names[name] = true
        }
        for item in body { flow_collect_names(&s.names, item) }
        for item in body { append(&result, lower_transform_expr(&s, item)) }
        return result, s.error
    }
    return
}

// Only names in composition positions are edges. A callback or a
// configuration expression is not a reference to another transform.
check_transform_references :: proc(e: ^Emitter, form: CST_Form, states: []u8) -> Compile_Error {
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        idx, found := e.transform_indices[name]
        if !found { return {message = fmt.tprintf("unknown transform: %s", form.text), span = form.span} }
        if states[idx] == 1 {
            return {message = fmt.tprintf("cyclic transform definition involving %s", form.text), span = form.span}
        }
        if states[idx] == 2 { return {} }
        states[idx] = 1
        decl := &e.decls[idx]
        err := check_transform_references(e, decl.transform_decl.spec, states)
        if err.message != "" && err.source_path == "" {
            err.source_path, err.source_file = decl.source_path, decl.source_file
        }
        states[idx] = 2
        return err
    }
    if decl_head_name(form) == "comp" {
        for item in form.items[1:] {
            if err := check_transform_references(e, item, states); err.message != "" { return err }
        }
    }
    return {}
}

lower_local_transforms :: proc(e: ^Emitter) -> (Compile_Error, bool) {
    ensure_emitter_indexes(e)
    if len(e.transform_indices) > 0 {
        states := make([]u8, len(e.decls), context.temp_allocator)
        for decl in e.decls {
            if decl.kind != .Transform { continue }
            name := make_symbol_form(decl.transform_decl.name, decl.span)
            if issue := check_transform_references(e, name, states); issue.message != "" { return issue, false }
        }
    }
    for &decl in e.decls {
        if decl.kind != .Proc { continue }
        body, issue := lower_transform_body(e, decl.proc_decl.params[:], decl.proc_decl.body[:], decl.proc_decl.name)
        if issue.message != "" {
            issue.source_path, issue.source_file = decl.source_path, decl.source_file
            return issue, false
        }
        if len(body) > 0 { decl.proc_decl.body = body }
    }
    return {}, true
}

// Resolve at emission, after the preceding ordinary locals have types.
// Even an unused rule evaluates and checks each argument at construction.
validate_rule_capture :: proc(e: ^Emitter, b: Binding) -> (Compile_Error, bool) {
    if !b.target.runtime_capture { return {}, true }
    ty, known := obvious_binding_type(e, Binding{name = b.name, value = b.value})
    if !known || !type_text_is_plain_value_scalar(ty) || ty == "typeid" {
        return {message = "local rule needs a known numeric or boolean value. Use a typed fn for other captures", span = b.value.span}, false
    }
    if b.is_typed && !callback_type_texts_equivalent(e, ty, b.ty) {
        return {message = fmt.tprintf("partial expects %s but received %s", b.ty, ty), span = b.value.span}, false
    }
    return {}, true
}

// An ordinary fn can call a local rule in its body. After lowering only
// the saved argument is visible. A stored wrapper would lose that local.
proc_literal_uses_rule_capture :: proc(e: ^Emitter, literal: Proc_Literal) -> bool {
    has_snapshot := false
    for local in e.local_types {
        if local.runtime_capture { has_snapshot = true; break }
    }
    if !has_snapshot { return false }
    names: [dynamic]string
    defer delete(names)
    for param in literal.params { append(&names, param.name) }
    captures := collect_proc_literal_captures(e, literal.body[:], names[:])
    defer delete(captures)
    for capture in captures {
        if binding := lookup_local_binding(e, capture.name); binding != nil && binding.runtime_capture {
            return true
        }
    }
    return false
}
