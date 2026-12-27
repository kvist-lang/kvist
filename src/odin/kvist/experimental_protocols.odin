package kvist

import "core:fmt"
import "core:strings"

// Implicit groups check every visible receiver. Explicit groups check
// the receivers named in an adapter and the built-in implementations.
Protocol_Contract :: struct {
    name: string,
    syntax: CST_Form,
}

// Protocols can also appear as type constructors and declaration arguments.
// Record these names even if a transitive import loaded the package first.
collect_referred_protocols :: proc(aliases: []Alias_Prefix, packages: []Loaded_Source_Package) {
    for &alias in aliases {
        if !alias.allow_unqualified_exports { continue }
        for pkg in packages {
            if pkg.prefix != alias.prefix { continue }
            for name in pkg.protocols {
                if contains_text(alias.refer_names[:], name) && contains_text(alias.exports[:], name) {
                    append(&alias.referred_protocols, strings.clone(name))
                }
            }
        }
    }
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
        start := protocol_member_start(form)
        if alias.has_ty || len(form.items) <= start {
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
        for item in form.items[start:] {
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
        if failure, ok := check_protocol_receivers(e, alias, operations[:]); !ok { return failure, false }
        // Only explicit adoption of the installed protocols supplies
        // core's fallbacks. A different protocol may share the operation.
        if len(alias.protocol_receivers) == 0 || len(operations) != 1 { continue }
        name := extension_display_name(alias.name)
        op := operations[0].source_name
        if (name == "Counted" && op == "count") || (name == "Reducible" && op == "reduce-step") {
            shipped, installed := resolve_kvist_source_package_from_installed(decl.source_path, "coll")
            defer delete(shipped)
            dir, _, known := source_package_dir(decl.source_path)
            defer delete(dir)
            if installed && known && paths_refer_to_same_file(dir, shipped) {
                operations[0].core_receivers = alias.protocol_receivers[:]
            }
        }
    }
    return {}, true
}

Protocol_Receiver :: struct {
    member: Operation_Member,
    item, operation: string,
    provided: []bool,
}

protocol_member_error :: proc(e: ^Emitter, member: Operation_Member, message: string) -> Compile_Error {
    origin := &e.decls[e.proc_indices[member.name]]
    return {message = message, source_path = origin.source_path, source_file = origin.source_file, span = origin.span}
}

check_protocol_receivers :: proc(e: ^Emitter, protocol: Const_Decl, operations: []^Operation_Contract) -> (Compile_Error, bool) {
    // Keep declaration order for diagnostics. A receiver may first appear
    // in the last operation, so collect the union before checking gaps.
    receivers: [dynamic]Protocol_Receiver
    indices := make(map[string]int)
    defer {
        for row in receivers { delete(row.provided) }
        delete(receivers)
        delete(indices)
    }
    name := extension_display_name(protocol.name)
    explicit := protocol_member_start(protocol.value) == 2
    for op, i in operations {
        for member in op.members {
            if explicit && member.external && !contains_text(protocol.protocol_receivers[:], member.receiver) { continue }
            idx, known := indices[member.receiver]
            if !known {
                idx = len(receivers)
                indices[member.receiver] = idx
                append(&receivers, Protocol_Receiver{member, member.item, op.source_name, make([]bool, len(operations))})
            }
            row := &receivers[idx]
            // Fixed results like count's int impose no item constraint.
            if row.item == "" && member.item != "" {
                row.item, row.operation = member.item, op.source_name
            }
            if member.item != "" && row.item != member.item {
                expected, actual := extension_display_name(row.item), extension_display_name(member.item)
                if expected == actual { expected, actual = row.item, member.item }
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

is_extension_registration :: proc(head: string) -> bool {
    return head == "experimental-extend" || head == "experimental-extend-protocol"
}

protocol_member_start :: proc(form: CST_Form) -> int {
    if len(form.items) > 1 && form.items[1].kind == .Keyword && form.items[1].text == ":explicit" { return 2 }
    return 1
}

// Resolve the protocol before registering its members. An adoption is a
// complete, checked block. A lone extension cannot silently fill a gap.
expand_protocol_registration :: proc(
    top: CST_Top_Form, decls: []AST_Decl, groups: map[string]^Const_Decl,
    procs, structs: map[string]^AST_Decl, expanded: ^[dynamic]CST_Top_Form,
) -> (Compile_Error, bool) {
    items := top.form.items
    if len(items) < 3 || items[1].kind != .Symbol || items[2].kind != .Symbol {
        return extension_error(top, "experimental-extend-protocol expects a protocol, a receiver and [operation implementation] pairs"), false
    }
    name, receiver := map_name(items[1].text), map_name(items[2].text)
    for &decl in decls {
        if decl.kind != .Const || decl.const_decl.name != name { continue }
        protocol := &decl.const_decl
        form := protocol.value
        if decl_head_name(form) != "experimental-protocol" { break }
        members := form.items[protocol_member_start(form):]
        provided := make([]bool, len(members))
        defer delete(provided)
        for pair in items[3:] {
            err := extension_error(top, "expected [operation implementation] in protocol extension")
            err.span = pair.span
            if pair.kind != .Vector || (len(pair.items) != 2 && len(pair.items) != 4) ||
               pair.items[0].kind != .Symbol || pair.items[1].kind != .Symbol {
                return err, false
            }
            op := pair.items[0].text
            idx := -1
            for member, i in members {
                if member.text == op || extension_display_name(member.text) == op {
                    if idx >= 0 {
                        err.message = fmt.tprintf("ambiguous protocol operation %s", op)
                        return err, false
                    }
                    idx = i
                }
            }
            if idx < 0 || provided[idx] {
                err.message = fmt.tprintf("unknown or repeated operation %s in %s", op, extension_display_name(name))
                return err, false
            }
            provided[idx] = true
            group := groups[map_name(members[idx].text)]
            impl := procs[map_name(pair.items[1].text)]
            if group == nil || group.operation == nil || impl == nil {
                err.message = "protocol extension requires a declared operation and a named procedure"
                return err, false
            }
            index := group.operation.receiver_index
            if index >= len(impl.proc_decl.params) || impl.proc_decl.params[index].ty != receiver {
                err.message = fmt.tprintf("implementation of %s must receive %s at argument %d", op, extension_display_name(receiver), index+1)
                return err, false
            }
            if len(pair.items) == 4 {
                if pair.items[2].kind != .Keyword || pair.items[2].text != ":source" || pair.items[3].kind != .Symbol ||
                   len(group.operation.inputs) == 0 {
                    err.message = "expected :source and a defiter name on a callback operation"
                    return err, false
                }
                if failure, ok := register_protocol_source(top, decls, receiver, structs[receiver], group.name, pair.items[3]); !ok {
                    return failure, false
                }
            }
            entry := top
            entry.form.items = nil
            entry.form.span = pair.span
            append(&entry.form.items, items[0], members[idx], pair.items[1])
            append(expanded, entry)
        }
        for present, i in provided {
            if !present {
                return extension_error(top, fmt.tprintf("incomplete protocol %s for %s: missing %s",
                    extension_display_name(name), extension_display_name(receiver), extension_display_name(members[i].text))), false
            }
        }
        append(&protocol.protocol_receivers, receiver)
        return {}, true
    }
    return extension_error(top, fmt.tprintf("unknown protocol %s", extension_display_name(name))), false
}

// An adapter can offer a pull iterator alongside a callback operation.
// Resolve it after parsing, under exactly the same visibility as the adoption.
register_protocol_source :: proc(top: CST_Top_Form, decls: []AST_Decl, receiver: string, owner: ^AST_Decl, operation: string, item: CST_Form) -> (Compile_Error, bool) {
    name := map_name(item.text)
    err := extension_error(top, "protocol source must name a defiter in the adapter or receiver package")
    err.span = item.span
    candidate: ^Source_Decl
    for &decl in decls {
        if decl.kind != .Source { continue }
        source := &decl.source_decl
        if source.protocol_operation != "" && source.params[0].ty == receiver {
            err.message = fmt.tprintf("duplicate protocol source for %s", extension_display_name(receiver))
            return err, false
        }
        if source.name != name { continue }
        if !extension_implementation_allowed(top, decl.source_path, owner) { return err, false }
        if len(source.params) != 1 || source.params[0].ty != receiver || source.params[0].has_default {
            err.message = fmt.tprintf("protocol source must take one %s argument", extension_display_name(receiver))
            return err, false
        }
        candidate = source
    }
    if candidate == nil { return err, false }
    candidate.protocol_operation = operation
    return {}, true
}

check_protocol_sources :: proc(e: ^Emitter) -> (Compile_Error, bool) {
    for &decl in e.decls {
        if decl.kind != .Source || decl.source_decl.protocol_operation == "" { continue }
        source := &decl.source_decl
        err := Compile_Error{span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
        contract := operation_contract(e, source.protocol_operation)
        item := ""
        if contract != nil {
            for member in contract.members {
                if callback_type_texts_equivalent(e, member.receiver, source.params[0].ty) {
                    item = member.item
                    break
                }
            }
        }
        if item == "" {
            err.message = "protocol source requires a matching callback operation"
            return err, false
        }
        if !callback_type_texts_equivalent(e, item, source.item_ty) {
            err.message = fmt.tprintf("protocol source %s must yield %s for %s", extension_display_name(source.name), item, contract.source_name)
            return err, false
        }
        if failure, valid := validate_source_protocol(e, source, source.state_ty, decl.span); !valid {
            err.message = failure.message
            return err, false
        }
    }
    return {}, true
}
