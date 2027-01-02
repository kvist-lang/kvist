package kvist

import "core:fmt"

STANDARD_PROTOCOL_RESULT_ERROR :: "standard Kvist requires a fixed scalar, a projected record or [value: (result Self) ok: bool]"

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
    top: CST_Top_Form, expanded: CST_Form, adapter: []CST_Form,
) -> Compile_Error {
    head := decl_head_name(expanded)
    if is_extension_registration(head) {
        if head != "experimental-extend-protocol" || adapter == nil {
            return extension_required(top, head)
        }
        if len(adapter) != 4 || adapter[3].kind != .List || len(adapter[3].items) != 2 ||
           adapter[3].items[1].kind != .Symbol {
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
        // Named results are checked after parsing, when the associated
        // slot and the type of its presence flag are known.
        if !vector_is_named_returns(value.items[3]) && value.items[3].kind != .Symbol {
            err := extension_error(top, STANDARD_PROTOCOL_RESULT_ERROR)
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
        requirements: for req in fn.mapping_requirements {
            op := operation_contract(&e, req.operation)
            if op == nil || !op.user_method { continue }
            err := Compile_Error{source_file = decl.source_file, source_path = decl.source_path, span = decl.span}
            for item in fn.protocol_items {
                if item.operation == req.operation && extension_type_name(fn.params[item.index].ty) == req.receiver {
                    continue requirements
                }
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

// A fixed record result can expose an existing view without manufacturing
// an owner. Opaque handles (distinct rawptr) keep their application-defined
// lifetime. This is deliberately separate from the plain-value proof used
// by generic lookups, which must never infer that a pointer is a scalar.
// A scalar selection reads the record by value. Its result carries
// no bytes from a string field. Keep raw handles on the projection path.
Protocol_Record_Use :: enum {Projection, Scalar_Input}

opaque_handle_value :: proc(e: ^Emitter, ty: string) -> bool {
    if e == nil { return false }
    return opaque_handle_type(e, ty) || (standard_protocol_record(e, ty) && !type_text_is_plain_value(e, ty))
}

opaque_handle_type :: proc(e: ^Emitter, ty: string) -> bool {
    name := resolved_zero_type_text(e, ty, preserve_distinct = true)
    if caller_type_variable(e, name) { return false }
    index, known := e.const_indices[name]
    return known && e.decls[index].const_decl.is_type_alias && e.decls[index].const_decl.type_alias == "distinct rawptr"
}

standard_protocol_record :: proc(e: ^Emitter, ty: string, use := Protocol_Record_Use.Projection, depth := 0) -> bool {
    if depth > 16 { return false }
    record, known := find_struct_decl(e, ty)
    if !known { return false }
    for field in record.fields {
        if field.owns_string || field.owns_dynamic_array { return false }
        if type_text_is_plain_value(e, field.ty) { continue }
        if use == .Scalar_Input {
            if field.ty == "string" { continue }
        } else if opaque_handle_type(e, field.ty) { continue }
        if !standard_protocol_record(e, field.ty, use, depth+1) { return false }
    }
    return true
}

// Only identity and direct field projection establish this relationship.
// The implementation must have no other effects or alternate exits.
standard_protocol_projection :: proc(e: ^Emitter, impl: ^Proc_Decl, result: string) -> bool {
    if len(impl.params) != 1 || len(impl.body) != 1 { return false }
    receiver := impl.params[0]
    if !standard_protocol_record(e, receiver.ty) { return false }
    value := impl.body[0]
    if decl_head_name(value) == "return" && len(value.items) == 2 { value = value.items[1] }
    if result_symbol_maps_to_name(value, receiver.name) { return receiver.ty == result }
    root, path, _, direct := field_path_place_parts(value)
    defer delete(path)
    if !direct || len(path) != 1 || !result_symbol_maps_to_name(root, receiver.name) { return false }
    record, known := find_struct_decl(e, receiver.ty)
    if !known { return false }
    field, found := find_struct_field(record, path[0])
    return found && field.ty == result
}
