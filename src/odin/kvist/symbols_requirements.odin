package kvist

import "base:runtime"
import "core:fmt"
import "core:strings"

// Inspect generic signatures before an application supplies adapters. Only
// follow symbolic identities we can establish without picking an overload.
// These facts never become constraints on specialization or emission.
Interface_Fact :: struct {
    subject, protocol: string,
    declared: bool,
    owner: ^IR_Decl,
    site: Span,
    detail: string,
}

Interface_Call :: struct {
    callee: ^Interface_Proc,
    head: CST_Form,
    subjects: map[string]string,
}

Interface_Proc :: struct {
    decl: ^IR_Decl,
    name: CST_Form,
    variables: []string,
    facts: [dynamic]Interface_Fact,
    calls: [dynamic]Interface_Call,
}

Interface_Inspection :: struct {
    emitter: Emitter,
    procedures: map[string]^Interface_Proc,
}

add_interface_fact :: proc(fn: ^Interface_Proc, fact: Interface_Fact) -> bool {
    if fact.subject == "" { return false }
    for known in fn.facts {
        if known.subject == fact.subject && known.protocol == fact.protocol { return false }
    }
    append(&fn.facts, fact)
    return true
}

interface_item :: proc(fn: ^Interface_Proc, subject, protocol: string) -> string {
    decl := &fn.decl.proc_decl
    for item in decl.protocol_items {
        if item.protocol == protocol && extension_type_name(decl.params[item.index].ty) == subject {
            return item.name
        }
    }
    return ""
}

// The signature supplies the result slots even for a call to a procedure
// whose body we have not visited yet. Transfer its requirements separately
// so recursive groups need no arbitrary depth limit.
inspect_interface_call :: proc(
    index: ^Interface_Inspection, fn: ^Interface_Proc, head: CST_Form, args: []string,
) -> []string {
    name := map_name(head.text)
    if ty, local := lookup_local_type(&index.emitter, name); local {
        // A static callback can return an associated item. Its signature
        // identifies the slot even though the caller chooses the method.
        slots, valid := proc_type_return_types(ty)
        if !valid { return nil }
        for &slot in slots {
            variable := extension_type_name(slot)
            slot = variable if generic_param_in_slice(fn.variables, variable) else ""
        }
        return slots[:]
    }
    if head.local_call { return nil }
    if op := operation_contract(&index.emitter, name); op != nil {
        if len(op.params) != len(args) || len(op.protocols) != 1 { return nil }
        receiver := args[op.receiver_index]
        if receiver == "" { return nil }
        protocol := op.protocols[0].name
        add_interface_fact(fn, {receiver, protocol, false, fn.decl, head.span, mapping_method_label(op)})
        if len(op.inputs) > 0 { return nil }
        item := interface_item(fn, receiver, protocol)
        if op.item_slot > 0 {
            values := make([]string, len(op.named_results))
            values[op.item_slot-1] = item
            return values
        }
        if op.associated { return interface_value(item) }
        return nil
    }
    callee := index.procedures[name]
    if callee == nil { return nil }
    target := &callee.decl.proc_decl
    if len(target.params) != len(args) { return nil }
    subjects := make(map[string]string)
    for param, i in target.params {
        if args[i] == "" { continue }
        variable := extension_type_name(param.ty)
        if !generic_param_in_slice(callee.variables, variable) { continue }
        if previous, bound := subjects[variable]; bound && previous != args[i] { return nil }
        subjects[variable] = args[i]
    }
    for item in target.protocol_items {
        if item.name == "" { continue }
        actual := interface_item(fn, args[item.index], item.protocol)
        if actual != "" { subjects[item.name] = actual }
    }
    if len(subjects) == 0 { return nil }
    append(&fn.calls, Interface_Call{callee, head, subjects})
    #partial switch target.returns.kind {
    case .Single:
        return interface_value(subjects[extension_type_name(target.returns.single_ty)])
    case .Named:
        values := make([]string, len(target.returns.named))
        for field, i in target.returns.named { values[i] = subjects[extension_type_name(field.ty)] }
        return values
    }
    return nil
}

interface_value :: proc(subject: string) -> []string {
    if subject == "" { return nil }
    result := make([]string, 1)
    result[0] = subject
    return result
}

interface_slot :: proc(values: []string, i: int) -> string {
    return values[i] if i < len(values) else ""
}

inspect_interface_form :: proc(index: ^Interface_Inspection, fn: ^Interface_Proc, form: CST_Form) -> []string {
    e := &index.emitter
    if form.kind == .Symbol {
        if name, ok := lookup_local_type(e, map_name(form.text)); ok && !type_text_is_proc(name) {
            return interface_value(name)
        }
        return nil
    }
    head, call := form_head_symbol_text(form)
    if !call {
        for child in form.items { inspect_interface_form(index, fn, child) }
        return nil
    }
    args := form.items[1:]
    switch head {
    case "quote", "quasiquote", "fn", "match":
        return nil
    case "if":
        if len(args) == 3 {
            inspect_interface_form(index, fn, args[0])
            yes := inspect_interface_form(index, fn, args[1])
            no := inspect_interface_form(index, fn, args[2])
            if len(yes) != len(no) { return nil }
            for &subject, i in yes { if subject != no[i] { subject = "" } }
            return yes
        }
    case "try", "do":
        values: []string
        for arg in args { values = inspect_interface_form(index, fn, arg) }
        if head == "try" && len(values) > 0 { return values[:len(values)-1] }
        return values
    case "let", "loop", "for":
        if len(args) < 2 || args[0].kind != .Vector || form.items[0].local_call { return nil }
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        if head == "for" {
            parts := args[0].items
            if len(parts) < 2 { return nil }
            inspect_interface_form(index, fn, parts[len(parts)-1])
            for part in parts[:len(parts)-1] {
                if part.kind != .Symbol { return nil }
                bind_local_type(e, map_name(part.text), "")
            }
        } else {
            bindings, _, ok := parse_let_bindings(args[0])
            if !ok { return nil }
            for b in bindings {
                values := inspect_interface_form(index, fn, b.value)
                if b.is_data_destructure {
                    names: [dynamic]string
                    if _, valid := validate_data_pattern_names(b.target, &names, true); !valid { return nil }
                    for name in names { bind_local_type(e, name, "") }
                } else if b.is_destructure || b.is_result_binding {
                    for name, i in b.pattern { bind_local_type(e, name, interface_slot(values, i)) }
                } else {
                    bind_local_type(e, b.name, interface_slot(values, 0))
                }
            }
        }
        values: []string
        for body in args[1:] { values = inspect_interface_form(index, fn, body) }
        if head == "let" { return values }
        return nil
    }
    actuals := make([]string, len(args))
    for arg, i in args { actuals[i] = interface_slot(inspect_interface_form(index, fn, arg), 0) }
    return inspect_interface_call(index, fn, form.items[0], actuals)
}

propagate_interface_facts :: proc(functions: []Interface_Proc) {
    changed := true
    for changed {
        changed = false
        for &fn in functions {
            for edge in fn.calls {
                for fact in edge.callee.facts {
                    subject := edge.subjects[fact.subject]
                    if subject == "" { continue }
                    origin := fact
                    if fact.declared { origin.owner, origin.site = fn.decl, edge.head.span }
                    origin.declared, origin.subject = false, subject
                    origin.detail = fmt.tprintf("%s -> %s", mapping_call_label(edge.head), fact.detail)
                    if add_interface_fact(&fn, origin) { changed = true }
                }
            }
        }
    }
}

requirements_source :: proc(path, source: string, directory := false) -> (string, Compile_Error, bool) {
    result_allocator := context.allocator
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    expanded: []CST_Top_Form
    buffer := Root_Source{text = source, directory = directory}
    program, problem, ok := load_path_program(path, expanded_out = &expanded, root_source = &buffer)
    if !ok { return "", clone_compile_error(problem, result_allocator), false }
    lowered, err, valid := lower_program(program)
    if !valid { return "", clone_compile_error(err, result_allocator), false }

    tops := make(map[string]CST_Form)
    for top in expanded {
        if len(top.form.items) < 2 { continue }
        switch decl_head_name(top.form) {
        case "defn", "defn-": tops[map_name(top.form.items[1].text)] = top.form
        }
    }
    features: Emitter_Features
    index := Interface_Inspection{
        emitter = Emitter{decls = lowered.decls[:], features = &features},
        procedures = make(map[string]^Interface_Proc),
    }
    functions: [dynamic]Interface_Proc
    for &decl in lowered.decls {
        if decl.kind != .Proc { continue }
        p := &decl.proc_decl
        top, found := tops[p.name]
        if !found { continue }
        vars := proc_decl_generic_candidates(p)
        if len(vars) == 0 { continue }
        fn := Interface_Proc{decl = &decl, name = top.items[1], variables = vars[:]}
        for item in p.protocol_items {
            subject := extension_type_name(p.params[item.index].ty)
            site := fn.name.span
            for part in top.items[2:] {
                if part.kind != .Vector { continue }
                for ty in part.items {
                    if ty.kind == .List && len(ty.items) >= 2 && map_name(ty.items[0].text) == item.protocol &&
                       extension_type_name(ty.items[1].text) == subject { site = ty.items[0].span }
                }
                break
            }
            add_interface_fact(&fn, {subject, item.protocol, true, &decl, site, extension_display_name(item.protocol)})
        }
        append(&functions, fn)
    }
    for &fn in functions { index.procedures[fn.decl.proc_decl.name] = &fn }
    for &fn in functions {
        e := &index.emitter
        push_local_type_scope(e)
        for param in fn.decl.proc_decl.params {
            variable := extension_type_name(param.ty)
            if !generic_param_in_slice(fn.variables, variable) && !type_text_is_proc(variable) { variable = "" }
            bind_local_type(e, extension_type_name(param.name), variable)
        }
        for form in fn.decl.proc_decl.body { inspect_interface_form(&index, &fn, form) }
        pop_local_type_scope(e)
    }
    propagate_interface_facts(functions[:])
    out := strings.builder_make()
    strings.write_string(&out, "file\tline\tcolumn\tdeclaration\tkind\tsubject\tprotocol\ttarget_file\ttarget_line\ttarget_column\tdetail\n")
    for fn in functions {
        if fn.decl.source_path != path { continue }
        name := mapping_call_label(fn.name)
        line, column, _, _ := source_position(source, fn.name.span.start)
        for fact in fn.facts {
            row, col, _, _ := source_position(fact.owner.source_file, fact.site.start)
            kind := "declared" if fact.declared else "inferred"
            protocol := extension_display_name(fact.protocol)
            for other in fn.facts {
                if other.protocol != fact.protocol && extension_display_name(other.protocol) == protocol {
                    protocol, _ = strings.replace_all(fact.protocol, "__", ".", context.temp_allocator)
                    break
                }
            }
            fmt.sbprintf(&out, "%s\t%d\t%d\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%s -> %s\n",
                path, line, column, name, kind, fact.subject, protocol,
                fact.owner.source_path, row, col, name, fact.detail)
        }
    }
    return strings.clone(strings.to_string(out), result_allocator), {}, true
}
