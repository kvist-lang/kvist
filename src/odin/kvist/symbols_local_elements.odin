package kvist

import "core:fmt"

// These observations describe the operation at one site. A descriptor
// copy shares storage, but cannot tell us which side will release it.
Inspected_Element :: struct {
    place, block: int,
    site: Span,
    suffix: string,
    nested: string,
    operation: enum {Outer_Delete, Field_Delete, Copy, Helper_Delete, Build},
    target: string,
    deferred: bool,
}

Local_Element_Buffer :: struct { suffix, ty: string }

// Follow by-value records up to the first dynamic buffer. A second
// application to that buffer identifies payloads the inner delete cannot
// release. Stop at pointers and slices, which need separate provenance.
local_element_buffers :: proc(e: ^Emitter, ty: string) -> []Local_Element_Buffer {
    elem, array := dynamic_array_element_type(ty)
    if !array { return nil }
    paths: [dynamic]Local_Element_Buffer
    budget := 128
    visit :: proc(e: ^Emitter, ty, suffix: string, paths: ^[dynamic]Local_Element_Buffer, budget: ^int) {
        if budget^ <= 0 { return }
        budget^ -= 1
        if type_text_is_dynamic_array(ty) {
            append(paths, Local_Element_Buffer{suffix, ty})
        } else if record, found := find_struct_decl(e, ty); found {
            for field in record.fields {
                if budget^ <= 0 { break }
                name := field.source_name if field.source_name != "" else field.name
                visit(e, field.ty, fmt.tprintf("%s.%s", suffix, name), paths, budget)
            }
        }
    }
    visit(e, elem, "[]", &paths, &budget)
    return paths[:]
}

inspect_local_container_delete :: proc(
    lowering: ^Ownership_IR_Lowering, place, block: int, site: Span, deferred: bool,
) {
    for path in local_element_buffers(lowering.emitter, lowering.result.places[place].ty) {
        append(&lowering.inspection.elements, Inspected_Element{
            place = place, block = block, site = site, suffix = path.suffix,
            operation = .Outer_Delete, deferred = deferred,
        })
    }
}

inspect_local_field_delete :: proc(
    lowering: ^Ownership_IR_Lowering, effect: Inspected_Element, ty: string,
) {
    append(&lowering.inspection.elements, effect)
    for nested in local_element_buffers(lowering.emitter, ty) {
        inner := effect
        inner.nested = nested.suffix
        append(&lowering.inspection.elements, inner)
    }
}

// Only direct, untransformed iteration has the source element's identity.
local_element_loop :: proc(binding: CST_Form) -> (row, source: CST_Form, ok: bool) {
    if binding.kind != .Vector || (len(binding.items) != 2 && len(binding.items) != 3) { return }
    row = binding.items[0]
    source = binding.items[len(binding.items)-1]
    ok = row.kind == .Symbol && source.kind == .Symbol && !is_discard_binding_name(row.text)
    return
}

local_element_delete :: proc(e: ^Emitter, stmt, row: CST_Form, suffix: string) -> bool {
    if decl_head_name(stmt) != "delete" || len(stmt.items) != 2 ||
       !native_call_is_unshadowed(e, stmt.items[0]) { return false }
    arg := stmt.items[1]
    return arg.kind == .Symbol && arg.text == fmt.tprintf("%s%s", row.text, suffix[2:])
}

inspect_local_element_loop :: proc(
    lowering: ^Ownership_IR_Lowering, binding: CST_Form, body: []CST_Form, block: int,
) {
    row, source, simple := local_element_loop(binding)
    if !simple { return }
    place, found := ownership_ir_lookup_name(lowering, source.text)
    if !found { return }
    paths := local_element_buffers(lowering.emitter, lowering.result.places[place].ty)
    if len(paths) == 0 { return }
    for stmt in body {
        // Stop at a possible rebind, jump or unrecognized operation.
        if form_is_native_append(lowering.emitter, stmt) {
            if len(stmt.items) != 3 || !is_symbol(stmt.items[2], row.text) { break }
            target, addressed := native_cleanup_address(stmt.items[1])
            if addressed {
                for path in paths {
                    append(&lowering.inspection.elements, Inspected_Element{
                        place = place, block = block, site = stmt.span, suffix = path.suffix,
                        operation = .Copy, target = target,
                    })
                }
            }
        } else {
            if decl_head_name(stmt) != "delete" { break }
            for path in paths {
                if local_element_delete(lowering.emitter, stmt, row, path.suffix) {
                    inspect_local_field_delete(lowering, Inspected_Element{
                        place = place, block = block, site = stmt.span, suffix = path.suffix, operation = .Field_Delete,
                    }, path.ty)
                }
            }
        }
    }
}

inspect_local_array_call :: proc(
    lowering: ^Ownership_IR_Lowering, form: CST_Form, decl: ^Proc_Decl, block: int, deferred := false,
) {
    if form.items[0].local_call { return }
    if !deferred && form_is_native_append(lowering.emitter, form) {
        if len(form.items) == 3 {
            if place, found := ownership_ir_growth_target(lowering, form); found {
                elem, _ := dynamic_array_element_type(lowering.result.places[place].ty)
                inspect_local_builder(lowering, form.items[2], place, elem, block, "[]", form.span)
            }
        }
        return
    }
    direct := decl_head_name(form) == "delete" && native_call_is_unshadowed(lowering.emitter, form.items[0])
    if !direct && decl == nil { return }
    args := form.items[1:]
    named := first_keyword_arg_tail_start(args)
    for arg, i in args {
        if arg.kind != .Symbol { continue }
        place, found := ownership_ir_lookup_name(lowering, arg.text)
        if !found { continue }
        if direct {
            inspect_local_container_delete(lowering, place, block, arg.span, deferred)
            continue
        }
        if !type_text_is_dynamic_array(lowering.result.places[place].ty) ||
           !procedure_deletes_array_parameter(lowering.emitter, decl, args, named, i) { continue }
        if len(decl.body) == 1 {
            inspect_local_container_delete(lowering, place, block, arg.span, deferred)
            continue
        }
        paths := local_element_buffers(lowering.emitter, lowering.result.places[place].ty)
        if len(paths) == 0 { continue }
        idx, _ := ownership_ir_call_parameter_index(decl, args, named, i)
        param := decl.params[idx].name
        for stmt in decl.body {
            if decl_head_name(stmt) == "delete" && len(stmt.items) >= 2 && result_symbol_maps_to_name(stmt.items[1], param) { break }
            if decl_head_name(stmt) != "for" || len(stmt.items) < 3 { continue }
            row, source, simple := local_element_loop(stmt.items[1])
            if !simple || !result_symbol_maps_to_name(source, param) { continue }
            for deletion in stmt.items[2:] {
                if decl_head_name(deletion) != "delete" { break }
                for path in paths {
                    if !local_element_delete(lowering.emitter, deletion, row, path.suffix) { continue }
                    inspect_local_field_delete(lowering, Inspected_Element{
                        place = place, block = block, site = arg.span, suffix = path.suffix,
                        operation = .Helper_Delete, target = form.items[0].text, deferred = deferred,
                    }, path.ty)
                }
            }
        }
    }
}

local_element_detail :: proc(effect: Inspected_Element, name: string) -> string {
    prefix := "deferred " if effect.deferred else ""
    path := fmt.tprintf("%s%s", name, effect.suffix)
    if effect.nested != "" {
        return fmt.tprintf("%sdelete of %s does not release %s%s", prefix, path, path, effect.nested)
    }
    switch effect.operation {
    case .Build: return fmt.tprintf("%s %s", path, effect.target)
    case .Outer_Delete: return fmt.tprintf("%sdelete of %s does not release %s", prefix, name, path)
    case .Field_Delete: return fmt.tprintf("delete %s for this row", path)
    case .Copy: return fmt.tprintf("%s%s shares storage with %s", effect.target, effect.suffix, path)
    case .Helper_Delete: return fmt.tprintf("%s%s deletes %s before %s", prefix, effect.target, path, name)
    }
    return ""
}
