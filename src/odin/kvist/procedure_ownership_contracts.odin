package kvist

import "core:strings"

// This deletes the storage described by the pointee. It does not take
// ownership of the pointer itself. A pointer parameter or a cleanup-like
// name alone cannot establish that relationship.
procedure_deletes_native_pointee :: proc(e: ^Emitter, decl: ^Proc_Decl, param: Param) -> bool {
    if len(decl.body) != 1 || !strings.has_prefix(param.ty, "^") ||
       !type_supports_automatic_native_delete(param.ty[1:]) { return false }
    call := decl.body[0]
    if call.kind != .List || len(call.items) != 2 || !is_symbol(call.items[0], "delete") ||
       call.items[0].local_call { return false }
    if !procedure_uses_builtin_delete(e, decl) { return false }
    target := call.items[1]
    if target.kind == .Symbol && strings.has_suffix(target.text, "^") {
        target.text = target.text[:len(target.text)-1]
    } else if target.kind == .List && len(target.items) == 2 && is_symbol(target.items[0], "deref") {
        target = target.items[1]
    } else {
        return false
    }
    return result_symbol_maps_to_name(target, param.name)
}

procedure_uses_builtin_delete :: proc(e: ^Emitter, decl: ^Proc_Decl) -> bool {
    return procedure_uses_builtin(e, decl, "delete")
}

procedure_uses_builtin :: proc(e: ^Emitter, decl: ^Proc_Decl, name: string) -> bool {
    // Resolve the name in the helper. A caller's local bindings are irrelevant.
    for p in decl.params {
        if extension_type_name(p.name) == name { return false }
    }
    if e != nil {
        ensure_emitter_indexes(e)
        if name in e.decl_indices { return false }
    }
    return true
}

// A loop may free the elements before the descriptor is deleted. Accept
// only iteration and direct deletes at the top level. Check every nested
// form, including binding vectors, for exits and descriptor replacement.
native_element_cleanup_prefix :: proc(form: CST_Form) -> bool {
    if form.try_operand || (form.kind == .Keyword && form.text == ":or-return") { return false }
    if form.kind == .List {
        switch decl_head_name(form) {
        case "return", "try", "or-return", "recur", "set!", "odin", "raw-odin", "addr", "mut":
            return false
        }
    }
    for item in form.items {
        if !native_element_cleanup_prefix(item) { return false }
    }
    return true
}

// Return the prefix preceding the proven delete. Only those statements
// can establish element cleanup before the container goes away.
array_cleanup_prefix :: proc(e: ^Emitter, arg: Call_Argument) -> ([]CST_Form, bool) {
    decl := arg.decl
    param := decl.params[arg.slot]
    if !procedure_uses_builtin_delete(e, decl) { return nil, false }
    record_view_dependency(e, decl.name)
    for stmt, i in decl.body {
        if decl_head_name(stmt) == "delete" && len(stmt.items) == 2 &&
           !stmt.items[0].local_call && result_symbol_maps_to_name(stmt.items[1], param.name) {
            return decl.body[:i], true
        }
        head := decl_head_name(stmt)
        if (head != "for" && head != "delete") || !native_element_cleanup_prefix(stmt) { return nil, false }
    }
    return nil, false
}

native_cleanup_address :: proc(arg: CST_Form) -> (string, bool) {
    if arg.kind == .Symbol && len(arg.text) > 1 && arg.text[0] == '&' {
        return arg.text[1:], true
    }
    if arg.kind == .List && len(arg.items) == 2 &&
       (is_symbol(arg.items[0], "addr") || is_symbol(arg.items[0], "mut")) &&
       arg.items[1].kind == .Symbol {
        return arg.items[1].text, true
    }
    return "", false
}

// Procedure ownership contracts are structured compiler facts. Symbol output
// serializes them for tools, while human-readable lifetime output consumes the
// fields directly and diagnostics can share the same representation.
Procedure_Ownership_Contract :: struct {
    result_flow:             Ownership_Result_Flow,
    result_uncertain:        bool,
    owned_result_fields:     []int,
    owned_result_leaf_fields: []Struct_Field,
    result_fields_uncertain: bool,
    consumed_parameters:     [dynamic]int,
}

procedure_result_ownership_contract :: proc(
    decl: ^Proc_Decl,
    e: ^Emitter = nil,
) -> Procedure_Ownership_Contract {
    contract := Procedure_Ownership_Contract{
        result_uncertain = decl.owned_result_uncertain,
        owned_result_fields = decl.owned_result_fields[:],
        owned_result_leaf_fields = decl.owned_result_leaf_fields[:],
        result_fields_uncertain = decl.owned_result_fields_uncertain,
    }
    borrowed_result := decl.borrows_result ||
                       (decl.returns.kind == .Single &&
                       len(decl.body) > 0 &&
                       (borrowed_source_param_tracked(
                            e, decl.body[len(decl.body)-1],
                            decl.returns.single_ty,
                            decl.params[:],
                        ) ||
                        known_odin_call_lifetime(
                            decl.body[len(decl.body)-1],
                        ) == .Borrowed))
    owned_result := !borrowed_result &&
                    (decl.owns_result ||
                     proc_decl_infers_owned_result(e, decl) ||
                     (len(decl.body) > 0 &&
                      form_infers_known_foreign_lifetime(
                          decl.body[len(decl.body)-1],
                          .Owned,
                          e = e,
                      )))
    if borrowed_result {
        contract.result_flow = .Borrowed
    } else if owned_result {
        contract.result_flow = .Owned
    }
    return contract
}

// A copied descriptor does not give the callee the caller's backing store.
// Explicit consumption takes precedence when the contract has been inferred.
parameter_returns_view :: proc(param: Param) -> bool {
    return param.ownership != .Owned && (type_text_is_string(param.ty) || type_text_is_slice(param.ty))
}

// A wrapper can return before forwarding its untouched by-value record.
// Leave consumption to the field queries, which can preserve the possible
// release without promising that it happens on every path. Restrict this
// to a resolved call whose forwarded field paths those queries can see.
record_forward_can_be_skipped :: proc(e: ^Emitter, body: []CST_Form, param: Param) -> bool {
    if e == nil || len(body) < 2 { return false }
    call := body[len(body)-1]
    if decl_head_name(call) == "" || call.items[0].local_call { return false }
    exits := false
    for form in body[:len(body)-1] {
        if record_mentions(form, param.name) { return false }
        if form_contains_explicit_return(form) { exits = true }
    }
    if !exits { return false }
    if _, record := find_struct_decl(e, param.ty); !record { return false }
    name, target, known := resolve_proc_call_decl(e, call.items[0].text)
    defer delete(name)
    if !known || target == nil || target.returns.kind != .None || len(target.body) == 0 { return false }
    // Returning a new owner or storing the record in a collection is also
    // consumption. Only refine a destructor made of direct field deletes.
    args := call.items[1:]
    params := selected_arguments(target, args, e)
    for arg, i in args {
        if !result_symbol_maps_to_name(arg, param.name) { continue }
        slot, found := call_parameter_index(params, i)
        if !found || target.params[slot].ty != param.ty || target.params[slot].ownership != .Owned { continue }
        for stmt in target.body {
            if decl_head_name(stmt) != "delete" || len(stmt.items) != 2 { return false }
            root, fields, _, direct := field_path_place_parts(stmt.items[1])
            defer delete(fields)
            if !direct || len(fields) == 0 || !result_symbol_maps_to_name(root, target.params[slot].name) { return false }
        }
        return true
    }
    return false
}

// A Data return retains its own reference. Native locals and borrowed
// parameters require separate evidence of ownership transfer.
procedure_body_consumes_parameter :: proc(
    e: ^Emitter, body: []CST_Form, param: Param, owned_result: bool,
) -> bool {
    // Returning a scalar status copies its bits. It has no destructor to transfer.
    if type_text_is_plain_value_scalar(param.ty) { return false }
    if type_text_has_data_lifecycle(e, param.ty) {
        return body_consumes_data_parameter(e, body, param.name)
    }
    // Copying a string or slice descriptor into a result does not establish
    // ownership of its backing storage. Keep looking for actual consumption
    // (delete, append or a consuming call), including through local aliases.
    // Copying an opaque handle also leaves its external owner in place.
    // Still recognize an actual delete or transfer to a consuming call.
    view := parameter_returns_view(param) || opaque_handle_value(e, param.ty)
    transfer_final := owned_result && !view && !type_text_has_managed_lifecycle(e, param.ty)
    return body_deletes_or_returns_name(e, body, param.name, transfer_final, can_transfer_return = !view) &&
           !record_forward_can_be_skipped(e, body, param)
}

procedure_ownership_contract :: proc(
    decl: ^Proc_Decl,
    e: ^Emitter = nil,
) -> Procedure_Ownership_Contract {
    contract := procedure_result_ownership_contract(decl, e)

    for param, idx in decl.params {
        if param.ownership == .Owned {
            append(&contract.consumed_parameters, idx)
            continue
        }
        if procedure_body_consumes_parameter(e, decl.body[:], param, contract.result_flow == .Owned) {
            append(&contract.consumed_parameters, idx)
        }
    }
    return contract
}

procedure_ownership_contract_delete :: proc(
    contract: ^Procedure_Ownership_Contract,
) {
    delete(contract.consumed_parameters)
    contract^ = {}
}

procedure_ownership_contract_has_facts :: proc(
    contract: ^Procedure_Ownership_Contract,
) -> bool {
    return contract.result_flow != .Unknown ||
           contract.result_uncertain ||
           len(contract.owned_result_fields) > 0 ||
           contract.result_fields_uncertain ||
           len(contract.consumed_parameters) > 0
}

procedure_ownership_contract_consumes :: proc(
    contract: ^Procedure_Ownership_Contract,
    parameter_index: int,
) -> bool {
    for consumed_index in contract.consumed_parameters {
        if consumed_index == parameter_index {
            return true
        }
    }
    return false
}

procedure_ownership_contract_consumes_name :: proc(
    contract: ^Procedure_Ownership_Contract,
    decl: ^Proc_Decl,
    parameter_name: string,
) -> bool {
    for param, parameter_index in decl.params {
        if param.name == parameter_name {
            return procedure_ownership_contract_consumes(
                contract,
                parameter_index,
            )
        }
    }
    return false
}
