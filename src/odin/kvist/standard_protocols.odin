package kvist

import "core:fmt"

// Check the source form before expansion loses the distinction
// between a named adapter, an inline body and several adoptions.
standard_protocol_adapter_macro :: proc(top: CST_Top_Form) -> bool {
    when !STANDARD_PROTOCOLS { return false }
    if extension_display_name(top.form.items[1].text) != "extend-type" || top.source_path == "" { return false }
    library := installed_source_directory(top.source_path, "kvist:protocols")
    defer delete(library)
    dir, _, found := source_package_dir(top.source_path)
    defer delete(dir)
    return found && library != "" && dir == library
}

standard_protocol_expansion_error :: proc(
    top: CST_Top_Form, expanded: CST_Form, macros: []User_Macro,
) -> Compile_Error {
    head := decl_head_name(expanded)
    if is_extension_registration(head) {
        items := top.form.items
        if head != "experimental-extend-protocol" || decl_head_name(top.form) == "" {
            return extension_required(top, head)
        }
        macro, found := find_call_macro(macros, items[0])
        if !found || !macro.protocol_adapter { return extension_required(top, head) }
        if len(items) != 4 || items[3].kind != .List || len(items[3].items) != 2 ||
           items[3].items[1].kind != .Symbol {
            return extension_error(top, "standard Kvist expects (extend-type Type Protocol (method implementation)) with one named procedure")
        }
    }
    // A macro can synthesize a def whose head shares the outer span.
    // Only the reader can introduce a protocol declaration here.
    if source_protocol_kind(expanded) != "" && source_protocol_kind(top.form) == "" {
        return extension_required(top, "generating protocol declarations")
    }
    return {}
}

standard_protocol_declaration_error :: proc(top: CST_Top_Form) -> Compile_Error {
    value := top.form.items[len(top.form.items)-1]
    switch source_protocol_kind(top.form) {
    case "protocol":
        if len(value.items) != 3 {
            return extension_error(top, "standard Kvist supports one method per protocol")
        }
    case "method":
        if len(value.items) != 4 {
            return extension_error(top, "standard Kvist requires a method without an overload")
        }
        if !type_text_is_plain_value_scalar(value.items[3].text) {
            err := extension_error(top, "standard Kvist requires a fixed scalar method result")
            err.span = value.items[3].span
            return err
        }
    case:
        return extension_required(top, "declaring a protocol with an internal form")
    }
    return {}
}

// By this point every implicit and forwarded requirement is known. Match
// the actual operation and type variable, even when two methods have the
// same source spelling in different packages.
standard_protocol_requirement_error :: proc(decls: []IR_Decl) -> Compile_Error {
    e := Emitter{decls = decls}
    for &decl in decls {
        if decl.kind != .Proc { continue }
        fn := &decl.proc_decl
        for req in fn.mapping_requirements {
            op := operation_contract(&e, req.operation)
            if op == nil || !op.user_method { continue }
            err := Compile_Error{source_file = decl.source_file, source_path = decl.source_path, span = decl.span}
            if len(fn.protocol_items) > 1 {
                err.message = "standard Kvist supports one explicit protocol constraint per procedure"
                return err
            }
            if len(fn.protocol_items) == 1 {
                item := fn.protocol_items[0]
                if item.operation == req.operation && extension_type_name(fn.params[item.index].ty) == req.receiver { continue }
            }
            if req.evidence != nil && req.evidence.span.end > req.evidence.span.start { err.span = req.evidence.span }
            err.message = fmt.tprintf("a generic call requires an explicit constraint for %s on $%s", op.source_name, req.receiver)
            if len(op.protocols) == 1 {
                err.message = fmt.tprintf("%s. Declare the receiver as (%s $%s)", err.message,
                                          extension_display_name(op.protocols[0].name), req.receiver)
            }
            return err
        }
    }
    return {}
}
