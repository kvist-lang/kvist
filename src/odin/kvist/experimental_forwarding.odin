package kvist

import "core:fmt"
import "core:strings"

// Only the Odin signature receives the extra compile-time arguments. Source
// arity, ownership, evaluation order and debugger slots stay unchanged.
Extension_Requirement :: struct {
    operation, receiver: string,
    param, param_type: string,
}

extension_type_name :: proc(ty: string) -> string {
    return ty[1:] if strings.has_prefix(ty, "$") else ty
}

// The introducing parameter ($T) and subsequent uses (T) are equivalent.
// An argument can supply a value directly or establish its slice element.
extension_actual_type :: proc(e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form, receiver: string) -> (string, bool) {
    for param, i in callee.params {
        if i >= len(args) { break }
        ty := param.ty
        // A requirement on []$T needs the whole input. A requirement
        // on T instead obtains just the element from the same parameter.
        slice_param := strings.has_prefix(ty, "[]") && ty != receiver
        if slice_param { ty = ty[2:] }
        if extension_type_name(ty) != receiver { continue }
        actual, known := obvious_form_type(e, args[i])
        if !known { continue }
        if slice_param {
            if elem, ok := collection_element_type(actual); ok { return elem, true }
            continue
        }
        return actual, true
    }
    return "", false
}

require_extension :: proc(e: ^Emitter, caller: ^Proc_Decl, generics: []string, operation, ty: string) {
    receiver := extension_type_name(ty)
    if !generic_param_in_slice(generics, receiver) { return }
    for r in caller.extension_requirements {
        if r.operation == operation && r.receiver == receiver { return }
    }
    // Leave the exact function type to Odin. The algorithm's typed
    // compile-time argument still checks the selected function signature.
    name := fmt.tprintf("kvist_impl_%d", len(caller.extension_requirements))
    for transform_item_name_taken(e, name, generics, caller.body[:]) ||
        transform_item_name_taken(e, fmt.tprintf("%s_type", name), generics, caller.body[:]) {
        name = fmt.tprintf("%s_", name)
    }
    append(&caller.extension_requirements, Extension_Requirement{
        operation = operation, receiver = receiver,
        param = name, param_type = fmt.tprintf("%s_type", name),
    })
}

// Iteration specializes on the receiver, without selecting a callback.
// Native collections and explicit iterator calls retain their existing loops.
ITERATION_REQUIREMENT :: ":source"
TRANSFORM_REQUIREMENT :: ":transform-source"

// A generic caller of a multi-receiver overload must specialize before
// selecting a member. Its concrete arms need not adopt the fallback's
// protocols, so forwarding those operations would overconstrain the caller.
DERIVED_REQUIREMENT :: ":overload"

iteration_receiver :: proc(head: string, args: []CST_Form) -> CST_Form {
    if (head == "into" || head == "transform-into!" || head == "transduce") && len(args) >= 3 {
        return args[len(args)-1]
    }
    if head == "for" && len(args) >= 2 && args[0].kind == .Vector {
        binding := args[0].items
        if len(binding) == 2 || len(binding) == 3 { return binding[len(binding)-1] }
        if (len(binding) == 4 || len(binding) == 5) && binding[len(binding)-2].text == ":transform" {
            return binding[len(binding)-3]
        }
    }
    return {}
}

collect_extension_requirements :: proc(e: ^Emitter, caller: ^Proc_Decl, generics: []string, form: CST_Form) {
    if head, call := form_head_symbol_text(form); call {
        if head == "quote" || head == "quasiquote" { return }
        args := form.items[1:]
        if receiver := iteration_receiver(head, args); receiver.kind == .Symbol {
            if ty, known := lookup_local_type(e, map_name(receiver.text)); known {
                requirement := ITERATION_REQUIREMENT if head == "for" else TRANSFORM_REQUIREMENT
                require_mapping(caller, generics, requirement, ty, {})
            }
        }
        if head == "for" && len(args) >= 2 && args[0].kind == .Vector {
            binding := args[0].items
            if (len(binding) == 2 || len(binding) == 3 && binding[1].kind == .Symbol) &&
               binding[0].kind == .Symbol {
                coll := binding[len(binding)-1]
                collect_extension_requirements(e, caller, generics, coll)
                push_local_type_scope(e)
                defer pop_local_type_scope(e)
                second := map_name(binding[1].text) if len(binding) == 3 else ""
                bind_for_in_types(e, coll, map_name(binding[0].text), second)
                for item in args[1:] { collect_extension_requirements(e, caller, generics, item) }
                return
            }
        }
        if (head == "let" || (head == "loop" && !form.items[0].local_call)) && len(args) >= 2 && args[0].kind == .Vector {
            bindings, _, ok := parse_let_bindings(args[0])
            defer delete(bindings)
            if !ok { return }
            push_local_type_scope(e)
            defer pop_local_type_scope(e)
            for binding in bindings {
                collect_extension_requirements(e, caller, generics, binding.value)
                bind_obvious_binding_types(e, binding)
            }
            for item in args[1:] { collect_extension_requirements(e, caller, generics, item) }
            return
        }
        if EXPERIMENTAL_EXTENSIONS && head == "experimental-implementation" && len(args) == 2 && args[0].kind == .Symbol && args[1].kind == .Symbol {
            if ty, known := lookup_local_type(e, map_name(args[1].text)); known {
                require_extension(e, caller, generics, args[0].text, ty)
            }
            return
        }
        name := map_name(head)
        if _, shadowed := lookup_local_type(e, name); !shadowed {
            if op := operation_contract(e, name); op != nil && len(op.params) == len(args) {
                if ty, known := obvious_form_type(e, args[op.receiver_index]); known {
                    callback: CST_Form
                    if len(op.inputs) > 0 { callback = args[0] }
                    site: Mapping_Evidence
                    when STATIC_PROTOCOLS {
                        if len(op.inputs) == 0 { site = {owner = caller.name, span = form.items[0].span} }
                    }
                    require_mapping(caller, generics, name, ty, callback, site)
                }
            }
            // A generic caller cannot choose the concrete overload yet.
            // Forward its receiver requirement until the type is known.
            callee, found := find_proc_decl(e, name)
            if !found {
                if group, ok := find_overload_decl(e, name); ok && group.derived_overload != nil {
                    derived := group.derived_overload
                    if len(derived.receivers) > 1 {
                        for slot in derived.receivers {
                            if slot.index >= len(args) { continue }
                            if ty, known := obvious_form_type(e, args[slot.index]); known {
                                require_mapping(caller, generics, DERIVED_REQUIREMENT, ty, {})
                            }
                        }
                    } else {
                        callee, found = find_proc_decl(e, derived.generic)
                    }
                }
            }
            if found {
                for r in callee.mapping_requirements {
                    if ty, known := extension_actual_type(e, callee, args, r.receiver); known {
                        callback: CST_Form
                        if r.callback_index >= 0 && r.callback_index < len(args) { callback = args[r.callback_index] }
                        site: Mapping_Evidence
                        if r.evidence != nil {
                            site = {owner = caller.name, label = mapping_call_label(form.items[0]), next = r.evidence}
                        }
                        require_mapping(caller, generics, r.operation, ty, callback, site)
                    }
                }
                // Even with a concrete collection, a forwarded callback can
                // introduce the missing type (e.g. Data -> $Key). Resolve
                // that caller at its use site before mapping the inner call.
                if len(callee.mapping_requirements) > 0 && len(caller.mapping_requirements) == 0 {
                    for arg, i in args {
                        if i >= len(callee.params) || arg.kind != .Symbol ||
                           !type_text_is_proc(callee.params[i].ty) { continue }
                        name := map_name(arg.text)
                        defer delete(name)
                        if ty, known := lookup_local_type(e, name); known && type_text_is_proc(ty) {
                            if result, single := proc_type_single_return_type(ty); single {
                                require_mapping(caller, generics, DERIVED_REQUIREMENT, result, {})
                            }
                        }
                    }
                }
                for r in callee.extension_requirements {
                    if ty, known := extension_actual_type(e, callee, args, r.receiver); known {
                        require_extension(e, caller, generics, r.operation, ty)
                    }
                }
            }
        }
    }
    for item in form.items { collect_extension_requirements(e, caller, generics, item) }
}

// Iterate before package splitting. Each pass can only add previously
// unseen (operation, type parameter) pairs, including in recursive groups.
infer_extension_requirements :: proc(decls: []IR_Decl) {
    features: Emitter_Features
    e := Emitter{decls = decls, features = &features}
    defer delete(e.local_types)
    defer delete(e.local_type_scope_marks)
    defer delete(e.local_struct_scope_marks)
    defer delete(e.local_union_scope_marks)
    defer delete(e.callback_context_scope_marks)
    changed := true
    for changed {
        changed = false
        for &decl in decls {
            if decl.kind != .Proc { continue }
            caller := &decl.proc_decl
            generics := proc_decl_generic_candidates(caller)
            defer delete(generics)
            if len(generics) == 0 { continue }
            before := len(caller.extension_requirements) + len(caller.mapping_requirements)
            push_local_type_scope(&e)
            for param in caller.params { bind_local_type(&e, param.name, param.ty) }
            for form in caller.body { collect_extension_requirements(&e, caller, generics[:], form) }
            pop_local_type_scope(&e)
            if len(caller.extension_requirements) + len(caller.mapping_requirements) != before { changed = true }
        }
    }
}

emit_forwarded_call :: proc(
    e: ^Emitter, name: string, callee: ^Proc_Decl, form: CST_Form, named: bool,
) -> (string, Compile_Error, bool) {
    args := form.items[1:]
    if named || len(args) != len(callee.params) {
        return "", Compile_Error{
            message = "experimental forwarding requires all arguments in positional order",
            span = form.span,
        }, false
    }
    texts, err, ok := emit_positional_call_with_defaults(e, callee, args, form.span)
    if !ok { return "", err, false }
    for requirement in callee.extension_requirements {
        ty, known := extension_actual_type(e, callee, args, requirement.receiver)
        if !known {
            return "", Compile_Error{
                message = fmt.tprintf("cannot infer receiver for %s in call to %s",
                                      extension_display_name(requirement.operation), form.items[0].text),
                span = form.span,
            }, false
        }
        selected, err_impl, found := extension_implementation(e, requirement.operation, ty, form.span)
        if !found { return "", err_impl, false }
        append(&texts, selected)
    }
    return emit_call_text(name, texts[:]), {}, true
}
