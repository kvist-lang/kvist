package kvist

import "core:strings"

// A linked declaration describes which arguments can supply an item to
// the result. It does not prove that a buffer is fresh, or authorize a
// delete. All slots are formal parameter indices, with -1 for absence.
Collection_Contract :: struct {
    decl: ^Proc_Decl,
    operation, item: string,
    receiver, callback, seed: int,
    input, arity, outputs: int,
    input_type, next_type: string,
    // Zero denotes a single result. Named results use one-based slots, like Operation_Contract.
    result_slot: int,
    result: enum {None, Item, Buffer, Value_Projection, Projection, Optional_Projection, Fold, Grouped},
}

// Protocol linking has already verified the callback-first convention.
// Identify a reduction by the accumulator relationship. Native receivers
// can use this operation before any external adapter has been installed.
collection_reduction_operation :: proc(op: ^Operation_Contract) -> bool {
    if op == nil || len(op.params) != 3 || len(op.inputs) != 2 || op.receiver_index != 2 ||
       op.result == "" || extension_type_name(op.inputs[0]) != op.result ||
       op.params[1].ty != op.result { return false }
    outputs, ok := proc_type_return_types(op.params[0].ty)
    defer delete(outputs)
    return ok && len(outputs) == 2 && outputs[0] == op.result && outputs[1] == "bool"
}

// Two parameters of the same receiver type do not identify which one
// is traversed. Keep that case unresolved until the call is specialized.
collection_reduction_receiver :: proc(e: ^Emitter, fn: ^Proc_Decl) -> (int, string) {
    receiver, operation := -1, ""
    for req in fn.mapping_requirements {
        if !collection_reduction_operation(operation_contract(e, req.operation)) { continue }
        for p, i in fn.params {
            if extension_type_name(p.ty) != req.receiver { continue }
            if receiver >= 0 && (receiver != i || operation != req.operation) { return -1, "" }
            receiver, operation = i, req.operation
        }
    }
    return receiver, operation
}

collection_group_item :: proc(ty: string) -> (string, bool) {
    values, array := dynamic_array_element_type(ty)
    if !array {
        _, v, table := map_type_parts(ty)
        if !table { return "", false }
        values = v
    }
    return dynamic_array_element_type(values)
}

// Parse each callback once. Equal concrete types, e.g. two string inputs,
// say nothing about which protocol supplied the value. Only a declared
// callback result variable can connect two steps.
Collection_Callback :: struct {
    index: int,
    inputs: [dynamic]string,
    output: string,
    outputs: int,
}

collection_contracts :: proc(e: ^Emitter, fn: ^Proc_Decl, include_intermediate := false) -> []Collection_Contract {
    if fn == nil || e == nil || (len(fn.protocol_items) == 0 && len(fn.mapping_requirements) == 0) { return nil }
    optional := fn.returns.kind == .Named && len(fn.returns.named) == 2 && fn.returns.named[1].ty == "bool"
    output := fn.returns.single_ty
    if optional { output = fn.returns.named[0].ty }
    else if fn.returns.kind != .Single && fn.returns.kind != .Named && !include_intermediate { return nil }
    elem, array := dynamic_array_element_type(output)
    result := output if !array || optional else elem
    callbacks: [dynamic]Collection_Callback
    defer {
        for &cb in callbacks { delete_string_slice(&cb.inputs) }
        delete(callbacks)
    }
    variables: [dynamic]string
    defer delete(variables)
    for param, i in fn.params {
        if !type_text_is_proc(param.ty) { continue }
        returns, parsed := proc_type_return_types(param.ty)
        defer delete(returns)
        if !parsed { continue }
        inputs, valid := proc_type_param_types(param.ty)
        if !valid { delete_string_slice(&inputs); continue }
        cb := Collection_Callback{index = i, inputs = inputs, outputs = len(returns)}
        if len(returns) == 1 || (len(returns) == 2 && returns[1] == "bool") {
            cb.output = extension_type_name(returns[0])
            if strings.has_prefix(returns[0], "$") { append(&variables, cb.output) }
        }
        append(&callbacks, cb)
    }
    facts := make([dynamic]Collection_Contract, context.temp_allocator)
    roots: [dynamic]Collection_Contract
    defer delete(roots)
    root := Collection_Contract{decl = fn, receiver = -1, callback = -1, seed = -1, input = -1}
    for item in fn.protocol_items {
        if item.name == "" { continue }
        fact := root
        fact.receiver, fact.item, fact.operation = item.index, item.name, item.operation
        append(&roots, fact)
        // Item identity is independent of the other results. A status
        // enum, counter or second item need not be a boolean success flag.
        if fn.returns.kind == .Named {
            for field, slot in fn.returns.named {
                if field.ty != item.name { continue }
                fact.result, fact.result_slot = .Item, slot+1
                append(&facts, fact)
            }
            continue
        }
        if output == item.name {
            fact.result = .Item
        } else if !optional && array && elem == item.name {
            fact.result = .Buffer
        } else if inner, grouped := collection_group_item(output); !optional && grouped && inner == item.name {
            fact.result = .Grouped
        }
        if fact.result != .None { append(&facts, fact) }
    }
    // Older forwarding reducers introduce the element on the step itself.
    if len(fn.protocol_items) == 0 {
        root.receiver, root.operation = collection_reduction_receiver(e, fn)
        if root.receiver >= 0 { append(&roots, root) }
    }
    // Visit each reachable variable once per receiver. A join with two
    // inputs of the same type contributes two edges but only one successor.
    for source in roots {
        pending: [dynamic]string
        append(&pending, source.item)
        defer delete(pending)
        for pos := 0; pos < len(pending); pos += 1 {
            ty := pending[pos]
            for cb in callbacks {
                for input, slot in cb.inputs {
                    if ty == "" {
                        if slot != len(cb.inputs)-1 || !strings.has_prefix(input, "$") { continue }
                    } else if extension_type_name(input) != ty { continue }
                    fact := source
                    fact.callback, fact.input, fact.arity, fact.outputs = cb.index, slot, len(cb.inputs), cb.outputs
                    fact.input_type = ty
                    if generic_param_in_slice(variables[:], cb.output) {
                        fact.next_type = cb.output
                        if !generic_param_in_slice(pending[:], cb.output) { append(&pending, cb.output) }
                    }
                    if cb.output != "" && cb.output == result {
                        if len(cb.inputs) == 2 && extension_type_name(cb.inputs[0]) == result {
                            for other, j in fn.params {
                                if j == cb.index || j == fact.receiver || extension_type_name(other.ty) != result { continue }
                                if fact.seed >= 0 { fact.seed = -1; break }
                                fact.seed = j
                            }
                        }
                        if optional { fact.result, fact.result_slot = .Optional_Projection, 1 }
                        else if array { fact.result = .Projection }
                        else if fact.seed >= 0 { fact.result = .Fold }
                        else if fact.next_type != "" { fact.result = .Value_Projection }
                    }
                    if include_intermediate || fact.result != .None { append(&facts, fact) }
                }
            }
        }
    }
    return facts[:]
}

// Storage transfer requires a unique, direct edge.
collection_contract :: proc(e: ^Emitter, fn: ^Proc_Decl) -> Collection_Contract {
    facts := collection_contracts(e, fn)
    if len(facts) == 1 && facts[0].input_type == facts[0].item { return facts[0] }
    return {decl = fn, receiver = -1, callback = -1, seed = -1, input = -1}
}

// Library membership is evidence for the element-copy convention of
// installed adapters. A matching signature alone never grants that trust.
installed_collection_decl :: proc(e: ^Emitter, name: string) -> bool {
    if !strings.contains(name, "__") { return false }
    if _, shadowed := lookup_local_type(e, name); shadowed { return false }
    idx, ok := e.decl_indices[name]
    if !ok { return false }
    path := e.decls[idx].source_path
    shipped, installed := resolve_kvist_source_package_from_installed(path, "coll")
    defer delete(shipped)
    dir, _, known := source_package_dir(path)
    defer delete(dir)
    return installed && known && paths_refer_to_same_file(dir, shipped)
}

// Mapping calls require positional arguments before specialization. Keep
// the formal slots here so borrowing and cleanup inspect the same actuals.
// Ordinary overloads without a selected protocol contract stay opaque.
collection_call_contracts :: proc(e: ^Emitter, call: CST_Form, name: string) -> []Collection_Contract {
    if call.kind != .List || len(call.items) < 2 || call.items[0].local_call { return nil }
    if _, local := lookup_local_type(e, name); local { return nil }
    args := call.items[1:]
    decl, known := find_proc_decl(e, name)
    if !known {
        group, found := find_overload_decl(e, name)
        if !found { return nil }
        if op := group.operation; op != nil {
            if len(args) != len(op.params) || first_keyword_arg_tail_start(args) >= 0 { return nil }
            fact := Collection_Contract{operation = name, receiver = op.receiver_index, callback = -1, seed = -1, input = -1}
            if collection_reduction_operation(op) {
                fact.result, fact.callback, fact.seed = .Fold, 0, 1
                fact.input, fact.arity, fact.outputs = len(op.inputs)-1, len(op.inputs), 2
            } else if len(op.inputs) == 0 {
                if op.associated { fact.result = .Item }
                if op.item_slot > 0 && op.item_slot <= len(op.named_results) {
                    fact.result, fact.result_slot = .Item, op.item_slot
                }
            }
            facts := make([]Collection_Contract, 1, context.temp_allocator)
            facts[0] = fact
            return facts
        }
        if group.derived_overload == nil { return nil }
        decl, known = resolve_overload_member(e, name, args)
    }
    if !known || len(args) != len(decl.params) || first_keyword_arg_tail_start(args) >= 0 { return nil }
    return collection_contracts(e, decl, include_intermediate = true)
}

// Borrow analysis runs before prepare_mapping_call replaces an overload
// with its selected member. Resolve against the actual associated item,
// not the initial iterator item, which an earlier stage may have changed.
collection_callback_member :: proc(
    e: ^Emitter, fact: Collection_Contract, args: []CST_Form,
) -> ^Proc_Decl {
    cb := args[fact.callback]
    if cb.kind != .Symbol || cb.local_call || fact.decl == nil || fact.item == "" { return nil }
    name := map_name(cb.text)
    defer delete(name)
    if _, group := find_overload_decl(e, name); !group { return nil }
    names, types, _ := proc_decl_call_type_bindings(e, fact.decl, args)
    defer delete(names)
    defer delete(types)
    signature := substitute_type_names(fact.decl.params[fact.callback].ty, names[:], types[:])
    defer delete(signature)
    inputs, valid := proc_type_param_types(signature)
    defer delete_string_slice(&inputs)
    if !valid { return nil }
    return callback_member_for_inputs(e, name, inputs[:])
}
