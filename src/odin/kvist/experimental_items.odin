package kvist

import "core:fmt"
import "core:strings"

// (Protocol $C) binds the receiver. The optional second variable binds
// the item supplied by a callback or an associated value result.
Protocol_Item :: struct {
    index: int,
    name, operation, protocol: string,
    explicit: bool,
    receivers: []string,
}

// Concrete receivers can provide their own representations of the result.
// Only overloads containing an explicit protocol parameter use this rule.
Derived_Overload :: struct {
    index: int,
    generic: string,
}

// Only the length can vary in a fixed-array receiver. An element
// variable would overlap the generic protocol implementation.
derived_array_element :: proc(ty: string) -> (string, bool) {
    if !strings.has_prefix(ty, "[$") { return "", false }
    close := strings.index_byte(ty, ']')
    if close < 3 || !protocol_item_variable(ty[1:close]) { return "", false }
    elem := ty[close+1:]
    return elem, elem != "" && !strings.contains(elem, "$")
}

derived_overload_member :: proc(e: ^Emitter, group: ^Const_Decl, ty: string) -> ^Proc_Decl {
    derived := group.derived_overload
    array: ^Proc_Decl
    for name in group.overload_members {
        if name == derived.generic { continue }
        fn, known := find_proc_decl(e, name)
        if !known { continue }
        receiver := fn.params[derived.index].ty
        if callback_type_texts_equivalent(e, receiver, ty) { return fn }
        if elem, fixed := derived_array_element(receiver); fixed && type_text_is_fixed_array(ty) {
            if actual, ok := collection_element_type(ty); ok && callback_type_texts_equivalent(e, elem, actual) { array = fn }
        }
    }
    return array
}

protocol_item_variable :: proc(arg: string) -> bool {
    if len(arg) < 2 || arg[0] != '$' || (arg[1] >= '0' && arg[1] <= '9') { return false }
    variables := generic_type_params_in_text(arg)
    defer delete(variables)
    return len(variables) == 1 && variables[0] == arg[1:]
}

link_protocol_items :: proc(e: ^Emitter, protocols: []AST_Decl) -> (Compile_Error, bool) {
    if len(protocols) == 0 { return {}, true }
    definitions := make(map[string]^Const_Decl)
    defer delete(definitions)
    for &decl in protocols { definitions[decl.const_decl.name] = &decl.const_decl }
    for &decl in e.decls {
        if decl.kind != .Proc { continue }
        fn := &decl.proc_decl
        for param, i in fn.params {
            open := strings.index(param.ty, "(")
            if open < 1 || !strings.has_suffix(param.ty, ")") { continue }
            protocol := definitions[param.ty[:open]]
            if protocol == nil { continue }
            err := Compile_Error{span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
            args := split_top_level_commas(param.ty[open+1:len(param.ty)-1])
            defer delete(args)
            form := protocol.value
            start := protocol_member_start(form)
            if fn.protocol_item != nil || (len(args) != 1 && len(args) != 2) || !protocol_item_variable(args[0]) {
                err.message = "expected one protocol parameter with ($C) or ($C $T)"
                return err, false
            }
            operation := map_name(form.items[start].text)
            item_name := ""
            if len(args) == 2 {
                if !protocol_item_variable(args[1]) || args[0] == args[1] {
                    err.message = "expected distinct receiver and item variables ($C $T)"
                    return err, false
                }
                // link_protocols already checked that every member agrees
                // on the item type and that adoption covers the whole group.
                for member in form.items[start:] {
                    candidate := map_name(member.text)
                    contract := operation_contract(e, candidate)
                    if contract != nil && (len(contract.inputs) > 0 || contract.associated) {
                        operation, item_name = candidate, args[1][1:]
                        break
                    }
                }
                if item_name == "" {
                    err.message = fmt.tprintf("protocol %s has no item type, use ($C)", extension_display_name(protocol.name))
                    return err, false
                }
            }
            for other, idx in fn.params {
                if idx == i { continue }
                vars := generic_type_params_in_text(other.ty)
                defer delete(vars)
                if contains_text(vars[:], args[0][1:]) || (item_name != "" && contains_text(vars[:], item_name)) {
                    err.message = "protocol variables must be introduced once, use their bare names in other parameters"
                    return err, false
                }
            }
            item := new(Protocol_Item)
            item^ = {index = i, name = item_name, operation = operation,
                     protocol = protocol.name, explicit = start == 2, receivers = protocol.protocol_receivers[:]}
            fn.protocol_item = item
            // IR and cached AST initially share the parameter array.
            params: [dynamic]Param
            append(&params, ..fn.params[:])
            params[i].ty = args[0]
            fn.params = params
            require_mapping(fn, []string{args[0][1:]}, item.operation, args[0], {})
        }
    }
    for &decl in e.decls {
        if decl.kind != .Const || !decl.const_decl.is_overload { continue }
        group := &decl.const_decl
        for member, i in group.overload_members {
            fn, found := find_proc_decl(e, member)
            if !found || fn.protocol_item == nil { continue }
            err := Compile_Error{message = "a protocol overload requires one protocol receiver and concrete receivers of equal arity",
                                 span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
            if len(group.overload_members) < 2 || group.operation != nil { return err, false }
            idx := fn.protocol_item.index
            receivers, arrays: [dynamic]string
            defer delete(receivers)
            defer delete(arrays)
            for candidate, j in group.overload_members {
                if j == i { continue }
                other, known := find_proc_decl(e, candidate)
                if !known || len(other.params) != len(fn.params) || other.protocol_item != nil { return err, false }
                ty := other.params[idx].ty
                compared := &receivers
                if elem, array := derived_array_element(ty); array {
                    // Ignore the length variable's spelling when checking
                    // two fixed-array receivers for the same element type.
                    ty, compared = elem, &arrays
                } else if strings.contains(ty, "$") { return err, false }
                for receiver in compared^ {
                    if callback_type_texts_equivalent(e, ty, receiver) {
                        err.message = fmt.tprintf("duplicate receiver %s in protocol overload %s", other.params[idx].ty, extension_display_name(group.name))
                        return err, false
                    }
                }
                append(compared, ty)
            }
            group.derived_overload = new(Derived_Overload)
            group.derived_overload^ = {idx, fn.name}
            break
        }
    }
    return {}, true
}

protocol_item_type :: proc(e: ^Emitter, item: ^Protocol_Item, ty: string) -> (string, bool) {
    group, found := find_overload_decl(e, item.operation)
    if !found { return "", false }
    member := operation_binding_for_type(e, group, ty)
    if member == nil || (item.explicit && member.external && !contains_text(item.receivers, member.receiver)) { return "", false }
    if item.name == "" { return "", true }
    if member.receiver == "[]" || member.receiver == "[$N]" { return collection_element_type(ty) }
    return member.item, member.item != ""
}

// Unlike a callback forwarded directly to an operation, a predicate or
// key function can be called from inside an entirely different reducer.
protocol_item_callback :: proc(e: ^Emitter, item: ^Protocol_Item, elem, ty: string, arg: CST_Form, validate: bool) -> (Mapping_Callback, Compile_Error) {
    if item.name == "" { return {}, {} }
    params, valid := proc_type_param_types(ty)
    defer delete(params)
    if !valid || len(params) == 0 || params[len(params)-1] != item.name { return {}, {} }
    // Earlier arguments such as the index in (int, T) have fixed types.
    // Leave signatures with further unbound variables to normal inference.
    for param in params[:len(params)-1] {
        if param == item.name || strings.contains(param, "$") { return {}, {} }
    }
    params[len(params)-1] = elem
    output, single := proc_type_single_return_type(ty)
    if !single { return {}, {} }
    if output == item.name { output = elem }
    return resolve_mapping_callback(e, arg, item.protocol, params[:], output, validate)
}
