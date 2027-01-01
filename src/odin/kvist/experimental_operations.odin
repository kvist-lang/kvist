package kvist

import "core:fmt"
import "core:strings"

// A signature relates the receiver, optional callback and result.
// Only native overloads and selected adapter calls survive emission.
Operation_Contract :: struct {
    user_method: bool,
    syntax: CST_Form,
    source_name: string,
    params: []Param,
    receiver_index: int,
    inputs: []string,
    output, result: string,
    named_results: []Named_Return,
    item_slot: int, // one-based (result Self) in named results, zero if absent
    associated, with_output: bool,
    members: [dynamic]Operation_Member,
    protocols: [dynamic]^Protocol_Contract,
    core_receivers: []string,
    indirect_adapters: [dynamic]Indirect_Adapter,
}

// The linked member table is shared by protocol checks and call resolution.
// Names remain fully qualified until we format a diagnostic.
Operation_Member :: struct {
    name, receiver, item: string,
    external: bool,
}

parse_operation_contract :: proc(name, source_name: string, form: CST_Form) -> (Const_Decl, Compile_Error, bool) {
    items := form.items
    if (len(items) != 4 && len(items) != 5) || !is_symbol(items[2], "->") || (len(items) == 5 && !form_is_overload_rhs(items[4])) {
        return {}, Compile_Error{message = "experimental-operation expects [parameters] -> result and an optional overload", span = form.span}, false
    }
    members: [dynamic]string
    if len(items) == 5 {
        parsed_members, err_members, ok_members := parse_overload_members(items[4])
        if !ok_members { return {}, err_members, false }
        members = parsed_members
    }
    params, err_params, ok_params := parse_param_vector(items[1])
    if !ok_params { return {}, err_params, false }
    n := len(params)
    if n > 0 && !type_text_is_proc(params[0].ty) {
        return parse_value_operation(name, source_name, form, params[:], members)
    }
    if n < 2 || !type_text_is_proc(params[0].ty) || !strings.has_prefix(params[n-1].ty, "$") {
        return {}, Compile_Error{message = "operation requires a callback first and a generic collection last", span = items[1].span}, false
    }
    for p in params {
        if p.has_default { return {}, Compile_Error{message = "operation requires fixed arity", span = items[1].span}, false }
    }
    inputs, parsed := proc_type_param_types(params[0].ty)
    output, single := proc_type_single_return_type(params[0].ty)
    if !parsed || !single || len(inputs) == 0 || !strings.has_prefix(inputs[len(inputs)-1], "$") {
        return {}, Compile_Error{message = "operation callback requires a generic item last and one result", span = items[1].span}, false
    }
    // Each $ introduces a fresh type. Other occurrences use its bare name.
    variables := make(map[string]bool)
    defer delete(variables)
    variables[params[n-1].ty] = true
    if strings.has_prefix(output, "$") {
        if output in variables { return {}, Compile_Error{message = "duplicate operation type parameter", span = items[1].span}, false }
        variables[output] = true
    }
    for input in inputs {
        if !strings.has_prefix(input, "$") { continue }
        if input in variables { return {}, Compile_Error{message = "duplicate operation type parameter", span = items[1].span}, false }
        variables[input] = true
    }
    // A callback input other than the item is either concrete (e.g. int)
    // or supplied by a value argument with the same type variable.
    for input in inputs[:len(inputs)-1] {
        if !strings.has_prefix(input, "$") { continue }
        found := false
        for p in params[1:n-1] { if p.ty == input[1:] { found = true } }
        if !found {
            return {}, Compile_Error{message = fmt.tprintf("missing operation argument for %s", input), span = items[1].span}, false
        }
    }
    contract := new(Operation_Contract)
    contract^ = {syntax = form, source_name = extension_display_name(source_name), params = params[:], receiver_index = n-1, inputs = inputs[:], output = output}
    ret := items[3]
    if vector_is_named_returns(ret) {
        return {}, Compile_Error{
            message = fmt.tprintf("%s is a callback operation and requires one result. Only value operations accept named results", contract.source_name),
            span = ret.span,
        }, false
    }
    if decl_head_name(ret) == "result" {
        contract.associated = true
        contract.with_output = strings.has_prefix(output, "$")
        if len(ret.items) != (3 if contract.with_output else 2) ||
           !is_symbol(ret.items[1], params[n-1].ty[1:]) ||
           (contract.with_output && !is_symbol(ret.items[2], output[1:])) {
            return {}, Compile_Error{message = "operation result must name the collection and any fresh callback output", span = ret.span}, false
        }
    } else {
        result, err, ok := parse_type_text(ret)
        if !ok { return {}, err, false }
        contract.result = result
    }
    return Const_Decl{name = name, is_overload = true, overload_members = members, operation = contract}, {}, true
}

// Match type variables by their positions, so an implementation may rename
// them or fix them to concrete types. Repeated uses must agree.
operation_member_error :: proc(e: ^Emitter, contract: ^Operation_Contract, impl: ^Proc_Decl, member: ^Operation_Member) -> string {
    n := len(contract.params)
    if len(contract.named_results) > 0 {
        if len(impl.params) != n { return "expected matching arity" }
        if impl.returns.kind != .Named || len(impl.returns.named) != len(contract.named_results) {
            return fmt.tprintf("operation must return %d named values", len(contract.named_results))
        }
        for field, i in contract.named_results {
            if i+1 == contract.item_slot {
                ty := impl.returns.named[i].ty
                item := resolve_callback_type_aliases(e, ty)
                if ty == "string" && i == 0 && len(contract.named_results) == 2 &&
                   contract.named_results[1].ty == "bool" && impl.returns.named[1].ty == "bool" {
                    if issue := associated_text_origin_error(e, impl); issue != "" { return issue }
                } else if strings.contains(item, "$") || !type_text_is_plain_value(e, item) {
                    return fmt.tprintf("associated result %d (%s) must be a concrete plain value, got %s",
                                       i+1, field.name, extension_display_name(ty))
                }
                member.item = item
                continue
            }
            if type_text_is_slice(field.ty) {
                if impl.returns.named[i].ty != field.ty {
                    return fmt.tprintf("%s result %d (%s) must be %s", contract.source_name, i+1, field.name, field.ty)
                }
                kind := try_storage_slot(e, impl, i, .Adapter, inputs = &impl.operation_slice_inputs)
                if kind == .Unknown {
                    return fmt.tprintf("cannot prove slice ownership for result %d (%s). Return fresh default-allocator storage or a stable view of an input on every path", i+1, field.name)
                }
                impl.operation_slice = kind
            }
            // Managed lowering recognizes the built-in spelling. A type
            // alias is not enough to prove transfer of a reference.
            if type_text_is_managed_value(e, field.ty) && impl.returns.named[i].ty != field.ty {
                return fmt.tprintf("result %d (%s) must use Data directly", i+1, field.name)
            }
            if !callback_type_texts_equivalent(e, field.ty, impl.returns.named[i].ty) {
                return fmt.tprintf("result %d (%s) must be %s, got %s", i+1, field.name,
                                   extension_display_name(field.ty), extension_display_name(impl.returns.named[i].ty))
            }
        }
    } else if len(impl.params) != n || impl.returns.kind != .Single {
        return "expected matching arity and a single result"
    }
    for p in impl.params { if p.has_default { return "expected fixed arity" } }
    if len(contract.inputs) == 0 { return value_member_error(e, contract, impl, member) }
    inputs, parsed := proc_type_param_types(impl.params[0].ty)
    defer delete(inputs)
    output, single := proc_type_single_return_type(impl.params[0].ty)
    if !parsed || !single || len(inputs) != len(contract.inputs) { return "callback signature does not match" }
    bindings := make(map[string]string)
    defer delete(bindings)
    for input, i in contract.inputs {
        if strings.has_prefix(input, "$") {
            bindings[input[1:]] = extension_type_name(inputs[i])
        } else if input != inputs[i] { return fmt.tprintf("callback input %d must be %s", i+1, input) }
    }
    receiver := impl.params[n-1].ty
    item := inputs[len(inputs)-1]
    if type_text_is_slice(receiver) {
        if !strings.has_prefix(item, "$") || receiver[2:] != extension_type_name(item) { return "callback item must match the slice element" }
    } else if strings.contains(receiver, "$") || strings.has_prefix(item, "$") {
        return "opaque collection requires a concrete receiver and item type"
    }
    if type_text_is_slice(receiver) {
        // The binder is local to the procedure. []T and []U describe
        // the same receiver family and the same item relationship.
        member.receiver, member.item = "[]", "$Item"
    } else {
        member.receiver = resolve_callback_type_aliases(e, receiver)
        member.item = resolve_callback_type_aliases(e, item)
    }
    for p, i in contract.params[1:n-1] {
        expected := bindings[p.ty] if p.ty in bindings else p.ty
        if impl.params[i+1].ty != expected { return fmt.tprintf("argument %d must be %s", i+2, expected) }
    }
    if strings.has_prefix(contract.output, "$") {
        bindings[contract.output[1:]] = extension_type_name(output)
    } else if strings.has_prefix(contract.output, "(") {
        // Named results are positional at the call site. Local result
        // names and generic binders may differ across implementations.
        expected, valid := proc_type_return_types(contract.params[0].ty)
        actual, known := proc_type_return_types(impl.params[0].ty)
        defer delete(expected)
        defer delete(actual)
        if !valid || !known || len(actual) != len(expected) {
            return fmt.tprintf("callback must return %d values", len(expected))
        }
        for ty, i in expected {
            result := bindings[ty] if ty in bindings else ty
            if !callback_type_texts_equivalent(e, result, actual[i]) {
                return fmt.tprintf("callback result %d must be %s", i+1, result)
            }
        }
    } else {
        expected := bindings[contract.output] if contract.output in bindings else contract.output
        if expected != output { return fmt.tprintf("callback must return %s", expected) }
    }
    if contract.associated {
        // A result constructor can only mention variables supplied by
        // its collection and optional callback result.
        for input in inputs[:len(inputs)-1] {
            if !strings.has_prefix(input, "$") { continue }
            probe := substitute_type_names(impl.returns.single_ty, []string{input[1:]}, []string{"_"})
            defer delete(probe)
            if probe != impl.returns.single_ty { return "result depends on an undeclared type parameter" }
        }
    } else {
        expected := bindings[contract.result] if contract.result in bindings else contract.result
        if impl.returns.single_ty != expected { return fmt.tprintf("operation must return %s", expected) }
    }
    return ""
}

link_operation_contracts :: proc(decls: []IR_Decl, protocols, result_types: []AST_Decl) -> (Compile_Error, bool) {
    features: Emitter_Features
    e := Emitter{decls = decls, features = &features}
    when STATIC_PROTOCOLS {
        // Populate the aggregate indexes before inspecting named result
        // storage, including types declared after their protocol.
        defer delete(e.structs)
        defer delete(e.unions)
        for decl in decls {
            if decl.kind == .Struct { append(&e.structs, decl.struct_decl) }
            if decl.kind == .Union { append(&e.unions, decl.union_decl) }
        }
    }
    for &decl in decls {
        if decl.kind != .Const || decl.const_decl.operation == nil { continue }
        group := &decl.const_decl
        // The source AST may be reused in another compilation with a
        // different set of visible adapters. Link only on the IR copy.
        contract := new(Operation_Contract)
        contract^ = group.operation^
        group.operation = contract
        if issue := value_operation_results_error(&e, contract); issue != "" {
            return Compile_Error{message = issue, span = contract.syntax.items[3].span,
                                 source_path = decl.source_path, source_file = decl.source_file}, false
        }
        when STANDARD_PROTOCOLS {
            if contract.user_method && contract.item_slot == 0 && !type_text_is_plain_value_scalar(contract.result) &&
               !standard_protocol_record(&e, contract.result) {
                return Compile_Error{
                    message = STANDARD_PROTOCOL_RESULT_ERROR,
                    span = contract.syntax.items[3].span, source_path = decl.source_path, source_file = decl.source_file,
                }, false
            }
        }
        receivers := make(map[string]bool)
        defer delete(receivers)
        sets := [2][]string{group.overload_members[:], group.extension_members[:]}
        for members, set_index in sets {
            for name in members {
                impl, found := find_proc_decl(&e, name)
                err := Compile_Error{span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
                if !found {
                    err.message = fmt.tprintf("unknown operation member %s", extension_display_name(name))
                    return err, false
                }
                member := Operation_Member{name = name, external = set_index == 1}
                reason := operation_member_error(&e, contract, impl, &member)
                when STANDARD_PROTOCOLS {
                    if contract.user_method && contract.item_slot == 0 && reason == "" {
                        if type_text_is_plain_value_scalar(contract.result) {
                            if !type_text_is_plain_value(&e, member.receiver) &&
                               !standard_protocol_record(&e, member.receiver, .Scalar_Input) {
                                reason = "standard Kvist requires a plain struct receiver or a record with borrowed string fields for a scalar result"
                            }
                        } else if !standard_protocol_projection(&e, impl, contract.result) {
                            reason = "return the receiver or one of its record fields directly"
                        }
                    }
                    // Indexed supplies an associated value directly, without a
                    // separate storage contract. Only external adapters need
                    // this check. Built-in array and Data handling is unchanged.
                    if member.external && contract.associated && reason == "" &&
                       !type_text_is_plain_value(&e, member.item) {
                        reason = "standard Kvist requires a concrete plain indexed item"
                    }
                }
                if reason == "" && member.receiver in receivers { reason = "overlapping operation receivers" }
                if reason != "" {
                    origin := &decls[e.proc_indices[name]]
                    err.span, err.source_path, err.source_file = origin.span, origin.source_path, origin.source_file
                    err.message = fmt.tprintf("invalid implementation %s of %s: %s", extension_display_name(name), group.operation.source_name, reason)
                    return err, false
                }
                receivers[member.receiver] = true
                append(&contract.members, member)
                if len(contract.inputs) > 0 { impl.operation_member = true }
            }
        }
    }
    if err, ok := check_protocol_sources(&e); !ok { return err, false }
    if err, ok := link_protocols(&e, protocols, result_types); !ok { return err, false }
    return link_protocol_items(&e, protocols)
}

operation_contract :: proc(e: ^Emitter, name: string) -> ^Operation_Contract {
    group, found := find_overload_decl(e, name)
    if !found { return nil }
    if _, shadowed := lookup_local_type(e, name); shadowed { return nil }
    return group.operation
}
