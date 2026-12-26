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
        items: [dynamic]Protocol_Item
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
            if (len(args) != 1 && len(args) != 2) || !protocol_item_variable(args[0]) {
                err.message = "expected a protocol parameter with ($C) or ($C $T)"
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
                if other.ty == "typeid" && strings.has_prefix(other.name, "$") {
                    append(&vars, other.name[1:])
                }
                for name in vars {
                    if name != args[0][1:] && name != item_name { continue }
                    err.message = fmt.tprintf("protocol variable $%s must be introduced once, use a distinct variable for each protocol parameter and bare names elsewhere", name)
                    return err, false
                }
            }
            // IR and cached AST initially share the parameter array. Copy
            // it once, before lowering any protocol to its receiver type.
            if len(items) == 0 {
                params: [dynamic]Param
                append(&params, ..fn.params[:])
                fn.params = params
            }
            append(&items, Protocol_Item{
                index = i, name = item_name, operation = operation,
                protocol = protocol.name, explicit = start == 2, receivers = protocol.protocol_receivers[:],
            })
            fn.params[i].ty = args[0]
            require_mapping(fn, []string{args[0][1:]}, operation, args[0], {})
        }
        fn.protocol_items = items[:]
    }
    for &decl in e.decls {
        if decl.kind != .Const || !decl.const_decl.is_overload { continue }
        group := &decl.const_decl
        for member, i in group.overload_members {
            fn, found := find_proc_decl(e, member)
            if !found || len(fn.protocol_items) == 0 { continue }
            err := Compile_Error{message = "a protocol overload requires one protocol receiver and concrete receivers of equal arity",
                                 span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
            if len(group.overload_members) < 2 || group.operation != nil { return err, false }
            // Derived overloads choose a single argument for precedence.
            // Do not silently pick one of several constrained receivers.
            if len(fn.protocol_items) != 1 { return err, false }
            idx := fn.protocol_items[0].index
            receivers, arrays: [dynamic]string
            defer delete(receivers)
            defer delete(arrays)
            for candidate, j in group.overload_members {
                if j == i { continue }
                other, known := find_proc_decl(e, candidate)
                if !known || len(other.params) != len(fn.params) || len(other.protocol_items) != 0 { return err, false }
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

// Call inference has all generic bindings. Argument emission only needs
// the associated items. Match the same item variables in both paths.
protocol_callback_type :: proc(items: []Protocol_Item, names, types: []string, ty: string) -> (string, string) {
    for item in items {
        if item.name == "" || item.name != ty { continue }
        for name, i in names {
            if name == ty { return types[i], item.protocol }
        }
        return "", item.protocol
    }
    return ty, ""
}

// An overload can depend on several items, in any argument order.
// Resolve it only after the receiver arguments have bound all those types.
protocol_item_callback :: proc(
    e: ^Emitter, items: []Protocol_Item, names, types: []string,
    ty: string, arg: CST_Form, validate: bool,
) -> (Mapping_Callback, Compile_Error) {
    params, valid := proc_type_param_types(ty)
    defer delete(params)
    if !valid || len(params) == 0 { return {}, {} }
    output, single := proc_type_single_return_type(ty)
    if !single { return {}, {} }
    protocol := ""
    for &param in params {
        if strings.contains(param, "$") { return {}, {} }
        actual, source := protocol_callback_type(items, names, types, param)
        if actual == "" { return {}, {} }
        if protocol == "" { protocol = source }
        param = actual
    }
    if protocol == "" { return {}, {} }
    result, _ := protocol_callback_type(items, names, types, output)
    if result == "" { return {}, {} }
    return resolve_mapping_callback(e, arg, protocol, params[:], result, validate)
}
