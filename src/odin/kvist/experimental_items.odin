package kvist

import "core:fmt"
import "core:slice"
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
    generic: string,
    receivers: []Protocol_Item, // borrowed from the fully constrained member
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
        receiver := fn.params[derived.receivers[0].index].ty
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
                    if contract == nil { continue }
                    // Prefer an associated slot when present. Its item also
                    // constrains fallback values and a forwarded try.
                    if contract.item_slot != 0 {
                        operation, item_name = candidate, args[1][1:]
                        break
                    }
                    if item_name == "" && (len(contract.inputs) > 0 || contract.associated) {
                        operation, item_name = candidate, args[1][1:]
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
        // The common signature must constrain every position that any
        // member constrains. Find it before considering declaration order.
        fallback: ^Proc_Decl
        for member in group.overload_members {
            fn, found := find_proc_decl(e, member)
            if found && len(fn.protocol_items) > 0 &&
               (fallback == nil || len(fn.protocol_items) > len(fallback.protocol_items)) {
                fallback = fn
            }
        }
        if fallback == nil { continue }
        when STANDARD_PROTOCOLS {
            for item in fallback.protocol_items {
                if op := operation_contract(e, item.operation); op != nil && op.user_method {
                    return Compile_Error{message = "standard Kvist does not support overloaded protocol constraints",
                                         span = decl.span, source_path = decl.source_path, source_file = decl.source_file}, false
                }
            }
        }
        if reason := link_derived_overload(e, group, fallback); reason != "" {
            return Compile_Error{message = reason, span = decl.span, source_path = decl.source_path,
                                 source_file = decl.source_file}, false
        }
    }
    return {}, true
}

protocol_receiver_at :: proc(fn: ^Proc_Decl, index: int) -> ^Protocol_Item {
    for &item in fn.protocol_items {
        if item.index == index { return &item }
    }
    return nil
}

Receiver_Rank :: enum { Protocol, Fixed_Array, Exact }

// Compare patterns without the spelling of the receiver, item or length
// variable. A fixed array may vary in length only.
receiver_pattern :: proc(fn: ^Proc_Decl, index: int) -> (Receiver_Rank, string) {
    if item := protocol_receiver_at(fn, index); item != nil { return .Protocol, item.protocol }
    ty := fn.params[index].ty
    if elem, fixed := derived_array_element(ty); fixed { return .Fixed_Array, elem }
    return .Exact, ty
}

same_receiver_patterns :: proc(e: ^Emitter, slots: []Protocol_Item, a, b: ^Proc_Decl) -> bool {
    for slot in slots {
        rank_a, ty_a := receiver_pattern(a, slot.index)
        rank_b, ty_b := receiver_pattern(b, slot.index)
        if rank_a != rank_b || !callback_type_texts_equivalent(e, ty_a, ty_b) { return false }
    }
    return true
}

// Dependent patterns (such as [xs: (Indexed $A), ys: A]) would need
// equality constraints in the ordering. Only independent inputs take part.
independent_receiver_patterns :: proc(fn: ^Proc_Decl, slots: []Protocol_Item) -> bool {
    vars := proc_decl_generic_candidates(fn)
    defer delete(vars)
    lengths: [dynamic]string
    defer delete(lengths)
    for slot in slots {
        rank, ty := receiver_pattern(fn, slot.index)
        if rank == .Protocol { continue }
        for name in vars {
            if !strings.contains(ty, name) { continue }
            probe := substitute_type_names(ty, []string{name}, []string{"?"})
            defer delete(probe)
            if probe != ty { return false }
        }
        if rank == .Fixed_Array {
            pattern := fn.params[slot.index].ty
            length := pattern[2:strings.index_byte(pattern, ']')]
            if contains_text(lengths[:], length) { return false }
            append(&lengths, length)
        }
    }
    return true
}

link_derived_overload :: proc(e: ^Emitter, group: ^Const_Decl, fallback: ^Proc_Decl) -> string {
    slots := fallback.protocol_items
    invalid := "a protocol overload requires one protocol receiver and concrete receivers of equal arity"
    if len(slots) > 1 {
        when !EXPERIMENTAL_EXTENSIONS { return invalid }
        invalid = "a protocol overload requires a common protocol signature and alternatives of equal arity"
    }
    if len(group.overload_members) < 2 || group.operation != nil { return invalid }
    members: [dynamic]^Proc_Decl
    defer delete(members)
    for name in group.overload_members {
        fn, known := find_proc_decl(e, name)
        if !known || len(fn.params) != len(fallback.params) { return invalid }
        if len(slots) == 1 && fn != fallback && len(fn.protocol_items) != 0 { return invalid }
        for item in fn.protocol_items {
            base := protocol_receiver_at(fallback, item.index)
            if base == nil || base.protocol != item.protocol { return invalid }
        }
        for slot in slots {
            rank, ty := receiver_pattern(fn, slot.index)
            if rank == .Exact && strings.contains(ty, "$") { return invalid }
        }
        if len(slots) > 1 && !independent_receiver_patterns(fn, slots) {
            return "protocol overloads require independent receiver patterns"
        }
        for other in members {
            if same_receiver_patterns(e, slots, fn, other) {
                if len(slots) == 1 {
                    return fmt.tprintf("duplicate receiver %s in protocol overload %s",
                                       fn.params[slots[0].index].ty, extension_display_name(group.name))
                }
                return fmt.tprintf("duplicate receiver patterns in protocol overload %s", extension_display_name(group.name))
            }
        }
        append(&members, fn)
    }
    group.derived_overload = new(Derived_Overload)
    group.derived_overload^ = {fallback.name, slots}
    return ""
}

// The best rank at every position must occur together in one applicable
// member. A candidate with a better left and a worse right is incomparable,
// regardless of the order of arguments or of overload declarations.
multi_receiver_member :: proc(
    e: ^Emitter, group: ^Const_Decl, args: []CST_Form, span: Span = {},
) -> (^Proc_Decl, Compile_Error) {
    derived := group.derived_overload
    slots := derived.receivers
    fallback, found := find_proc_decl(e, derived.generic)
    if !found { return nil, {} }
    name := extension_display_name(group.name)
    if len(args) != len(fallback.params) || first_keyword_arg_tail_start(args) >= 0 {
        return nil, {message = fmt.tprintf("%s expects %d positional arguments", name, len(fallback.params)), span = span}
    }
    types := make([]string, len(slots))
    defer delete(types)
    for slot, i in slots {
        arg := args[slot.index]
        ty, known := obvious_form_type(e, arg)
        if !known || strings.contains(ty, "$") {
            return nil, {message = fmt.tprintf("cannot infer receiver %d for %s", slot.index+1, name), span = arg.span}
        }
        types[i] = ty
    }
    best := make([]Receiver_Rank, len(slots))
    defer delete(best)
    matches: [dynamic]^Proc_Decl
    defer delete(matches)
    candidates: for member in group.overload_members {
        fn, known := find_proc_decl(e, member)
        if !known { continue }
        for slot, i in slots {
            rank, pattern := receiver_pattern(fn, slot.index)
            actual := types[i]
            switch rank {
            case .Protocol:
                if _, valid := protocol_item_type(e, protocol_receiver_at(fn, slot.index), actual); !valid { continue candidates }
            case .Fixed_Array:
                if !type_text_is_fixed_array(actual) { continue candidates }
                elem, ok := collection_element_type(actual)
                if !ok || !callback_type_texts_equivalent(e, pattern, elem) { continue candidates }
            case .Exact:
                if !callback_type_texts_equivalent(e, pattern, actual) { continue candidates }
            }
        }
        append(&matches, fn)
        for slot, i in slots {
            rank, _ := receiver_pattern(fn, slot.index)
            best[i] = max(best[i], rank)
        }
    }
    // Let prepare_mapping_call give its receiver-specific adoption diagnostic.
    if len(matches) == 0 { return fallback, {} }
    winners: for fn in matches {
        for slot, i in slots {
            rank, _ := receiver_pattern(fn, slot.index)
            if rank != best[i] { continue winners }
        }
        return fn, {}
    }
    names: [dynamic]string
    defer delete(names)
    for fn in matches {
        if fn != fallback { append(&names, extension_display_name(fn.name)) }
    }
    slice.sort(names[:])
    return nil, {message = fmt.tprintf("ambiguous protocol overload %s: no most-specific match among %s",
                  name, strings.join(names[:], ", ", context.temp_allocator)), span = span}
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

// Resolve a producer before an overload that needs its result as an input.
// Each slot is visited once. If none is ready, keep the ordinary inference
// path for explicit signatures and diagnostics.
next_protocol_callback :: proc(
    params: []Param, provided: []bool, candidates, names: []string,
) -> int {
    first := -1
    callbacks: for p, i in params {
        if !provided[i] || !type_text_is_proc(p.ty) { continue }
        if first < 0 { first = i }
        if len(candidates) == len(names) { return i }
        inputs, _ := proc_type_param_types(p.ty)
        defer delete_string_slice(&inputs)
        for input in inputs {
            if generic_param_in_slice(candidates, input) && !generic_param_in_slice(names, input) {
                continue callbacks
            }
        }
        return i
    }
    return first
}

// Keep the original item names for protocol diagnostics. Later callbacks
// may instead consume a type inferred from another callback.
protocol_item_callback :: proc(
    e: ^Emitter, callee: ^Proc_Decl, names, types: []string,
    index: int, arg: CST_Form, validate_result := false, unbound: []string = nil,
) -> (Mapping_Callback, Compile_Error) {
    ty := callee.params[index].ty
    params, valid := proc_type_param_types(ty)
    defer delete_string_slice(&params)
    if !valid || len(params) == 0 { return {}, {} }
    output, single := proc_type_single_return_type(ty)
    if !single { return {}, {} }
    protocol := ""
    bound := false
    inputs := make([]string, len(params))
    defer delete(inputs)
    for param, slot in params {
        inputs[slot] = param
        if strings.contains(param, "$") { return {}, {} }
        for item in callee.protocol_items {
            if item.name != param { continue }
            if !generic_param_in_slice(names, param) { return {}, {} }
            if protocol == "" { protocol = item.protocol }
        }
        for name, i in names {
            if param == name {
                inputs[slot] = types[i]
                bound = true
                break
            }
        }
    }
    if !bound { return {}, {} }
    if protocol == "" {
        // A bound receiver or key is not an item callback. Keep ordinary
        // operation parameters on their own dispatch and diagnostic path.
        for fact in collection_contracts(e, callee, include_intermediate = true) {
            if fact.callback == index { protocol = callee.name; break }
        }
        if protocol == "" { return {}, {} }
    }
    // A bare U can occur before its $U declaration. Infer it from the
    // selected member, then check the complete signature during validation.
    result: string
    if !generic_param_in_slice(unbound, output) {
        result = substitute_type_names(output, names, types)
    }
    defer delete(result)
    return resolve_mapping_callback(e, arg, protocol, inputs, result, validate_result)
}
