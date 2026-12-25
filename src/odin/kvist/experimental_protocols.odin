package kvist

import "core:fmt"
import "core:strings"

// A protocol groups existing operations. Every visible receiver of any
// member must support the whole group with a single associated item type.
Protocol_Contract :: struct {
    name: string,
    syntax: CST_Form,
}

link_protocols :: proc(e: ^Emitter, definitions, result_types: []AST_Decl) -> (Compile_Error, bool) {
    if len(definitions) == 0 { return {}, true }
    ensure_emitter_indexes(e)
    names := make(map[string]bool)
    defer delete(names)
    for decl in result_types { names[decl.const_decl.name] = true }
    for decl in definitions {
        alias := decl.const_decl
        form := alias.value
        err := Compile_Error{span = form.span, source_path = decl.source_path, source_file = decl.source_file}
        if alias.has_ty || len(form.items) < 2 {
            err.message = "experimental-protocol expects one or more operations in an untyped def"
            return err, false
        }
        if alias.name in names || alias.name in e.decl_indices {
            err.message = fmt.tprintf("duplicate protocol name %s", extension_display_name(alias.name))
            return err, false
        }
        names[alias.name] = true
        protocol := new(Protocol_Contract)
        protocol.name, protocol.syntax = alias.name, form
        operations: [dynamic]^Operation_Contract
        defer delete(operations)
        for item in form.items[1:] {
            err.span = item.span
            if item.kind != .Symbol {
                err.message = "expected an operation name in experimental-protocol"
                return err, false
            }
            op := operation_contract(e, map_name(item.text))
            if op == nil {
                err.message = fmt.tprintf("protocol %s requires a declared operation, got %s",
                                          extension_display_name(alias.name), extension_display_name(item.text))
                return err, false
            }
            for previous in operations {
                if op == previous {
                    err.message = fmt.tprintf("duplicate operation %s in protocol %s", op.source_name, extension_display_name(alias.name))
                    return err, false
                }
            }
            append(&operations, op)
            append(&op.protocols, protocol)
        }
        if failure, ok := check_protocol_receivers(e, protocol.name, operations[:]); !ok { return failure, false }
    }
    return {}, true
}

Protocol_Receiver :: struct {
    member: Operation_Member,
    operation: string,
    provided: []bool,
}

protocol_member_error :: proc(e: ^Emitter, member: Operation_Member, message: string) -> Compile_Error {
    origin := &e.decls[e.proc_indices[member.name]]
    return {message = message, source_path = origin.source_path, source_file = origin.source_file, span = origin.span}
}

check_protocol_receivers :: proc(e: ^Emitter, protocol_name: string, operations: []^Operation_Contract) -> (Compile_Error, bool) {
    // Keep declaration order for diagnostics. A receiver may first appear
    // in the last operation, so collect the union before checking gaps.
    receivers: [dynamic]Protocol_Receiver
    indices := make(map[string]int)
    defer {
        for row in receivers { delete(row.provided) }
        delete(receivers)
        delete(indices)
    }
    name := extension_display_name(protocol_name)
    for op, i in operations {
        for member in op.members {
            idx, known := indices[member.receiver]
            if !known {
                idx = len(receivers)
                indices[member.receiver] = idx
                append(&receivers, Protocol_Receiver{member, op.source_name, make([]bool, len(operations))})
            }
            row := &receivers[idx]
            if row.member.item != member.item {
                expected, actual := extension_display_name(row.member.item), extension_display_name(member.item)
                if expected == actual { expected, actual = row.member.item, member.item }
                return protocol_member_error(e, member, fmt.tprintf(
                    "protocol %s for %s has inconsistent item types: %s uses %s, %s uses %s",
                    name, extension_display_name(member.receiver), row.operation, expected, op.source_name, actual,
                )), false
            }
            row.provided[i] = true
        }
    }
    for row in receivers {
        missing: [dynamic]string
        defer delete(missing)
        for provided, i in row.provided {
            if !provided { append(&missing, operations[i].source_name) }
        }
        if len(missing) != 0 {
            absent := strings.join(missing[:], ", ")
            defer delete(absent)
            return protocol_member_error(e, row.member, fmt.tprintf(
                "incomplete protocol %s for %s: missing %s",
                name, extension_display_name(row.member.receiver), absent,
            )), false
        }
    }
    return {}, true
}
