package kvist

// Facts about a selected parameter, not instructions to emit a delete.
// In particular, consuming an argument need not destroy it. Unknown is
// never evidence that the caller can discard storage or keep a view.
Call_Storage :: struct {
    argument: Call_Argument,
    field: string,
    kind: enum {Unknown, Read, Write_Elements, Consume, Delete, Conditional_Delete},
    guard: Parameter_Cleanup_Guard,
    before_delete: []CST_Form, // Borrowed prefix for a direct array destructor.
}

argument_storage :: proc(e: ^Emitter, arg: Call_Argument, field := "") -> (fact: Call_Storage) {
    fact.argument, fact.field = arg, field
    decl := arg.decl
    if decl == nil { return }
    param := decl.params[arg.slot]
    if field != "" {
        if param.ownership == .Owned {
            fact.kind = .Consume
        } else if procedure_may_clean_parameter_field(decl, arg.slot, field, e, witness = &fact.guard) {
            if procedure_definitely_cleans_parameter_field(decl, arg.slot, field, e) {
                fact.kind = .Delete
                fact.guard = {}
            } else {
                fact.kind = .Conditional_Delete
            }
        }
        return
    }
    if len(decl.body) == 0 || e == nil { return }
    if type_text_is_dynamic_array(param.ty) {
        if prefix, destroyed := array_cleanup_prefix(e, arg); destroyed {
            fact.kind = .Delete
            fact.before_delete = prefix
            return
        }
    }
    if param.ownership == .Owned {
        fact.kind = .Consume
    } else if record, known := find_struct_decl(e, param.ty); known || type_text_is_map(param.ty) {
        if observes_parameter_buffers(e, decl, arg.slot, record) { fact.kind = .Read }
    } else if parameter_writes_elements(e, decl, param) {
        fact.kind = .Write_Elements
    }
    return
}
