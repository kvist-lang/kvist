package kvist

import "core:fmt"
import "core:strings"

// A value copy of a struct copies its slice and string descriptors. Keep one borrower
// per descriptor, independent of the fields tracked for cleanup and transfer.
ownership_ir_add_borrow_fields :: proc(lowering: ^Ownership_IR_Lowering, root: int, ty: string) {
    decl, found := find_struct_decl(lowering.emitter, ty)
    if !found { return }
    fields: [dynamic]Ownership_IR_Name_Binding
    descriptor_count := 0
    for field in decl.fields {
        // A fixed field is storage in the local record itself. A slice
        // field is a descriptor whose provenance follows assignments.
        fixed := type_text_is_fixed_array(field.ty) && !strings.has_prefix(field.ty, "[^]")
        text := field.ty == "string" && !field.owns_string
        if !fixed && !type_text_is_slice(field.ty) && !text { continue }
        binding := lowering.result.places[root]
        name := fmt.aprintf("%s.%s", binding.name, field.source_name)
        place := ownership_ir_add_borrow_place(lowering, name, binding.span)
        delete(name)
        lowering.result.places[place].borrowed_text_field = text
        if fixed {
            lowering.result.places[place].local_array_storage = true
            append(lowering.current_scope_places, place)
        }
        append(&fields, Ownership_IR_Name_Binding{name = field.name, place = place})
        if !fixed {
            // Keep descriptors together for whole-record assignment.
            last := len(fields)-1
            fields[descriptor_count], fields[last] = fields[last], fields[descriptor_count]
            descriptor_count += 1
        }
    }
    if len(fields) > 0 { lowering.borrow_fields[root] = fields }
}

ownership_ir_borrow_field :: proc(
    lowering: ^Ownership_IR_Lowering, root: int, name: string,
) -> (int, bool) {
    fields, present := lowering.borrow_fields[root]
    if !present { return -1, false }
    for field in fields {
        if field.name == name { return field.place, true }
    }
    return -1, false
}

// A record crossing a scope boundary carries each descriptor with it.
ownership_ir_add_borrow_boundary_event :: proc(
    lowering: ^Ownership_IR_Lowering, block: int, event: Ownership_IR_Event,
) {
    _ = ownership_ir_add_event(&lowering.result.graph, block, event)
    fields, found := lowering.borrow_fields[event.place]
    if !found { return }
    for field in fields {
        projected := event
        projected.place = field.place
        projected.record_transfer = event.kind == .Borrow_Escape
        _ = ownership_ir_add_event(&lowering.result.graph, block, projected)
    }
}

ownership_ir_assign_borrow_fields :: proc(
    lowering: ^Ownership_IR_Lowering, target: int, all_fields: []Ownership_IR_Name_Binding,
    value: CST_Form, block: int,
) -> int {
    // The record's fixed arrays belong to the destination even on a copy.
    count := len(all_fields)
    for count > 0 && lowering.result.places[all_fields[count-1].place].local_array_storage { count -= 1 }
    if count == 0 { return block }
    fields := all_fields[:count]
    if value.kind == .Symbol {
        source, _ := ownership_ir_lookup_borrow_name(lowering, value.text)
        for field in fields {
            from, found := ownership_ir_borrow_field(lowering, source, field.name)
            _ = ownership_ir_add_event(&lowering.result.graph, block, {
                kind = .Borrow_Copy if found else .Borrow_Clear,
                place = field.place, target = from, record_transfer = true, span = value.span,
            })
        }
        return block
    }

    // Assign omitted fields too. A fresh value or an external call replaces
    // every old descriptor, including those absent from a named constructor.
    values := make([]CST_Form, len(fields))
    defer delete(values)
    transferable := make([]bool, len(fields), context.temp_allocator)
    if value.kind == .List && len(value.items) > 1 {
        for i in 1..<len(value.items) {
            decl, found := ownership_ir_struct_field_for_call_arg(lowering.emitter, value, i)
            if !found || (!type_text_is_slice(decl.ty) && decl.ty != "string") { continue }
            // Constructing a local record copies a descriptor. A direct
            // return can transfer its backing, but local uses still alias
            // the array and must observe an intervening delete.
            for field, j in fields {
                if field.name == decl.name {
                    values[j] = value.items[i]
                    transferable[j] = type_text_is_slice(decl.ty) && ownership_ir_returned_native_slice(lowering, value, i)
                }
            }
        }
    }
    // On replacement the RHS can read another field of the target, e.g.
    // (set! p (Pair p.right p.left)). Stage the writes until all reads finish.
    targets: [dynamic]int
    defer delete(targets)
    if len(fields) > 1 {
        bound, _ := ownership_ir_lookup_borrow_name(lowering, lowering.result.places[target].name)
        if bound == target {
            for field in fields {
                temp := ownership_ir_add_borrow_place(
                    lowering, lowering.result.places[field.place].name, value.span, transient = true,
                )
                lowering.result.places[temp].borrowed_text_field = lowering.result.places[field.place].borrowed_text_field
                append(&targets, temp)
            }
        }
    }
    last := block
    for field, i in fields {
        place := field.place if len(targets) == 0 else targets[i]
        if transferable[i] {
            // The transfer check already resolved a complete slice of a
            // local native owner. Preserve that relationship until return.
            owner, _ := ownership_ir_lookup_name(lowering, values[i].items[1].text)
            _ = ownership_ir_add_event(&lowering.result.graph, last, {
                kind = .Borrow_Assign, place = place, target = owner,
                record_transfer = true, span = values[i].span,
            })
            continue
        }
        last = ownership_ir_lower_borrow_value(
            lowering, place, values[i], last, typed_slice = true,
        )
    }
    for temp, i in targets {
        _ = ownership_ir_add_event(&lowering.result.graph, last, {
            kind = .Borrow_Copy, place = fields[i].place, target = temp, record_transfer = true, span = value.span,
        })
    }
    return last
}
