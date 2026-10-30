package kvist

import "base:runtime"
import "core:fmt"
import "core:strings"

Native_Factory_Fact :: struct { field: string, value: CST_Form }
Native_Factory_Mutation_Key :: struct { decl: ^Proc_Decl, parameter: int, field: string }
Native_Factory_Query :: struct {
    mutations: map[Native_Factory_Mutation_Key]bool,
}
Native_Factory_Proof :: struct { consumed, returned, destroyed: bool }

native_factory_names_place :: proc(form: CST_Form, root, field: string) -> bool {
    if form.kind != .Symbol { return false }
    text, allocated := strings.replace_all(form.text, "^", "")
    if allocated { defer delete(text) }
    mapped := map_name(text)
    defer delete(mapped)
    if mapped == root { return true }
    place := fmt.tprintf("%s.%s", root, field)
    return mapped == place || strings.has_prefix(mapped, fmt.tprintf("%s.", place))
}

// Only pointer forwarding can change a copied struct's discriminator or
// replace its container field. Unknown pointer calls invalidate the proof.
native_factory_mutates :: proc(e: ^Emitter, forms: []CST_Form, root, field: string, pointer: bool, query: ^Native_Factory_Query, depth := 0) -> bool {
    if depth > 24 { return true }
    for form in forms {
        head, known := form_head_symbol_text(form)
        if !known {
            if native_factory_mutates(e, form.items[:], root, field, pointer, query, depth+1) { return true }
            continue
        }
        if head == "quote" || head == "fn" { continue }
        if head == "let" && len(form.items) >= 3 {
            bindings, _, parsed := parse_let_bindings(form.items[1])
            if !parsed { return true }
            defer delete(bindings)
            for binding in bindings {
                if pointer && cleanup_arg_names_value(binding.value, root) { return true }
            }
        }
        if (head == "set!" || head == "mut!") && len(form.items) > 1 && native_factory_names_place(form.items[1], root, field) { return true }
        if head == "addr" && len(form.items) == 2 && native_factory_names_place(form.items[1], root, field) { return true }
        _, called, resolved := resolve_proc_call_decl(e, head)
        args := form.items[1:]
        named := first_keyword_arg_tail_start(args)
        for arg, index in args {
            addressed := false
            target := arg
            if arg.kind == .List && len(arg.items) == 2 && is_symbol(arg.items[0], "addr") { addressed = true; target = arg.items[1] }
            if (addressed || pointer) && target.kind == .Symbol {
                text, allocated := strings.replace_all(target.text, "^", "")
                if allocated { defer delete(text) }
                mapped := map_name(text)
                defer delete(mapped)
                if mapped == root {
                    if !resolved || called == nil { return true }
                    parameter, found := ownership_ir_call_parameter_index(called, args, named, index)
                    if !found || !strings.has_prefix(called.params[parameter].ty, "^") { return true }
                    key := Native_Factory_Mutation_Key{called, parameter, field}
                    mutated, cached := query.mutations[key]
                    if !cached {
                        query.mutations[key] = true // Recursion stays conservative.
                        mutated = native_factory_mutates(e, called.body[:], called.params[parameter].name, field, true, query, depth+1)
                        query.mutations[key] = mutated
                    }
                    if mutated { return true }
                    continue
                }
            }
            if native_factory_mutates(e, []CST_Form{arg}, root, field, pointer, query, depth+1) { return true }
        }
    }
    return false
}

native_factory_specialize :: proc(form: CST_Form, parameter: string, facts: []Native_Factory_Fact) -> CST_Form {
    for fact in facts {
        if form.kind == .Symbol && cleanup_arg_names_direct_field(form, parameter, fact.field) { return clone_cst_form(fact.value) }
    }
    result := clone_cst_form(form)
    for &item in result.items {
        replacement := native_factory_specialize(item, parameter, facts)
        delete_cst_form(&item)
        item = replacement
    }
    if result.kind == .List && len(result.items) == 4 && is_symbol(result.items[0], "if") && result.items[1].kind == .Bool {
        branch := 3
        if result.items[1].text == "true" { branch = 2 }
        selected := clone_cst_form(result.items[branch])
        delete_cst_form(&result)
        return selected
    }
    if result.kind == .List && len(result.items) >= 2 && is_symbol(result.items[0], "when") && result.items[1].kind == .Bool {
        selected := CST_Form{kind=.List, span=result.span}
        append(&selected.items, CST_Form{kind=.Symbol, text=strings.clone("do"), span=result.items[0].span})
        if result.items[1].text == "true" { for item in result.items[2:] { append(&selected.items, clone_cst_form(item)) } }
        delete_cst_form(&result)
        return selected
    }
    return result
}

native_factory_call_destroys :: proc(e: ^Emitter, form: CST_Form, alias, field: string, facts: []Native_Factory_Fact) -> bool {
    head, known := form_head_symbol_text(form)
    if !known { return false }
    if head == "delete" && len(form.items) == 2 && cleanup_arg_names_direct_field(form.items[1], alias, field) { return true }
    _, called, resolved := resolve_proc_call_decl(e, head)
    if !resolved || called == nil { return false }
    args := form.items[1:]
    named := first_keyword_arg_tail_start(args)
    for arg, index in args {
        if !cleanup_arg_names_value(arg, alias) { continue }
        parameter, found := ownership_ir_call_parameter_index(called, args, named, index)
        if !found { continue }
        if procedure_definitely_cleans_parameter_field(called, parameter, field, e) { return true }
        stable: [dynamic]Native_Factory_Fact
        mutation_query := Native_Factory_Query{mutations=make(map[Native_Factory_Mutation_Key]bool)}
        defer delete(mutation_query.mutations)
        defer delete(stable)
        for fact in facts {
            if !native_factory_mutates(e, called.body[:], called.params[parameter].name, fact.field,
                strings.has_prefix(called.params[parameter].ty, "^"), &mutation_query) { append(&stable, fact) }
        }
        if len(stable) == 0 { continue }
        specialized := called^
        specialized.body = nil
        defer { for &item in specialized.body { delete_cst_form(&item) }; delete(specialized.body) }
        for item in called.body { append(&specialized.body, native_factory_specialize(item, called.params[parameter].name, stable[:])) }
        if procedure_definitely_cleans_parameter_field(&specialized, parameter, field, e) { return true }
    }
    return false
}

native_factory_proof_forms :: proc(e: ^Emitter, forms: []CST_Form, alias, field: string, facts: []Native_Factory_Fact, depth := 0) -> Native_Factory_Proof {
    if depth > 24 { return {} }
    for form in forms {
        proof := native_factory_proof_form(e, form, alias, field, facts, depth+1)
        if proof.consumed { return proof }
        if form_contains_explicit_return(form) { return {} }
    }
    return {}
}

native_factory_proof_form :: proc(e: ^Emitter, form: CST_Form, alias, field: string, facts: []Native_Factory_Fact, depth: int) -> Native_Factory_Proof {
    if depth > 24 { return {} }
    head, known := form_head_symbol_text(form)
    if !known { return {} }
    if head == "return" {
        for item in form.items[1:] {
            if item.kind == .Symbol && (cleanup_arg_names_value(item, alias) || cleanup_arg_names_direct_field(item, alias, field)) { return {true, true, false} }
        }
        return {}
    }
    if native_factory_call_destroys(e, form, alias, field, facts) { return {true, false, true} }
    switch head {
    case "if":
        if len(form.items) != 4 { return {} }
        lhs := native_factory_proof_form(e, form.items[2], alias, field, facts, depth+1)
        rhs := native_factory_proof_form(e, form.items[3], alias, field, facts, depth+1)
        return {lhs.consumed && rhs.consumed, lhs.returned || rhs.returned, lhs.destroyed || rhs.destroyed}
    case "do", "block":
        return native_factory_proof_forms(e, form.items[1:], alias, field, facts, depth+1)
    case "let":
        if len(form.items) < 3 { return {} }
        bindings, _, parsed := parse_let_bindings(form.items[1])
        if !parsed { return {} }
        defer delete(bindings)
        for binding in bindings {
            if binding_declares_mapped_name(binding, alias) || form_contains_explicit_return(binding.value) { return {} }
        }
        return native_factory_proof_forms(e, form.items[2:], alias, field, facts, depth+1)
    }
    return {}
}

native_factory_consumes_form :: proc(e: ^Emitter, form: CST_Form, source: string, query: ^Native_Factory_Query, depth := 0) -> bool {
    if depth > 24 || !form_mentions_binding_name(form, source) { return false }
    head, known := form_head_symbol_text(form)
    if !known { return false }
    if head == "let" && len(form.items) >= 3 {
        bindings, _, parsed := parse_let_bindings(form.items[1])
        if !parsed { return false }
        defer delete(bindings)
        for binding, index in bindings {
            constructor := binding.value
            if !binding.is_destructure && !binding.is_result_binding && form_is_struct_or_union_constructor(e, constructor) {
                mapped := map_name(constructor.items[0].text)
                container, plain_struct := find_struct_decl(e, mapped)
                delete(mapped)
                if !plain_struct || type_text_has_managed_lifecycle(e, container.name) { return false }
                for arg, argument in constructor.items[1:] {
                    if !cleanup_arg_names_value(arg, source) { continue }
                    field, found := ownership_ir_struct_field_for_call_arg(e, constructor, argument+1)
                    if !found || !type_supports_automatic_native_delete(field.ty) { continue }
                    alias := binding.name
                    facts: [dynamic]Native_Factory_Fact
                    defer delete(facts)
                    safe := !native_factory_mutates(e, form.items[2:], alias, field.name, false, query)
                    for later in bindings[index+1:] {
                        if binding_declares_mapped_name(later, alias) || form_contains_explicit_return(later.value) ||
                           native_factory_mutates(e, []CST_Form{later.value}, alias, field.name, false, query) { safe = false }
                    }
                    if !safe { continue }
                    for value, value_index in constructor.items[1:] {
                        if value.kind != .Bool { continue }
                        flag, has_flag := ownership_ir_struct_field_for_call_arg(e, constructor, value_index+1)
                        if !has_flag { continue }
                        stable := !native_factory_mutates(e, form.items[2:], alias, flag.name, false, query)
                        for later in bindings[index+1:] {
                            if native_factory_mutates(e, []CST_Form{later.value}, alias, flag.name, false, query) { stable = false }
                        }
                        if stable { append(&facts, Native_Factory_Fact{flag.name, value}) }
                    }
                    proof := native_factory_proof_forms(e, form.items[2:], alias, field.name, facts[:])
                    if proof.consumed && proof.returned && proof.destroyed { return true }
                }
            }
            if form_contains_explicit_return(binding.value) || binding_declares_mapped_name(binding, source) { return false }
        }
        return native_factory_consumes_forms(e, form.items[2:], source, query, depth+1)
    }
    if head == "do" || head == "block" { return native_factory_consumes_forms(e, form.items[1:], source, query, depth+1) }
    if head == "if" && len(form.items) == 4 {
        return native_factory_consumes_form(e, form.items[2], source, query, depth+1) && native_factory_consumes_form(e, form.items[3], source, query, depth+1)
    }
    return false
}

native_factory_consumes_forms :: proc(e: ^Emitter, forms: []CST_Form, source: string, query: ^Native_Factory_Query, depth: int) -> bool {
    for form in forms {
        if native_factory_consumes_form(e, form, source, query, depth+1) { return true }
        if form_contains_explicit_return(form) { return false }
    }
    return false
}

proc_native_factory_consumes_parameter :: proc(e: ^Emitter, decl: ^Proc_Decl, parameter: int) -> bool {
    ty := decl.params[parameter].ty
    if e == nil || !(type_text_is_dynamic_array(ty) || type_text_is_map(ty) || type_text_is_slice(ty)) ||
       type_text_has_managed_lifecycle(e, ty) || type_text_has_data_lifecycle(e, ty) { return false }
    ensure_emitter_indexes(e)
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    previous := context.allocator
    context.allocator = context.temp_allocator
    defer context.allocator = previous
    query := Native_Factory_Query{mutations=make(map[Native_Factory_Mutation_Key]bool)}
    source := decl.params[parameter].name
    return native_factory_consumes_forms(e, decl.body[:], source, &query, 0) &&
        !native_factory_mutates(e, decl.body[:], source, "", false, &query)
}
