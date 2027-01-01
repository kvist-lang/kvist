package kvist

// The storage for a literal's slots and the storage referenced by its
// elements have different lifetimes. A selector copies a descriptor, so
// borrowing the local array itself would reject even a string literal.
ownership_ir_add_element_borrow :: proc(lowering: ^Ownership_IR_Lowering, root: int, ty: string) {
    item, sequence := collection_element_type(ty)
    if !sequence || !reduction_view_type(item) || type_text_is_dynamic_array(ty) { return }
    binding := lowering.result.places[root]
    lowering.borrow_elements[root] = ownership_ir_add_borrow_place(lowering, binding.name, binding.span, transient = true)
}

ownership_ir_element_origins :: proc(
    lowering: ^Ownership_IR_Lowering, source: CST_Form, origins: ^[dynamic]Borrow_Origin,
) {
    head := decl_head_name(source)
    if (head == "__kvist_slice" || head == "odin-slice") && len(source.items) >= 2 {
        ownership_ir_element_origins(lowering, source.items[1], origins)
        return
    }
    if source.kind == .Symbol {
        root, _ := ownership_ir_lookup_borrow_name(lowering, source.text)
        if place, known := lowering.borrow_elements[root]; known {
            append(origins, Borrow_Origin{place, false, true})
        }
        return
    }
    slots := source
    if source.kind == .List && len(source.items) == 2 && source.items[1].kind == .Vector {
        ty, _, parsed := parse_type_text(source.items[0])
        if !parsed { return }
        defer delete(ty)
        elem, sequence := collection_element_type(ty)
        if !sequence || !reduction_view_type(elem) || type_text_is_dynamic_array(ty) { return }
        slots = source.items[1]
    }
    if slots.kind != .Vector { return }
    for slot in slots.items {
        if slot.kind == .String || slot.kind == .Nil { continue }
        ownership_ir_argument_sources(lowering, slot, origins, true)
    }
}

// The graph joins possible elements instead of guessing an index or how
// many items the adapter offers. Assignment replaces the previous origins.
ownership_ir_assign_elements :: proc(
    lowering: ^Ownership_IR_Lowering, place: int, value: CST_Form, block: int,
) -> int {
    origins: [dynamic]Borrow_Origin
    defer delete(origins)
    ownership_ir_element_origins(lowering, value, &origins)
    if len(origins) > 0 { return ownership_ir_assign_origins(lowering, place, value, block, origins[:]) }
    _ = ownership_ir_add_event(&lowering.result.graph, block, {kind = .Borrow_Clear, place = place, span = value.span})
    return block
}

// Resolve against the linked declaration, before specialization erases
// the association between the item variable and its receiver. This is
// evidence of a possible borrow only. It grants no cleanup permission.
ownership_ir_selected_elements :: proc(
    lowering: ^Ownership_IR_Lowering, call: CST_Form, slot: int, origins: ^[dynamic]Borrow_Origin,
) {
    if call.kind != .List || len(call.items) < 2 || call.items[0].kind != .Symbol || call.items[0].local_call { return }
    if optional := optional_value_call(call); slot == 0 && optional != nil {
        ownership_ir_selected_elements(lowering, optional^, 1, origins)
        return
    }
    head := decl_head_name(call)
    if slot == 0 && len(call.items) == 3 && (head == "__kvist_index" || head == "odin-get") {
        ownership_ir_element_origins(lowering, call.items[1], origins)
        return
    }
    name := map_name(head)
    defer delete(name)
    e, args := lowering.emitter, call.items[1:]
    facts := collection_call_contracts(e, call, name)
    live: []bool
    defer delete(live)
    seed := -1
    for fact, i in facts {
        if fact.result_slot != slot { continue }
        // An empty reduction returns its seed even if no step forwards
        // the item. Several projected inputs can share the same seed.
        if fact.result == .Fold && fact.seed >= 0 && fact.seed != seed {
            seed = fact.seed
            initial := args[seed]
            if ty, known := obvious_form_type(e, initial); known && reduction_view_type(ty) {
                ownership_ir_argument_sources(lowering, initial, origins, true)
            }
        }
        if fact.result != .Item {
            if fact.result != .Fold && fact.result != .Value_Projection && fact.result != .Optional_Projection { continue }
            if live == nil { live = collection_borrow_inputs(e, facts, args) }
            if !collection_result_borrows_item(e, fact, args, live[i]) { continue }
        }
        ownership_ir_element_origins(lowering, args[fact.receiver], origins)
    }
}
