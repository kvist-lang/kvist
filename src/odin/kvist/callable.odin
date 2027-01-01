package kvist

import "core:fmt"
import "core:strings"

// Callable has one associated input and the concrete reader's entire return
// signature. A normal operation's single associated item would lose status.
link_callable :: proc(top: CST_Top_Form, structs, procs: map[string]^AST_Decl) -> Compile_Error {
    items := top.form.items
    if len(items) != 4 || items[2].kind != .Symbol || items[3].kind != .Vector ||
       len(items[3].items) != 2 || !is_symbol(items[3].items[0], "invoke") || items[3].items[1].kind != .Symbol {
        return extension_error(top, "Callable expects (extend-type Type Callable (invoke reader))")
    }
    receiver := structs[map_name(items[2].text)]
    if receiver == nil { return extension_error(top, "Callable requires a concrete Kvist struct") }
    impl := procs[map_name(items[3].items[1].text)]
    if impl == nil { return extension_error(top, "Callable requires a named invoke procedure") }
    if !extension_implementation_allowed(top, impl.source_path, receiver) {
        return extension_error(top, "Callable implementation must belong to the adapter or receiver package")
    }
    fn := &impl.proc_decl
    if len(fn.params) != 2 || fn.params[0].ty != receiver.struct_decl.name || fn.returns.kind == .None {
        return extension_error(top, "Callable.invoke must take the receiver followed by one argument and return a result")
    }
    for p in fn.params {
        if p.mutable || p.has_default || p.ownership == .Owned ||
           strings.has_prefix(p.name, "$") || strings.contains(p.ty, "$") {
            return extension_error(top, "Callable.invoke requires two concrete borrowed parameters without defaults")
        }
    }
    receiver.struct_decl.invoke = fn.name
    return {}
}

// Only a package constant can close over its receiver without a runtime
// environment. A local with the same spelling remains an ordinary value.
callable_constant_proc :: proc(e: ^Emitter, form: CST_Form) -> ^Proc_Decl {
    if form.kind != .Symbol { return nil }
    ensure_emitter_indexes(e)
    name := map_name(form.text)
    defer delete(name)
    idx, known := e.const_indices[name]
    if !known { return nil }
    wrapper := e.decls[idx].const_decl.callable_wrapper
    if wrapper == "" || (!form.bound_transform && (form.local_call || lookup_local_binding(e, name) != nil)) { return nil }
    fn, _ := find_proc_decl(e, wrapper)
    return fn
}

// Build a closed unary procedure for each static receiver. Its ordinary
// call body participates in signature, lifetime and package analysis.
lower_callables :: proc(program: ^IR_Program) -> Compile_Error {
    methods := make(map[string]string)
    defer delete(methods)
    for decl in program.decls {
        if decl.kind == .Struct && decl.struct_decl.invoke != "" {
            methods[decl.struct_decl.name] = decl.struct_decl.invoke
        }
    }
    if len(methods) == 0 { return {} }
    names := make(map[string]int)
    defer delete(names)
    for decl, i in program.decls { names[decl_name(decl)] = i }
    wrappers: [dynamic]IR_Decl
    defer delete(wrappers)
    for &decl, i in program.decls {
        if decl.kind != .Const { continue }
        c := &decl.const_decl
        ty := c.ty
        if !c.has_ty { ty = map_name(decl_head_name(c.value)) }
        method, ok := methods[ty]
        if !ok { continue }
        // Packages are loaded dependencies first. Putting a wrapper in the
        // earlier package could make a library import its adapter or main.
        owner := &program.decls[max(i, names[method])]
        impl := &program.decls[names[method]].proc_decl
        wrapper := fmt.aprintf("%s__kvist_invoke", c.name)
        if wrapper in names {
            return {message = fmt.tprintf("generated Callable procedure conflicts with %s", wrapper),
                    span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
        }
        c.callable_wrapper = wrapper
        arg := impl.params[1]
        arg.name = "kvist_invoke_input"
        for (arg.name in names || callable_return_name(impl, arg.name)) {
            arg.name = strings.concatenate({arg.name, "_"})
        }
        fn := Proc_Decl{name = wrapper, name_span = owner.span, returns = impl.returns}
        fn.returns.named = nil
        for slot, j in impl.returns.named {
            result := slot
            if result.name == c.name || result.name == method {
                result.name = fmt.aprintf("kvist_invoke_result_%d", j)
                for (result.name in names || callable_return_name(impl, result.name)) {
                    result.name = strings.concatenate({result.name, "_"})
                }
            }
            append(&fn.returns.named, result)
        }
        append(&fn.params, arg)
        append(&fn.body, flow_form(method, owner.span, make_symbol_form(c.name, owner.span), make_symbol_form(arg.name, owner.span)))
        append(&wrappers, IR_Decl{kind = .Proc, proc_decl = fn, span = owner.span,
                                  source_path = owner.source_path, source_file = owner.source_file})
    }
    append(&program.decls, ..wrappers[:])
    features: Emitter_Features
    cache: Emitter_Import_Cache
    e := Emitter{decls = program.decls[:], features = &features, import_cache = &cache}
    emitter_import_cache_init(&cache)
    defer emitter_import_cache_delete(&cache)
    for decl in program.decls {
        if decl.kind == .Struct { append(&e.structs, decl.struct_decl) }
        if decl.kind == .Union { append(&e.unions, decl.union_decl) }
    }
    for &decl in program.decls {
        if decl.kind != .Proc { continue }
        push_local_type_scope(&e)
        defer pop_local_type_scope(&e)
        for p in decl.proc_decl.params { bind_local_type(&e, strings.trim_prefix(p.name, "$"), p.ty) }
        for slot in decl.proc_decl.returns.named { bind_local_type(&e, slot.name, slot.ty) }
        if err := lower_callable_forms(&e, decl.proc_decl.body[:]); err.message != "" {
            issue := err
            issue.source_path, issue.source_file = decl.source_path, decl.source_file
            return issue
        }
    }
    return {}
}

callable_return_name :: proc(fn: ^Proc_Decl, name: string) -> bool {
    for slot in fn.returns.named {
        if slot.name == name { return true }
    }
    return false
}

// Even a local whose type is unknown hides the package constant.
callable_bind_names :: proc(e: ^Emitter, binding: Binding, start: int) {
    names: [dynamic]string
    defer delete(names)
    binding_declared_names_append(binding, &names)
    for name in names {
        known := false
        for local in e.local_types[start:] {
            if local.name == name { known = true; break }
        }
        if !known { bind_local_type(e, name, "") }
    }
}

// Materialize the same typed fn as an explicit call through the local.
// Do this before transform snapshots and flow analysis so both see the
// ordinary capture, including any borrows in the receiver and result.
local_callable_literal :: proc(e: ^Emitter, receiver: CST_Form, reader: ^Proc_Decl) -> CST_Form {
    site := receiver.span
    input := transform_item_name(e, stem = "invoke_input")
    params := CST_Form{kind = .Vector, span = site}
    append(&params.items, make_symbol_form(fmt.tprintf("%s:", input), site), make_symbol_form(reader.params[1].ty, site))
    result := make_symbol_form(reader.returns.single_ty, site)
    if reader.returns.kind == .Named {
        result = CST_Form{kind = .Vector, span = site}
        for slot, i in reader.returns.named {
            name := transform_item_name(e, stem = fmt.tprintf("invoke_result_%d", i))
            append(&result.items, make_symbol_form(fmt.tprintf("%s:", name), site), make_symbol_form(slot.ty, site))
        }
    }
    call := flow_form(reader.name, site, receiver, make_symbol_form(input, site))
    literal := flow_form("fn", site, params, make_symbol_form("->", site), result, call)
    literal.source_text = mapping_call_label(receiver)
    return literal
}

// Only callback positions may close over a receiver. A parameter expecting
// the struct itself must still get the original value.
lower_local_callable_arguments :: proc(e: ^Emitter, form: CST_Form, name: string) -> Compile_Error {
    if len(form.items) < 2 || lookup_local_binding(e, name) != nil { return {} }
    callee, _ := find_proc_decl(e, name)
    step := false
    if len(form.items) == 2 && form.items[1].kind == .Symbol {
        if kind, ok := transform_step_kind(form.items[0].text, e); ok && (unary_transform_callback(kind) || kind == .Keep) {
            step = transform_binding_head(e, form)
        }
    }
    if !step && (callee == nil || len(callee.params) != len(form.items)-1) { return {} }
    for &arg, i in form.items[1:] {
        if arg.kind != .Symbol || (!step && !static_proc_param(callee.params[i])) { continue }
        local_name := map_name(arg.text)
        defer delete(local_name)
        local := lookup_local_binding(e, local_name)
        if local == nil { continue }
        record, ok := find_struct_decl(e, local.ty)
        if !ok || record.invoke == "" { continue }
        reader, found := find_proc_decl(e, record.invoke)
        if !found { continue }
        if lookup_local_binding(e, reader.name) != nil {
            return {message = fmt.tprintf("local %s shadows the Callable implementation. Rename the local", reader.name), span = arg.span}
        }
        if issue, valid := validate_callback_decl(e, reader, arg.span); !valid { return issue }
        arg = local_callable_literal(e, arg, reader)
    }
    return {}
}

lower_callable_forms :: proc(e: ^Emitter, forms: []CST_Form) -> Compile_Error {
    for &form in forms {
        if len(form.items) == 0 { continue }
        if form.kind != .List {
            if issue := lower_callable_forms(e, form.items[:]); issue.message != "" { return issue }
            continue
        }
        head := form.items[0]
        switch decl_head_name(form) {
        case "quote", "quasiquote", "odin", "raw-odin": continue
        case "let", "loop":
            if len(form.items) < 3 { continue }
            ends: [dynamic]int
            defer delete(ends)
            bindings, _, ok := parse_let_bindings(form.items[1], &ends)
            defer delete(bindings)
            if !ok { continue }
            push_local_type_scope(e)
            defer pop_local_type_scope(e)
            for b, i in bindings {
                stop := ends[i]
                if b.defer_with_cleanup { stop -= 2 }
                if b.deferred_delete || b.err_deferred_delete { stop -= 1 }
                if b.is_result_binding { stop -= 1 }
                values := form.items[1].items[stop-1:stop]
                if issue := lower_callable_forms(e, values); issue.message != "" { return issue }
                bound := b
                bound.value = values[0]
                start := len(e.local_types)
                bind_obvious_binding_types(e, bound)
                callable_bind_names(e, bound, start)
            }
            if issue := lower_callable_forms(e, form.items[2:]); issue.message != "" { return issue }
            continue
        case "for":
            if len(form.items) < 3 || form.items[1].kind != .Vector { continue }
            items := form.items[1].items[:]
            source := len(items)-1
            if source >= 3 && items[source-1].text == ":transform" { source -= 2 }
            if source < 1 { continue }
            if issue := lower_callable_forms(e, items[source:]); issue.message != "" { return issue }
            push_local_type_scope(e)
            defer pop_local_type_scope(e)
            start := len(e.local_types)
            if source == len(items)-1 && source <= 2 && items[0].kind == .Symbol {
                second := ""
                if source == 2 { second = map_name(items[1].text) }
                bind_for_in_types(e, items[source], map_name(items[0].text), second)
            }
            for item in items[:source] {
                callable_bind_names(e, {target = item, name = map_name(item.text)}, start)
            }
            if issue := lower_callable_forms(e, form.items[2:]); issue.message != "" { return issue }
            continue
        case "match":
            if len(form.items) < 4 { continue }
            if issue := lower_callable_forms(e, form.items[1:2]); issue.message != "" { return issue }
            for i := 2; i+1 < len(form.items); i += 2 {
                push_local_type_scope(e)
                defer pop_local_type_scope(e)
                names: [dynamic]string
                defer delete(names)
                _, _ = validate_match_pattern(form.items[i], &names)
                for name in names { bind_local_type(e, name, "") }
                if issue := lower_callable_forms(e, form.items[i+1:i+2]); issue.message != "" { return issue }
            }
            continue
        case "fn":
            literal, _, valid := parse_proc_literal_form(form)
            if !valid { continue }
            push_local_type_scope(e)
            defer pop_local_type_scope(e)
            for p in literal.params { bind_local_type(e, p.name, p.ty) }
            if issue := lower_callable_forms(e, form.items[len(form.items)-len(literal.body):]); issue.message != "" { return issue }
            continue
        }
        if issue := lower_callable_forms(e, form.items[1:]); issue.message != "" { return issue }
        if head.kind != .Symbol { continue }
        name := map_name(head.text)
        defer delete(name)
        if err := lower_local_callable_arguments(e, form, name); err.message != "" { return err }
        method := ""
        wrapper: ^Proc_Decl
        if local := lookup_local_binding(e, name); local != nil {
            if record, ok := find_struct_decl(e, local.ty); ok { method = record.invoke }
        } else if fn := callable_constant_proc(e, head); fn != nil {
            wrapper = fn
            method = decl_head_name(fn.body[0])
        }
        if method == "" { continue }
        if len(form.items) != 2 {
            return {message = "a Callable value expects exactly one argument", span = form.span}
        }
        if impl, ok := find_proc_decl(e, method); ok {
            if err := lookup_argument_error(e, form, impl.params[1:]); err.message != "" { return err }
        }
        // A local named like the private reader must not intercept a
        // statically selected call. The wrapper closes over the same value.
        if lookup_local_binding(e, method) != nil {
            if wrapper == nil || lookup_local_binding(e, wrapper.name) != nil {
                return {message = fmt.tprintf("local %s shadows the Callable implementation. Rename the local", method), span = head.span}
            }
            form = flow_form(wrapper.name, form.span, form.items[1])
        } else {
            form = flow_form(method, form.span, head, form.items[1])
        }
    }
    return {}
}
