package kvist

import "core:fmt"
import "core:strings"

// The ordered types include the final status. Only the array is owned by
// the caller. Type text belongs to the declaration or compilation arena.
Try_Contract :: struct {
    types: [dynamic]string,
    boolean: bool,
    fixed_records: u64, // Proven result slots, independent of argument order.
}

try_error_type :: proc(e: ^Emitter, ty: string) -> bool {
    name := resolved_zero_type_text(e, ty)
    if name == "rawptr" { return true }
    if imported_interop_call_matches(e, name, "core:os", "Error") ||
       imported_interop_call_matches(e, name, "core:text/regex", "Error") { return true }

    // Nil compares equal to a zero-valued enum member. Do not turn an
    // arbitrary enum (or a struct with an Error suffix) into a status.
    if name != "Error" && !strings.has_suffix(name, "_Error") { return false }
    if _, known := find_union_decl(e, name); known { return true }
    if decl, known := find_enum_decl(e, name); known {
        for member, i in decl.variants {
            if member.has_value {
                if member.value.kind != .Number || member.value.text != "0" { continue }
            } else if i != 0 { continue }
            switch member.name {
            case "None", "OK", "Ok", "Success", "No_Error": return true
            }
        }
    }
    return false
}

// A cleanup condition alone does not prove that a result is a status.
// For example, strings.replace returns whether storage was allocated.
try_foreign_results :: proc(e: ^Emitter, call: CST_Form) -> (types: [dynamic]string) {
    head := call.items[0].text
    alias, _, qualified := imported_interop_call_parts(head)
    if !qualified { return }
    mapped := map_name(alias)
    defer delete(mapped)
    if _, local := lookup_local_type(e, mapped); local { return }
    if contract, known := ownership_imported_result_contract(e, head, 0, 2); known {
        status: string
        switch contract.path {
        case "core:os":
            switch contract.member {
            case "read_entire_file", "open", "create", "clone":
                status = fmt.aprintf("%s.Error", mapped)
            }
        case "core:text/regex":
            switch contract.member {
            case "create": status = fmt.aprintf("%s.Error", mapped)
            case "match_and_allocate_capture": status = "bool"
            }
        }
        if status != "" {
            append(&types, qualify_imported_odin_type(mapped, contract.result_type), status)
        }
        return
    }
    for member in ([]string{"write_entire_file", "close", "remove", "make_directory", "make_directory_all"}) {
        if imported_interop_call_matches(e, head, "core:os", member) {
            append(&types, fmt.aprintf("%s.Error", mapped))
            break
        }
    }
    return
}

// While lowering a constrained procedure, the receiver may still be a
// type variable. Use the enclosing declaration's item name in that scope.
// The selected adapter supplies its concrete type at specialization.
try_symbolic_item :: proc(e: ^Emitter, owner: ^Proc_Decl, op: ^Operation_Contract, receiver: CST_Form) -> string {
    if owner == nil || len(owner.protocol_items) == 0 { return "" }
    ty, known := obvious_form_type(e, receiver)
    if !known { return "" }
    for item in owner.protocol_items {
        if owner.params[item.index].ty != ty { continue }
        for protocol in op.protocols {
            if protocol.name == item.protocol { return item.name }
        }
    }
    return ""
}

try_call_result_types :: proc(e: ^Emitter, call: CST_Form, owner: ^Proc_Decl = nil, fixed_records: ^u64 = nil) -> (types: [dynamic]string) {
    if e == nil || call.kind != .List || len(call.items) == 0 || call.items[0].kind != .Symbol {
        return
    }
    head, args := call.items[0].text, call.items[1:]
    if head == "if" {
        // Infer the arity once from the first branch. Both try and
        // destructuring use the same nominal slot compatibility check.
        results, issue := binding_tuple_types(e, call, -1, owner)
        if issue.message == "" && len(results) > 1 { return results }
        delete(results)
        return
    }
    // A macro can bind its arguments once before the final call. Resolve
    // that call with the same local types it will see during emission.
    if head == "let" || form_head_is_do(call) {
        push_local_type_scope(e)
        defer pop_local_type_scope(e)
        if head == "let" {
            if len(call.items) < 3 { return }
            bindings, _, ok := parse_let_bindings(call.items[1])
            defer delete(bindings)
            if !ok { return }
            for b in bindings { bind_obvious_binding_types(e, b) }
        }
        if len(call.items) < 2 { return }
        types = try_call_result_types(e, call.items[len(call.items)-1], owner)
        if len(types) > 1 { return }
        delete(types)
        types = nil
    }
    // Preserve status-only block expressions, including transduce.
    if head == "transduce" || head == "let" || form_head_is_do(call) {
        if ty, known := obvious_form_type(e, call); known && try_error_type(e, ty) {
            append(&types, ty)
        }
        return
    }
    if ty, known := proc_value_call_type(e, call); known {
        results, ok := proc_type_return_types(ty)
        if ok { return results }
        return
    }
    name, decl, direct := resolve_proc_call_decl(e, head)
    if !direct {
        member, selected := resolve_overload_member(e, name, args)
        decision: Overload_Results
        if !selected && !call.items[0].local_call {
            decision = overload_results(e, name, args)
            member = overload_result_reader(e, decision, fixed_records)
            selected = member != nil
        }
        if !selected || member == nil {
            // A constrained procedure is lowered before it is specialized.
            // The operation fixes the tuple shape. Its selected adapter
            // supplies the lifetime proof at emission.
            when STATIC_PROTOCOLS {
                if op := operation_contract(e, name); op != nil && len(op.named_results) > 1 &&
                   len(args) == len(op.params) {
                    for field, i in op.named_results {
                        ty := field.ty
                        if i+1 == op.item_slot {
                            if item := try_symbolic_item(e, owner, op, args[op.receiver_index]); item != "" { ty = item }
                        }
                        append(&types, ty)
                    }
                    return
                }
            }
            // A shared tuple signature is sufficient for plain payloads.
            // Storage-bearing values still need a selected member to
            // establish cleanup on the implicit failure path.
            if results := decision.fields; len(results) > 1 {
                for result in results[:len(results)-1] {
                    if !type_text_is_plain_value(e, result.ty) { return }
                }
                for result in results { append(&types, result.ty) }
                return
            }
            return try_foreign_results(e, call)
        }
        decl = member
    }
    names, actual, known := proc_decl_call_type_bindings(e, decl, args)
    defer delete(names)
    defer delete(actual)
    if !known {
        when STATIC_PROTOCOLS {
            if owner != nil && len(decl.protocol_items) > 0 && len(args) == len(decl.params) &&
               len(decl.returns.named) > 1 {
                // Each associated slot belongs to the receiver that introduced
                // its variable. A different receiver may have the same protocol.
                matched := false
                for field in decl.returns.named {
                    ty := field.ty
                    for item in decl.protocol_items {
                        if item.name == "" || item.name != field.ty { continue }
                        op := operation_contract(e, item.operation)
                        if op == nil || op.item_slot == 0 { clear(&types); return }
                        ty = try_symbolic_item(e, owner, op, args[item.index])
                        if ty == "" { clear(&types); return }
                        matched = true
                        break
                    }
                    append(&types, ty)
                }
                if !matched { clear(&types) }
            }
        }
        return
    }
    returns := decl.returns
    if len(names) > 0 { returns = specialize_return_spec(e, returns, names[:], actual[:]) }
    switch returns.kind {
    case .None:
    case .Single: append(&types, returns.single_ty)
    case .Named:
        for result in returns.named { append(&types, result.ty) }
    }
    return
}

try_call_contract :: proc(
    e: ^Emitter, call: CST_Form, enclosing: Return_Spec, owner: ^Proc_Decl,
) -> (Try_Contract, Compile_Error, bool) {
    dest := ""
    switch enclosing.kind {
    case .None:
    case .Single: dest = enclosing.single_ty
    case .Named:
        if len(enclosing.named) > 0 { dest = enclosing.named[len(enclosing.named)-1].ty }
    }
    if e == nil || dest == "" {
        return {}, {message = "try requires an enclosing function returning a status", span = call.span}, false
    }
    fixed_records: u64
    types := try_call_result_types(e, call, owner, &fixed_records)
    if len(types) == 0 {
        return {}, {message = "try expects a call with a known result signature", span = call.span}, false
    }
    status := types[len(types)-1]
    boolean := resolved_zero_type_text(e, status) == "bool"
    if (boolean && len(types) == 1) || (!boolean && !try_error_type(e, status)) {
        delete(types)
        return {}, {
            message = fmt.tprintf("try expects a value and a final bool or a known error status, got %s", status),
            span = call.span,
        }, false
    }
    if !callback_type_texts_equivalent(e, status, dest) {
        delete(types)
        return {}, {
            message = fmt.tprintf("try cannot propagate %s to the enclosing function's %s result", status, dest),
            span = call.span,
        }, false
    }
    return {types = types, boolean = boolean, fixed_records = fixed_records}, {}, true
}

// An implicit failure return has nowhere to hand a partial buffer to the
// caller. Require a cleanup proof for each dynamic result before emitting
// the destructure, after lifetime inference has seen all lowered bodies.
validate_try_cleanup :: proc(e: ^Emitter, call: CST_Form) -> (Compile_Error, bool) {
    types := try_call_result_types(e, call)
    defer delete(types)
    if len(types) == 0 && len(call.items) > 0 && !call.items[0].local_call {
        // A later declaration may now contain lowered failure exits or
        // inferred owning fields that were not visible during try lowering.
        name, _, direct := resolve_proc_call_decl(e, call.items[0].text)
        if !direct && overload_results(e, name, call.items[1:]).fields != nil {
            return {message = "try cannot prove cleanup for the overloaded result on failure, bind the results explicitly and handle the status", span = call.span}, false
        }
    }
    if len(types) < 2 { return {}, true }
    decl, _ := named_result_call_decl(e, call)
    for ty, i in types[:len(types)-1] {
        if !type_text_is_dynamic_array(ty) && !type_text_is_map(ty) &&
           ty != "string" && !type_text_is_slice(ty) {
            continue
        }
        ownership, known := infer_result_lifecycle(e, call, i, len(types))
        defer result_lifecycle_delete(&ownership)
        if ty == "string" && decl != nil && ownership.kind == .Borrowed {
            origin := direct_named_result(e, decl, call.items[1:], i)
            if origin.sources != 0 {
                if arg, owned := owned_reader_argument(e, call, decl, origin.sources); owned {
                    return {message = "try cannot keep an owned reader argument alive. Bind the argument separately and keep its owner alive", span = arg}, false
                }
            }
        }
        if !known && try_storage_slot(e, decl, i) != .Borrowed {
            origin := direct_named_result(e, decl, call.items[1:], i)
            if origin.changed != "" {
                return {
                    message = fmt.tprintf("try cannot prove cleanup for result %d of %s after set! on %s, bind the results explicitly and handle the status", i+1, call.items[0].text, origin.changed),
                    span = call.span,
                }, false
            }
            return {
                message = fmt.tprintf("try cannot prove cleanup for result %d of %s on failure, bind the results explicitly and handle the status", i+1, call.items[0].text),
                span = call.span,
            }, false
        }
    }
    return {}, true
}
