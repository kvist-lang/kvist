package kvist

import "core:strings"

// A linked declaration describes which arguments can supply an item to
// the result. It does not prove that a buffer is fresh, or authorize a
// delete. All slots are formal parameter indices, with -1 for absence.
Collection_Contract :: struct {
    decl: ^Proc_Decl,
    operation, item: string,
    receiver, callback, seed: int,
    arity, outputs: int,
    result: enum {None, Item, Optional_Item, Buffer, Projection, Optional_Projection, Fold, Grouped},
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

collection_contract :: proc(e: ^Emitter, fn: ^Proc_Decl) -> Collection_Contract {
    fact := Collection_Contract{decl = fn, receiver = -1, callback = -1, seed = -1}
    if fn == nil || e == nil || len(fn.protocol_items) > 1 { return fact }
    if len(fn.protocol_items) == 1 {
        item := fn.protocol_items[0]
        if item.name == "" { return fact }
        fact.receiver, fact.item, fact.operation = item.index, item.name, item.operation
    } else {
        if len(fn.mapping_requirements) == 0 { return fact }
        fact.receiver, fact.operation = collection_reduction_receiver(e, fn)
        if fact.receiver < 0 { return fact }
    }
    optional := fn.returns.kind == .Named && len(fn.returns.named) == 2 && fn.returns.named[1].ty == "bool"
    output := fn.returns.single_ty
    if optional {
        output = fn.returns.named[0].ty
    } else if fn.returns.kind != .Single { return fact }
    elem, array := dynamic_array_element_type(output)
    if fact.item != "" {
        if output == fact.item {
            fact.result = .Optional_Item if optional else .Item
            return fact
        }
        if !optional && array && elem == fact.item {
            fact.result = .Buffer
            return fact
        }
        if inner, grouped := collection_group_item(output); !optional && grouped && inner == fact.item {
            fact.result = .Grouped
            return fact
        }
    }
    // A callback supplies the projected type or updates the accumulator.
    // The bool in [value, ok] controls selection and carries no storage.
    // An accumulator can also be emitted as a history of intermediate values.
    result := output if !array || optional else elem
    matched := fact
    for param, i in fn.params {
        if !type_text_is_proc(param.ty) { continue }
        returns, parsed := proc_type_return_types(param.ty)
        defer delete(returns)
        if !parsed || (len(returns) != 1 && (len(returns) != 2 || returns[1] != "bool")) ||
           extension_type_name(returns[0]) != result { continue }
        inputs, valid := proc_type_param_types(param.ty)
        defer delete_string_slice(&inputs)
        if !valid || len(inputs) == 0 { continue }
        item := inputs[len(inputs)-1]
        if fact.item != "" {
            if extension_type_name(item) != fact.item { continue }
        } else if !strings.has_prefix(item, "$") { continue }
        seed := -1
        if len(inputs) == 2 && extension_type_name(inputs[0]) == result {
            for other, j in fn.params {
                if j == i || j == fact.receiver || extension_type_name(other.ty) != result { continue }
                if seed >= 0 { return fact }
                seed = j
            }
        }
        if !array && !optional && seed < 0 { continue }
        if matched.callback >= 0 { return fact }
        matched.callback, matched.seed = i, seed
        matched.arity, matched.outputs = len(inputs), len(returns)
        if optional { matched.result = .Optional_Projection }
        else if array { matched.result = .Projection }
        else { matched.result = .Fold }
    }
    return matched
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
collection_call_contract :: proc(e: ^Emitter, call: CST_Form, name: string) -> Collection_Contract {
    if call.kind != .List || len(call.items) < 2 || call.items[0].local_call { return {} }
    if _, local := lookup_local_type(e, name); local { return {} }
    args := call.items[1:]
    decl, known := find_proc_decl(e, name)
    if !known {
        group, found := find_overload_decl(e, name)
        if !found { return {} }
        if op := group.operation; op != nil {
            if len(args) != len(op.params) || first_keyword_arg_tail_start(args) >= 0 { return {} }
            fact := Collection_Contract{operation = name, receiver = op.receiver_index, callback = -1, seed = -1}
            if collection_reduction_operation(op) {
                fact.result, fact.callback, fact.seed = .Fold, 0, 1
                fact.arity, fact.outputs = len(op.inputs), 2
            } else if len(op.inputs) == 0 {
                if op.associated { fact.result = .Item }
                if op.item_slot == 1 && len(op.named_results) == 2 && op.named_results[1].ty == "bool" {
                    fact.result = .Optional_Item
                }
            }
            return fact
        }
        if group.derived_overload == nil { return {} }
        decl, known = resolve_overload_member(e, name, args)
    }
    if !known || len(args) != len(decl.params) || first_keyword_arg_tail_start(args) >= 0 { return {} }
    return collection_contract(e, decl)
}

// Borrow analysis runs before prepare_mapping_call replaces an overload
// with its selected member. Resolve against the actual associated item,
// not the initial iterator item, which an earlier stage may have changed.
collection_callback_member :: proc(e: ^Emitter, fact: Collection_Contract, args: []CST_Form) -> ^Proc_Decl {
    cb := args[fact.callback]
    if cb.kind != .Symbol || cb.local_call || fact.decl == nil || fact.item == "" { return nil }
    name := map_name(cb.text)
    defer delete(name)
    if _, group := find_overload_decl(e, name); !group { return nil }
    ty, known := obvious_form_type(e, args[fact.receiver])
    if !known { return nil }
    element, valid := protocol_item_type(e, &fact.decl.protocol_items[0], ty)
    if !valid { return nil }
    mapping, issue := protocol_item_callback(e, fact.decl, {fact.item}, {element}, fact.decl.params[fact.callback].ty, cb)
    if issue.message != "" || mapping.member == "" { return nil }
    if _, local := lookup_local_type(e, mapping.member); local { return nil }
    member, _ := find_proc_decl(e, mapping.member)
    return member
}
