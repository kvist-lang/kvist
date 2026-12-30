package kvist

import "core:fmt"
import "core:strings"

// Without a callback there is no implicit last collection argument.
// $Self selects the receiver. Later uses of Self refer to that same type.
// (result Self) denotes its associated item.
parse_value_operation :: proc(
    name, source_name: string, form: CST_Form, params: []Param, members: [dynamic]string,
) -> (Const_Decl, Compile_Error, bool) {
    index := -1
    for p, i in params {
        if p.has_default {
            return {}, Compile_Error{message = "operation requires fixed arity", span = form.items[1].span}, false
        }
        if p.ty == "$Self" && index < 0 {
            index = i
        } else if STATIC_PROTOCOLS && p.ty == "Self" {
            if index < 0 {
                return {}, Compile_Error{message = "introduce $Self before using Self", span = form.items[1].span}, false
            }
        } else if strings.contains(p.ty, "$") || type_text_is_proc(p.ty) || p.ty == "Self" {
            return {}, Compile_Error{message = "value operation requires one $Self and concrete value arguments", span = form.items[1].span}, false
        }
    }
    if index < 0 {
        return {}, Compile_Error{message = "value operation requires one $Self receiver", span = form.items[1].span}, false
    }
    contract := new(Operation_Contract)
    contract^ = {syntax = form, source_name = extension_display_name(source_name), params = params, receiver_index = index}
    ret := form.items[3]
    if vector_is_named_returns(ret) {
        fields, err, ok := parse_named_returns(ret)
        if !ok {
            err.message = fmt.tprintf("invalid named results of %s: %s", contract.source_name, err.message)
            return {}, err, false
        }
        for field, i in fields {
            if strings.has_prefix(field.ty, "result(") {
                if field.ty != "result(Self)" || len(fields) < 2 {
                    return {}, Compile_Error{message = "associated result requires (result Self) in a tuple", span = ret.span}, false
                }
                if contract.item_slot != 0 {
                    return {}, Compile_Error{message = "only one named result can supply the associated item", span = ret.span}, false
                }
                contract.item_slot = i+1
            }
            for prior in fields[:i] {
                if prior.name == field.name {
                    return {}, Compile_Error{message = fmt.tprintf("duplicate result name %s in %s", field.name, contract.source_name), span = ret.span}, false
                }
            }
        }
        when STANDARD_PROTOCOLS {
            if len(fields) != 2 || contract.item_slot != 1 || fields[1].ty != "bool" {
                return {}, Compile_Error{
                    message = STANDARD_PROTOCOL_RESULT_ERROR,
                    span = ret.span,
                }, false
            }
        }
        contract.named_results = fields[:]
    } else if ret.kind == .Vector && (len(ret.items) == 0 || !is_symbol(ret.items[0], "slice")) {
        return {}, Compile_Error{message = fmt.tprintf("%s expects a concrete type or named results such as [n: int ok: bool]", contract.source_name), span = ret.span}, false
    } else if decl_head_name(ret) == "result" {
        if len(ret.items) != 2 || !is_symbol(ret.items[1], "Self") {
            return {}, Compile_Error{message = "value operation associated result must be (result Self)", span = ret.span}, false
        }
        contract.associated = true
    } else {
        result, err, ok := parse_type_text(ret)
        if !ok { return {}, err, false }
        if strings.contains(result, "$") || result == "Self" {
            return {}, Compile_Error{message = "expected a concrete result or (result Self)", span = ret.span}, false
        }
        contract.result = result
    }
    return Const_Decl{name = name, is_overload = true, overload_members = members, operation = contract}, {}, true
}

// Check the contract even when there are no visible implementations.
// Each Data slot in a tuple transfers a reference, including on failure.
// A one-slot vector instead uses the scalar binding path, which lacks
// that contract. Native views and fresh slices need distinct proofs.
value_operation_results_error :: proc(e: ^Emitter, op: ^Operation_Contract) -> string {
    // A single native slot avoids assuming independence of two views
    // into the same allocation. Each Data slot already owns its reference.
    has_slice := false
    for field, i in op.named_results {
        if i+1 == op.item_slot { continue } // Check the concrete slot on each adapter.
        if type_text_is_slice(field.ty) {
            if has_slice { return fmt.tprintf("%s supports only one native slice result", op.source_name) }
            has_slice = true
            elem, ok := collection_element_type(field.ty)
            if !ok || len(op.named_results) < 2 || !type_text_is_plain_value(e, elem) ||
               strings.contains(elem, "$") || elem == "Self" || field.ownership != .Default {
                return fmt.tprintf("%s result %d (%s) requires a slice of concrete plain elements in a tuple", op.source_name, i+1, field.name)
            }
            continue
        }
        ty := resolve_callback_type_aliases(e, field.ty)
        defer delete(ty)
        if !strings.contains(ty, "$") && ty != "Self" {
            if type_text_is_plain_value(e, ty) { continue }
            if type_text_is_managed_value(e, field.ty) {
                if len(op.named_results) > 1 { continue }
                return fmt.tprintf("%s result 1 (%s) cannot be a lone named Data result. Return Data directly or add a status result",
                                   op.source_name, field.name)
            }
            // Imported type lookup normally also accepts pointers to enums.
            if !strings.has_prefix(ty, "^") && imported_odin_enum_type_exists(e, ty) { continue }
        }
        return fmt.tprintf("%s result %d (%s) must be a concrete plain value or a Data slot in a tuple, got %s",
                            op.source_name, i+1, field.name, extension_display_name(field.ty))
    }
    return ""
}

value_member_error :: proc(e: ^Emitter, op: ^Operation_Contract, impl: ^Proc_Decl, member: ^Operation_Member) -> string {
    receiver := impl.params[op.receiver_index].ty
    for p, i in op.params {
        if i == op.receiver_index { continue }
        expected := p.ty
        if expected == "Self" {
            expected, _ = strings.replace_all(receiver, "$", "", context.temp_allocator)
        }
        if !callback_type_texts_equivalent(e, expected, impl.params[i].ty) {
            return fmt.tprintf("argument %d must be %s", i+1, extension_display_name(expected))
        }
    }
    result := impl.returns.single_ty
    if type_text_is_slice(receiver) || type_text_is_fixed_array(receiver) {
        if op.item_slot != 0 { return "named associated results require a concrete receiver" }
        element, ok := collection_element_type(receiver)
        if !ok || !strings.has_prefix(element, "$") { return "array receiver requires a generic element type" }
        member.receiver = "[]"
        if type_text_is_fixed_array(receiver) {
            if !strings.has_prefix(receiver, "[$") { return "fixed array receiver requires a generic length" }
            member.receiver = "[$N]"
        }
        if op.associated {
            if result != element[1:] { return "associated result must match the array element" }
            member.item = "$Item"
        }
    } else {
        if strings.contains(receiver, "$") { return "expected a concrete receiver or a generic slice" }
        member.receiver = resolve_callback_type_aliases(e, receiver)
        if op.associated {
            if strings.contains(result, "$") { return "associated result must be concrete for a named receiver" }
            member.item = resolve_callback_type_aliases(e, result)
        }
    }
    if !op.associated && len(op.named_results) == 0 && !callback_type_texts_equivalent(e, result, op.result) {
        return fmt.tprintf("operation must return %s", op.result)
    }
    return ""
}

// A repeated type is a constraint on the caller, never a second dispatch
// slot. Check it both on an operation and on its constrained wrappers.
repeated_receiver_error :: proc(
    e: ^Emitter, form: CST_Form, params: []Param, receiver: int,
) -> Compile_Error {
    when !STATIC_PROTOCOLS { return {} }
    args := form.items[1:]
    variable := extension_type_name(params[receiver].ty)
    for p, i in params {
        if p.ty != variable { continue }
        expected, known := obvious_form_type(e, args[receiver])
        if !known { return {} }
        actual, inferred := obvious_form_type(e, args[i])
        if inferred && !callback_type_texts_equivalent(e, expected, actual) {
            return {message = fmt.tprintf("%s argument %d must match argument %d, expected %s, got %s",
                extension_display_name(form.items[0].text), i+1, receiver+1,
                extension_display_name(expected), extension_display_name(actual)),
                span = args[i].span}
        }
    }
    return {}
}
