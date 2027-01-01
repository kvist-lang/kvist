package kvist

import "core:fmt"
import "core:strings"

// Value operations share the same specialization path with no callback.
// The selected operation determines the result type and cleanup.
// Resolve the whole body once the collection type is known.
Mapping_Requirement :: struct {
    operation, receiver: string,
    evidence: ^Mapping_Evidence,
    callback_index: int, // -1 for a local callback or a value operation
}

require_mapping :: proc(caller: ^Proc_Decl, generics: []string, operation, ty: string, callback: CST_Form, use_site := Mapping_Evidence{}) {
    receiver := extension_type_name(ty)
    if !generic_param_in_slice(generics, receiver) {
        // A slice of T is itself the collection passed to filter or map.
        // Specialize its caller with T before selecting a concrete reducer.
        // Ordinary native array iteration can still be emitted by Odin.
        if operation == ITERATION_REQUIREMENT || operation == TRANSFORM_REQUIREMENT ||
           !(type_text_is_slice(ty) || type_text_is_dynamic_array(ty)) { return }
        elem, known := collection_element_type(ty)
        if !known || !generic_param_in_slice(generics, extension_type_name(elem)) { return }
        supplied := false
        for p in caller.params {
            if p.ty == ty { supplied = true; break }
        }
        if !supplied { return }
    }
    idx := -1
    if callback.kind == .Symbol {
        name := map_name(callback.text)
        for p, i in caller.params {
            if type_text_is_proc(p.ty) && extension_type_name(p.name) == name { idx = i }
        }
    }
    // Source locations are evidence for a requirement, never part of
    // its identity. Cyclic forwarding must still reach a fixed point.
    for r in caller.mapping_requirements {
        if r.operation == operation && r.receiver == receiver && r.callback_index == idx { return }
    }
    req := Mapping_Requirement{operation = operation, receiver = receiver, callback_index = idx}
    when STATIC_PROTOCOLS {
        if use_site.owner != "" {
            req.evidence = new(Mapping_Evidence, context.temp_allocator)
            req.evidence^ = use_site
        }
    }
    append(&caller.mapping_requirements, req)
}

missing_iteration_source :: proc(ty: string, span: Span) -> Compile_Error {
    return {message = fmt.tprintf("no iteration source for %s; for requires an iterator", extension_display_name(ty)), span = span}
}

forwarded_mapping :: proc(e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form, req: Mapping_Requirement, span: Span) -> (Mapping_Callback, Compile_Error) {
    // The concrete body resolves the entire tuple at the original call.
    if req.operation == DERIVED_REQUIREMENT { return {}, {} }
    ty, known := extension_actual_type(e, callee, args, req.receiver)
    op := extension_display_name(req.operation)
    if !known || strings.contains(ty, "$") {
        return {}, Compile_Error{message = fmt.tprintf("cannot infer collection type for %s", op), span = span}
    }
    if req.operation == ITERATION_REQUIREMENT || req.operation == TRANSFORM_REQUIREMENT {
        ensure_emitter_indexes(e)
        // A push-only reducer can feed a transform, but cannot provide
        // a cursor to an ordinary for loop.
        if req.operation == TRANSFORM_REQUIREMENT && transform_reduction_member(e, ty) != nil { return {}, {} }
        _, opaque := find_struct_decl(e, ty)
        if _, found := e.protocol_source_indices[ty]; !found && opaque {
            if req.operation == TRANSFORM_REQUIREMENT {
                return {}, Compile_Error{message = fmt.tprintf("no iteration source or Reducible implementation for %s", extension_display_name(ty)), span = span}
            }
            return {}, missing_iteration_source(ty, span)
        }
        return {}, {}
    }
    impl, err := mapping_implementation(e, req.operation, ty, span)
    if impl == nil { return {}, err }
    if req.callback_index < 0 || req.callback_index >= len(args) { return {}, {} }
    return mapping_callback_for_type(e, impl, args[req.callback_index], ty, callee, args, req.callback_index, true)
}

mapping_implementation :: proc(e: ^Emitter, operation, ty: string, span: Span) -> (^Proc_Decl, Compile_Error) {
    group, found := find_overload_decl(e, operation)
    if !found || group.operation == nil { return nil, Compile_Error{message = "expected a declared operation", span = span} }
    impl, _ := operation_member_for_type(e, group, ty)
    if impl != nil { return impl, {} }
    message := fmt.tprintf("no implementation of %s for %s", group.operation.source_name, extension_display_name(ty))
    return nil, Compile_Error{message = adapter_import_hint(group.operation, ty, message), span = span}
}

// Operations with the same name can be shared by distinct protocols.
// Only an explicit implementation of the core protocol opts a receiver in.
installed_core_member :: proc(e: ^Emitter, group: ^Const_Decl, ty: string) -> ^Operation_Member {
    if group == nil { return nil }
    member := operation_binding_for_type(e, group, ty)
    if member != nil && member.external && contains_text(group.operation.core_receivers, member.receiver) {
        return member
    }
    return nil
}

// Direct calls and forwarded calls must select the same member. Only a
// generic slice accepts an entire family. Other receivers match exactly.
operation_member_for_type :: proc(e: ^Emitter, group: ^Const_Decl, ty: string) -> (^Proc_Decl, bool) {
    if member := operation_binding_for_type(e, group, ty); member != nil {
        if impl, ok := find_proc_decl(e, member.name); ok { return impl, member.external }
    }
    return nil, false
}

operation_binding_for_type :: proc(e: ^Emitter, group: ^Const_Decl, ty: string) -> ^Operation_Member {
    for &member in group.operation.members {
        if member.receiver == "[]" {
            if collection_shape(e, ty) != .Array { continue }
            // Value operations use a separate family for fixed arrays to
            // avoid making a stack copy solely to obtain a slice.
            if len(group.operation.inputs) == 0 && type_text_is_fixed_array(ty) { continue }
        } else if member.receiver == "[$N]" {
            if !type_text_is_fixed_array(ty) { continue }
        } else if !callback_type_texts_equivalent(e, member.receiver, ty) { continue }
        return &member
    }
    return nil
}

// An inner call can lack a result type because its own receiver failed
// protocol selection. Diagnose that receiver before blaming the outer call.
// Follow only resolved positional calls, without specializing or emitting them.
mapping_receiver_types :: proc(e: ^Emitter, form: CST_Form, item: ^Protocol_Item) -> (string, string, Compile_Error) {
    receiver := form.items[item.index+1]
    ty, known := obvious_form_type(e, receiver)
    if !known {
        if receiver.kind == .List && len(receiver.items) > 0 &&
           receiver.items[0].kind == .Symbol && !receiver.items[0].local_call {
            args := receiver.items[1:]
            _, nested, resolved := resolve_call_with_args(e, receiver.items[0].text, args)
            if resolved && len(nested.mapping_requirements) > 0 &&
               len(args) == len(nested.params) && first_keyword_arg_tail_start(args) < 0 {
                for &inner in nested.protocol_items {
                    _, _, err := mapping_receiver_types(e, receiver, &inner)
                    if err.message != "" { return "", "", err }
                }
            }
        }
        return "", "", Compile_Error{message = fmt.tprintf("cannot infer receiver type for %s", extension_display_name(item.protocol)), span = receiver.span}
    }
    element, valid := protocol_item_type(e, item, ty)
    if valid { return ty, element, {} }
    message := fmt.tprintf("expected %s receiver, got %s", extension_display_name(item.protocol), extension_display_name(ty))
    if group, found := find_overload_decl(e, item.operation); found {
        message = adapter_import_hint(group.operation, ty, message, item.protocol)
    }
    failure := Compile_Error{message = message, span = receiver.span}
    return "", "", mapping_call_error(e, failure, mapping_call_label(form.items[0]), form.items[0].span)
}

// A typed callback forwarded from the caller still carries its local type
// binder. Check inputs and individual result slots in that scope before
// the emitted helper regains its own, independently named binder.
forwarded_callback_matches :: proc(e: ^Emitter, expected, actual: string) -> bool {
    inputs, _ := proc_type_param_types(expected)
    defer delete_string_slice(&inputs)
    args, _ := proc_type_param_types(actual)
    defer delete_string_slice(&args)
    if len(inputs) != len(args) { return false }
    for ty, i in inputs {
        if !callback_type_texts_equivalent(e, ty, extension_type_name(args[i])) { return false }
    }
    results, _ := proc_type_return_types(expected)
    defer delete(results)
    outputs, _ := proc_type_return_types(actual)
    defer delete(outputs)
    if len(results) != len(outputs) { return false }
    for ty, i in results {
        if !callback_type_texts_equivalent(e, ty, extension_type_name(outputs[i])) { return false }
    }
    return true
}

// A qualified Odin overload is not a constant argument for $f. Supply
// the selected procedure, retaining the group if a local hides its name.
prepare_mapping_call :: proc(e: ^Emitter, callee: ^Proc_Decl, form: CST_Form) -> (CST_Form, Compile_Error) {
    args := form.items[1:]
    if len(args) != len(callee.params) || first_keyword_arg_tail_start(args) >= 0 {
        return {}, Compile_Error{message = "experimental mapping requires all arguments in positional order", span = form.span}
    }
    call := form
    call.items = nil
    append(&call.items, ..form.items[:])
    for &item in callee.protocol_items {
        ty, element, receiver_err := mapping_receiver_types(e, form, &item)
        if receiver_err.message != "" { return {}, receiver_err }
        if err := repeated_receiver_error(e, form, callee.params[:], item.index); err.message != "" {
            return {}, err
        }
        when STATIC_PROTOCOLS {
            if op := operation_contract(e, item.operation); op != nil && op.item_slot != 0 {
                if err := lookup_argument_error(e, form, callee.params[:]); err.message != "" { return {}, err }
                if item.name != "" {
                    for param, i in callee.params {
                        if param.ty != item.name { continue }
                        actual, inferred := obvious_form_type(e, args[i])
                        if inferred && !callback_type_texts_equivalent(e, element, actual) {
                            return {}, Compile_Error{
                                message = fmt.tprintf("%s argument %d must match the %s value for %s, expected %s, got %s",
                                    extension_display_name(form.items[0].text), i+1, extension_display_name(item.protocol),
                                    extension_display_name(ty), extension_display_name(element), extension_display_name(actual)),
                                span = args[i].span,
                            }
                        }
                    }
                }
            }
        }
        // Dispatch on the receiver cannot convert a Data argument into
        // native item storage. Check each slot before specialization loses T.
        if item.name != "" {
            for p, i in callee.params {
                elem, array := dynamic_array_element_type(p.ty)
                if !array || elem != item.name { continue }
                actual, known := obvious_form_type(e, args[i])
                if !known || !type_text_is_managed_value(e, actual) { continue }
                if installed_collection_decl(e, callee.name) && callee.returns.single_ty == p.ty {
                    return {}, {message = "into with a Data destination requires sequential Data as the source. Use (into Data (map f) source) to collect it first",
                                span = args[item.index].span}
                }
                return {}, {message = fmt.tprintf("argument %d requires [dynamic]%s, got Data", i+1, extension_display_name(element)),
                            span = args[i].span}
            }
        }
    }
    if len(callee.protocol_items) > 0 {
        // Validate against the same bindings that specialize the call. A
        // callback result can depend on another callback in either position.
        names, types, forwarded: [dynamic]string
        defer delete(names)
        defer delete(types)
        defer delete(forwarded)
        for p, idx in callee.params {
            if !type_text_is_proc(p.ty) { continue }
            if names == nil { names, types, _ = proc_decl_call_type_bindings(e, callee, args, forwarded = &forwarded) }
            if len(forwarded) != 0 && args[idx].kind == .Symbol {
                name := map_name(args[idx].text)
                defer delete(name)
                if ty, local := lookup_local_type(e, name); local && type_text_is_proc(ty) {
                    expected := substitute_type_names(p.ty, names[:], types[:])
                    defer delete(expected)
                    if !strings.contains(expected, "$") && !forwarded_callback_matches(e, expected, ty) {
                        return {}, {message = fmt.tprintf("expected %s callback, got %s", expected, ty), span = args[idx].span}
                    }
                }
            }
            mapping, err := protocol_item_callback(e, callee, names[:], types[:], idx, args[idx], true)
            if err.message != "" { return {}, err }
            if mapping.member != "" {
                if _, local := lookup_local_type(e, mapping.member); !local { call.items[idx+1].text = mapping.member }
            }
        }
    }
    for req in callee.mapping_requirements {
        mapping, err := forwarded_mapping(e, callee, args, req, form.span)
        if err.message != "" {
            when STATIC_PROTOCOLS {
                if req.evidence != nil && req.callback_index < 0 {
                    err = mapping_requirement_error(e, err, req, form.items[0])
                }
            }
            return {}, err
        }
        if mapping.member == "" { continue }
        if _, local := lookup_local_type(e, mapping.member); local { continue }
        call.items[req.callback_index+1].text = mapping.member
    }
    if err := scratch_mapping(e, callee, call); err.message != "" { return {}, err }
    return call, {}
}

// A new native table can be released after a non-consuming call that
// produces its own table or a scalar. String keys refer to external bytes.
// Restrict values to plain copies, excluding pointers into a bucket.
temporary_map_receiver :: proc(e: ^Emitter, form: CST_Form, ty: string, index: int) -> bool {
    if form.items[0].local_call { return false }
    key, value, table := map_type_parts(ty)
    if !table || (key != "string" && !type_text_is_plain_value(e, key)) || !type_text_is_plain_value(e, value) { return false }
    call := direct_arguments(e, form)
    arg := call_argument(call, index-1)
    fn := arg.decl
    if fn == nil || len(fn.params) != len(call.actuals) || call.named_start >= 0 ||
       !type_text_is_map(fn.params[arg.slot].ty) || fn.returns.kind != .Single ||
       call_arg_transfers_owned_result(e, form, index) { return false }
    out, known := obvious_form_type(e, form)
    if !known { return false }
    // A scalar alone does not rule out handing the table to another
    // owner. Check the actual parameter in the selected procedure.
    if is_numeric_scalar_type(out) || out == "bool" {
        return argument_storage(e, arg).kind == .Read
    }
    if index != 1 || !type_text_is_map(fn.returns.single_ty) || fn.owned_result_uncertain ||
       !form_is_owned_result(form, e) { return false }
    out_key, out_value, is_table := map_type_parts(out)
    return is_table && out_key == key && type_text_is_plain_value(e, out_value)
}

// A protocol receiver can lend its array during a reduction. An ordinary
// parameter can also supply a read-only input to a fresh result. Both must
// prove that the output survives cleanup of this particular argument.
temporary_collection_input :: proc(e: ^Emitter, form: CST_Form, index: int) -> bool {
    if e == nil || index < 1 || form.kind != .List || form.items[0].kind != .Symbol ||
       form.items[index].kind != .List { return false }
    item := form.items[index]
    if form.items[0].local_call || !form_produces_owned_value(item, e) { return false }
    if index == len(form.items)-1 && native_result_is_measurement(e, form) {
        return form_supports_automatic_native_delete(item, e)
    }
    ty, known := obvious_form_type(e, item)
    if known && type_text_is_map(ty) { return temporary_map_receiver(e, form, ty, index) }
    elem, is_dynamic := dynamic_array_element_type(ty)
    if !known || !is_dynamic { return false }

    head := form.items[0].text
    selected, callee, found := resolve_call_with_args(e, head, form.items[1:])
    if !found || len(callee.params) != len(form.items)-1 { return false }
    receiver := false
    name := map_name(head)
    defer delete(name)
    if op := operation_contract(e, name); op != nil {
        receiver = op.receiver_index == index-1
    }
    // A concrete specialization still consumes the collection in the
    // same argument slot, even though it has no mapping requirements.
    if group, ok := find_overload_decl(e, name); ok && group.derived_overload != nil {
        for slot in group.derived_overload.receivers {
            if slot.index == index-1 { receiver = true; break }
        }
    }
    for req in callee.mapping_requirements {
        if req.receiver == extension_type_name(callee.params[index-1].ty) {
            receiver = true
            break
        }
    }
    result, inferred := obvious_form_type(e, form)
    if !inferred { return false }
    // An owned outer buffer can still hold borrowed inner arrays. Require
    // the producer's cleanup contract before releasing either level.
    nested_source := EXPERIMENTAL_EXTENSIONS && type_text_is_dynamic_array(elem)
    if nested_source && nested_result_cleanup(e, item) == "" { return false }
    if is_numeric_scalar_type(result) || result == "bool" { return receiver }
    out, is_array := dynamic_array_element_type(result)
    if !is_array || !form_is_owned_result(form, e) { return false }
    if !receiver {
        // Overload candidates used only for inference cannot establish a
        // storage contract. The selected parameter must only read its array.
        if selected != callee.name || callee.owned_result_uncertain { return false }
        arg := call_argument(selected_arguments(callee, form.items[1:], e), index-1)
        if argument_storage(e, arg).kind != .Read { return false }
    }
    // Ownership of the output buffer alone does not prove independence
    // of its elements, e.g. strings borrowed from a temporary Data array.
    // An owned array of built-in Data carries one reference per item.
    // Its cleanup releases those references as well as the buffer.
    if leaf, nested := dynamic_array_element_type(out); EXPERIMENTAL_EXTENSIONS && nested {
        return (type_text_is_plain_value(e, leaf) || type_text_is_managed_value(e, leaf)) &&
               nested_result_cleanup(e, form) != ""
    }
    return (!nested_source && !type_text_has_managed_lifecycle(e, elem)) ||
           type_text_is_plain_value(e, out) || type_text_is_managed_value(e, out)
}

Mapping_Ownership_Query :: struct {
    decl: ^Proc_Decl,
    parent: ^Mapping_Ownership_Query,
}

// Lifetime analysis runs before emission and can visit a caller in a
// different package. Bind the callee's parameters here, without registering
// an emitted specialization for a speculative ownership query.
mapping_result_owned :: proc(e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form) -> bool {
    if decl.returns.kind != .Single { return false }
    // Bound recursion by the active declarations. Each concrete body
    // gets the normal expression depth budget of a top-level procedure.
    for q := e.mapping_ownership_query; q != nil; q = q.parent {
        if q.decl == decl { return false }
    }
    query := Mapping_Ownership_Query{decl, e.mapping_ownership_query}
    e.mapping_ownership_query = &query
    defer e.mapping_ownership_query = query.parent
    names, types, known := proc_decl_call_type_bindings(e, decl, args)
    defer delete(names)
    defer delete(types)
    if !known { return false }
    concrete := decl^
    concrete.returns = specialize_return_spec(e, decl.returns, names[:], types[:])
    if concrete.returns.kind != .Single { return false }
    defer delete(concrete.returns.single_ty)
    if type_text_is_managed_value(e, concrete.returns.single_ty) { return false }
    concrete.params = specialize_params(decl.params[:], names[:], types[:])
    defer {
        for p in concrete.params { delete(p.ty) }
        delete(concrete.params)
    }
    push_local_type_scope(e)
    defer pop_local_type_scope(e)
    for p in concrete.params { bind_local_type(e, extension_type_name(p.name), p.ty, p.ownership) }
    return proc_decl_infers_owned_result(e, &concrete)
}

// The collection selects a procedure before its callback is resolved. The
// procedure signature supplies the item type even for opaque collections.
Mapping_Callback :: struct {
    inputs, output: string,
    field: bool,
    member: string,
}

mapping_callback :: proc(
    e: ^Emitter, decl: ^Proc_Decl, args: []CST_Form, validate_result := false,
) -> (Mapping_Callback, Compile_Error) {
    if !decl.operation_member || len(args) != len(decl.params) { return {}, {} }
    ty, _ := obvious_form_type(e, args[len(args)-1])
    if member := transform_reduction_member(e, ty); member != nil && member.name == decl.name && scratch_reduction(e, member) {
        if err := scratch_callback(e, args[0], true); err.message != "" { return {}, err }
    }
    if !validate_result && args[0].kind != .Symbol { return {}, {} }
    return mapping_callback_for_type(e, decl, args[0], ty, decl, args, 0, validate_result)
}

// Resolve the callback from the selected implementation. The item comes
// from the receiver, other inputs from constants or the caller's arguments.
// An index and a seed are distinguished by their types, never by arity.
mapping_callback_for_type :: proc(
    e: ^Emitter, impl: ^Proc_Decl, callback: CST_Form, collection: string,
    callee: ^Proc_Decl = nil, args: []CST_Form = nil, callback_index := 0, validate_result := false,
) -> (Mapping_Callback, Compile_Error) {
    inputs, _ := proc_type_param_types(impl.params[0].ty)
    defer delete(inputs)
    output, _ := proc_type_single_return_type(impl.params[0].ty)
    last := len(inputs)-1
    if last < 0 { return {}, {} }
    if strings.has_prefix(inputs[last], "$") {
        elem, ok := collection_element_type(collection)
        if !ok || strings.has_prefix(elem, "$") { return {}, {} }
        if output == inputs[last][1:] { output = elem }
        inputs[last] = elem
    }
    if callee != nil {
        params, parsed := proc_type_param_types(callee.params[callback_index].ty)
        defer delete(params)
        if !parsed || len(params) != len(inputs) {
            return {}, Compile_Error{message = "operation callback arity does not match", span = callback.span}
        }
        for input, i in inputs[:last] {
            if !strings.has_prefix(input, "$") { continue }
            ty := extension_type_name(params[i])
            if actual, found := extension_actual_type(e, callee, args, ty); found {
                ty = actual
            } else if strings.has_prefix(params[i], "$") {
                return {}, Compile_Error{message = fmt.tprintf("cannot infer callback input %d", i+1), span = callback.span}
            }
            if output == input[1:] { output = ty }
            inputs[i] = ty
        }
    }

    return resolve_mapping_callback(e, callback, collection, inputs[:], output, validate_result)
}

// The element type of []$U is bound by normal call inference. Validate
// the surrounding slice here, including for field selectors and overloads.
mapping_result_matches :: proc(e: ^Emitter, expected, actual: string) -> bool {
    if strings.has_prefix(expected, "[]$") && valid_odin_decl_name(expected[3:]) {
        return type_text_is_slice(actual)
    }
    return callback_type_texts_equivalent(e, expected, actual)
}

// Only a value method with a fixed scalar result can stand for a
// unary function. Its input type must be known before choosing the
// member. Keep native overload families on their ordinary path.
scalar_method_callback :: proc(group: ^Const_Decl) -> bool {
    if group == nil || group.operation == nil || len(group.overload_members) != 0 { return false }
    op := group.operation
    return len(op.protocols) > 0 && len(op.params) == 1 && op.receiver_index == 0 &&
           type_text_is_plain_value_scalar(op.result)
}

mapping_output :: proc(fn: ^Proc_Decl) -> string {
    if fn.returns.kind == .Named { return strings.trim_prefix(return_spec_text(fn.returns), " -> ") }
    return fn.returns.single_ty
}

resolve_mapping_callback :: proc(
    e: ^Emitter, callback: CST_Form, collection: string, inputs: []string, output: string, validate_result: bool,
) -> (Mapping_Callback, Compile_Error) {
    name := map_name(callback.text)
    _, field := field_from_selector(callback)
    group, overloaded := find_overload_decl(e, name)
    local, bound := lookup_local_type(e, name)
    if callback.bound_transform { bound = false }
    named := strings.has_prefix(output, "(")
    fixed := output != "" && !named && !strings.has_prefix(output, "$")
    when EXPERIMENTAL_EXTENSIONS {
        if callback.captured_constant {
            if len(inputs) != 1 || named {
                return {}, {message = "captured constant needs a unary callback with a single result", span = callback.span}
            }
            fn, err, ok := parse_callback_literal(e, callback, inputs[0])
            if !ok { return {}, err }
            actual := fn.returns.single_ty
            if fixed && !mapping_result_matches(e, output, actual) {
                return {}, {message = fmt.tprintf("callback must return %s, got %s", output, actual), span = callback.span}
            }
            return {inputs = inputs[0], output = actual}, {}
        }
    }
    // A closed-over callback still has the declared input and results of
    // its unary signature. Check them before capture parameters are added.
    if validate_result && len(inputs) == 1 && callback.source_text != "" && decl_head_name(callback) == "fn" {
        fn, issue, ok := parse_callback_literal(e, callback, inputs[0])
        if !ok { return {}, issue }
        if len(fn.params) == 1 {
            signature := Proc_Decl{params = fn.params, returns = fn.returns}
            if err := check_callable_callback(e, &signature, callback, inputs[0], output); err.message != "" { return {}, err }
        }
    }
    unary := callback.kind == .Symbol && !bound && !field && !overloaded && len(inputs) == 1
    if unary {
        if fn := callable_constant_proc(e, callback); fn != nil {
            // Bind the complete result before checking the specialized
            // signature. A separate status must never be discarded.
            if named && fn.returns.kind != .Named {
                return {}, {message = fmt.tprintf("callback %s returns one value, expected multiple results", mapping_call_label(callback)), span = callback.span}
            }
            if !named || validate_result {
                if issue := check_callable_callback(e, fn, callback, inputs[0], output); issue.message != "" { return {}, issue }
            }
            return {inputs = inputs[0], output = mapping_output(fn), member = fn.name}, {}
        }
    }
    if unary && !named {
        if fn, found := find_proc_decl(e, name); found {
            if sig, err, generic := generic_unary_signature(e, fn, inputs[0], callback.span); generic {
                if err.message != "" { return {}, err }
                actual := sig.output
                if fixed && !mapping_result_matches(e, output, actual) {
                    return {}, {message = fmt.tprintf("callback must return %s, got %s", output, actual), span = callback.span}
                }
                return {inputs = inputs[0], output = actual}, {}
            }
        }
    }
    if callback.kind != .Symbol || bound || (!field && !overloaded) {
        if validate_result && fixed {
            actual, known := source_callback_return_item_type(e, callback)
            if bound && callback.kind == .Symbol { actual, known = proc_type_single_return_type(local) }
            if known && !strings.contains(actual, "$") && !mapping_result_matches(e, output, actual) {
                return {}, Compile_Error{
                    message = fmt.tprintf("callback must return %s for %s, got %s", output, extension_display_name(collection), actual),
                    span = callback.span,
                }
            }
        }
        return {}, {}
    }

    signature := strings.join(inputs[:], ", ")
    if field {
        if named { return {}, Compile_Error{message = "field selector cannot return multiple values", span = callback.span} }
        if len(inputs) != 1 { return {}, Compile_Error{message = "field selector requires a unary callback", span = callback.span} }
        fields, ok := field_path_from_selector(callback)
        defer delete(fields)
        if !ok { return {}, {} }
        ty, err, found := struct_field_type_for_update_path(e, inputs[0], fields[:], "mapping callback", callback.span)
        if !found { return {}, err }
        if fixed && !mapping_result_matches(e, output, ty) {
            return {}, Compile_Error{message = fmt.tprintf("callback %s must return %s, got %s", callback.text, output, ty), span = callback.span}
        }
        return {inputs = signature, output = ty, field = true}, {}
    }

    if scalar_method_callback(group) {
        op := group.operation
        if len(inputs) != 1 || named {
            return {}, {message = fmt.tprintf("%s requires a unary callback with a single result", op.source_name), span = callback.span}
        }
        member, _ := operation_member_for_type(e, group, inputs[0])
        if member == nil {
            return {}, {message = fmt.tprintf("no implementation of %s for %s", op.source_name,
                       extension_display_name(inputs[0])), span = callback.span}
        }
        if fixed && !mapping_result_matches(e, output, op.result) {
            return {}, {message = fmt.tprintf("callback %s must return %s, got %s", op.source_name, output, op.result), span = callback.span}
        }
        if err, ok := validate_callback_decl(e, member, callback.span); !ok { return {}, err }
        if _, hidden := lookup_local_type(e, member.name); hidden {
            return {}, {message = fmt.tprintf("a local hides the selected implementation of %s", op.source_name), span = callback.span}
        }
        if e.call_inspection != nil {
            inspect_call_use(e, callback.span, "selected", member.name, mapping_method_label(op))
        }
        return {inputs = signature, output = op.result, member = member.name}, {}
    }

    selected, issue := match_callback_overload(e, callback, group, inputs, .Named if named else .Single, output)
    if issue.message != "" { return {}, issue }
    actual := mapping_output(selected)
    if fixed && !mapping_result_matches(e, output, actual) {
        return {}, Compile_Error{message = fmt.tprintf("callback %s must return %s, got %s", callback.text, output, actual), span = callback.span}
    }
    return {inputs = signature, output = actual, member = selected.name}, {}
}

// Mapping can constrain the result shape before selection. With no
// result constraint, keep selects by inputs alone and validates the
// chosen procedure's value/presence pair afterwards.
match_callback_overload :: proc(
    e: ^Emitter, callback: CST_Form, group: ^Const_Decl, inputs: []string,
    result: Return_Kind = .None, output := "",
) -> (^Proc_Decl, Compile_Error) {
    ambiguous := false
    selected: ^Proc_Decl
    members: for member in group.overload_members {
        candidate, known := find_proc_decl(e, member)
        if !known { return nil, Compile_Error{message = fmt.tprintf("cannot inspect callback overload %s", mapping_call_label(callback)), span = callback.span} }
        if len(candidate.params) != len(inputs) { continue }
        if result == .Named {
            if candidate.returns.kind != .Named { continue }
            if matches, _ := named_callback_returns_match_expected(e, output, candidate.returns.named[:]); !matches { continue }
        } else if result == .Single && candidate.returns.kind != .Single { continue }
        for input, i in inputs {
            if !callback_type_texts_equivalent(e, candidate.params[i].ty, input) { continue members }
        }
        if selected != nil {
            ambiguous = true
            break
        }
        selected = candidate
    }
    if selected != nil && !ambiguous { return selected, {} }

    display := strings.builder_make()
    defer strings.builder_destroy(&display)
    if len(inputs) > 1 { strings.write_byte(&display, '(') }
    for input, i in inputs {
        if i > 0 { strings.write_string(&display, ", ") }
        strings.write_string(&display, extension_display_name(input))
    }
    if len(inputs) > 1 { strings.write_byte(&display, ')') }
    message := "ambiguous callback %s for %s" if ambiguous else "no overload of %s accepts %s"
    return nil, {message = fmt.tprintf(message, mapping_call_label(callback), strings.to_string(display)), span = callback.span}
}

// Restrict conversion to synchronous eager mapping. Captured and field
// callbacks bypass the normal dynamic-array-to-slice coercion.
mapping_slice_argument :: proc(e: ^Emitter, decl: ^Proc_Decl, arg: CST_Form, text: string, specialized: bool, receiver_index: int) -> string {
    if !type_text_is_slice(decl.params[receiver_index].ty) { return text }
    ty, known := obvious_form_type(e, arg)
    if !known { return text }
    if specialized && type_text_is_dynamic_array(ty) { return slice_all_expr_text(text) }
    if !type_text_is_fixed_array(ty) { return text }
    // Odin cannot slice a fixed array returned by a function, a literal
    // or a by-value parameter. A local compound literal gives the value
    // addressable storage for this call without re-evaluating it.
    return fmt.tprintf("(&[1]%s{{%s}})^[0][:]", ty, text)
}

mapping_group :: proc(e: ^Emitter, name: string, arity: int) -> bool {
    if arity < 2 { return false }
    contract := operation_contract(e, name)
    return contract != nil && len(contract.inputs) > 0 && len(contract.params) == arity
}

unresolved_operation_call :: proc(e: ^Emitter, name: string, form: CST_Form) -> (Compile_Error, bool) {
    args, span := form.items[1:], form.span
    when EXPERIMENTAL_EXTENSIONS {
        if group, ok := find_overload_decl(e, name); ok && group.derived_overload != nil &&
           len(group.derived_overload.receivers) > 1 {
            if _, local := lookup_local_type(e, name); local { return {}, false }
            _, err := multi_receiver_member(e, group, args, span)
            return err, err.message != ""
        }
    }
    contract := operation_contract(e, name)
    if contract == nil { return {}, false }
    if len(contract.params) != len(args) || first_keyword_arg_tail_start(args) >= 0 {
        return Compile_Error{message = fmt.tprintf("%s expects %d positional arguments", contract.source_name, len(contract.params)), span = span}, true
    }
    receiver := args[contract.receiver_index]
    ty, known := obvious_form_type(e, receiver)
    if !known || strings.contains(ty, "$") {
        if len(contract.inputs) == 0 {
            return Compile_Error{message = fmt.tprintf("cannot infer receiver for %s", contract.source_name), span = receiver.span}, true
        }
        return {}, false
    }
    _, err := mapping_implementation(e, name, ty, receiver.span)
    if err.message != "" && e.mapping_trace != nil {
        err = mapping_call_error(e, err, mapping_method_label(contract), form.items[0].span)
    }
    return err, err.message != ""
}
