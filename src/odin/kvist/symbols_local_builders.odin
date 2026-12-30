package kvist

import "core:fmt"
import "core:strings"

// Inspect one call, never the ownership of every result of its enclosing
// procedure. A fresh row buffer can still contain shared descriptors.
local_row_helper :: proc(e: ^Emitter, call: CST_Form) -> ^Proc_Decl {
    head, valid := form_head_symbol_text(call)
    if !valid || len(call.items) != 2 || call.items[0].local_call || call.items[1].kind != .Symbol { return nil }
    _, fn, ok := resolve_proc_call_decl(e, head)
    if !ok || fn == nil || len(fn.params) != 1 || len(fn.body) != 1 || fn.returns.kind != .Single { return nil }
    return fn
}

local_constructor_member :: proc(e: ^Emitter, form: CST_Form, ty, field: string) -> CST_Form {
    head, ok := form_head_symbol_text(form)
    if !ok || form.items[0].local_call || map_name(head) != ty { return {} }
    if _, found := find_struct_decl(e, ty); !found { return {} }
    args := form.items[1:]
    if !struct_args_use_named_fields(args) { return {} }
    value: CST_Form
    for i := 0; i+1 < len(args); i += 2 {
        if args[i].text == fmt.tprintf(":%s", field) {
            value = args[i+1]
        } else if args[i+1].kind == .List {
            return {} // A sibling call might write to either descriptor.
        }
    }
    return value
}

// Recognize a single fresh array populated by a direct loop, including the
// expansion of arr.into. Keep the appended expression so a whole-item copy
// and a reconstruction of one of its fields can be explained separately.
local_built_array :: proc(
    e: ^Emitter, input: CST_Form, param, ty, field, buffer_ty: string,
) -> (row, value: CST_Form, ok: bool) {
    form := input
    if decl_head_name(form) != "let" || (len(form.items) != 3 && len(form.items) != 4) { return }
    binding := form.items[1]
    if binding.kind != .Vector || len(binding.items) != 2 || binding.items[0].kind != .Symbol { return }
    name := binding.items[0].text
    result := form.items[len(form.items)-1]
    member := local_constructor_member(e, result, ty, field)
    if !is_symbol(member, name) {
        // A one-expression wrapper may only pass the very same descriptor
        // to the constructor. Its spelling does not imply a copy.
        wrapper := local_row_helper(e, result)
        if wrapper == nil || wrapper.returns.single_ty != ty || wrapper.params[0].ty != buffer_ty ||
           !is_symbol(result.items[1], name) ||
           !result_symbol_maps_to_name(local_constructor_member(e, wrapper.body[0], ty, field), wrapper.params[0].name) { return }
    }
    if len(form.items) == 3 {
        form = binding.items[1]
        if decl_head_name(form) != "let" || len(form.items) != 4 { return }
        binding = form.items[1]
        if binding.kind != .Vector || len(binding.items) != 2 || binding.items[0].kind != .Symbol { return }
        name = binding.items[0].text
        if !is_symbol(form.items[3], name) { return }
    }
    alloc := binding.items[1]
    if map_name(name) == param || decl_head_name(alloc) != "make" || !native_call_is_unshadowed(e, alloc.items[0]) ||
       len(alloc.items) < 2 || len(alloc.items) > 4 { return }
    if len(alloc.items) > 2 && (alloc.items[2].kind != .Number || alloc.items[2].text != "0") { return }
    if len(alloc.items) == 4 && alloc.items[3].kind != .Number && !native_result_is_measurement(e, alloc.items[3]) { return }
    made, _, valid := parse_type_text(alloc.items[1])
    if !valid || made != buffer_ty { return }
    loop := form.items[2]
    if decl_head_name(loop) != "for" || len(loop.items) != 3 { return }
    iter := loop.items[1]
    if iter.kind != .Vector || len(iter.items) != 2 || iter.items[0].kind != .Symbol || iter.items[0].text == name { return }
    direct :: proc(form: CST_Form) -> CST_Form {
        if decl_head_name(form) == "odin-slice" && len(form.items) == 3 &&
           form.items[2].kind == .Number && form.items[2].text == "0" { return form.items[1] }
        return form
    }
    source := direct(iter.items[1])
    if source.kind != .Symbol ||
       map_value_path(source.text) != fmt.tprintf("%s.%s", param, map_name(field, field = true)) { return }
    if len(alloc.items) == 4 && alloc.items[3].kind != .Number {
        size := alloc.items[3].items
        if !is_symbol(direct(size[len(size)-1]), source.text) { return }
    }
    push := loop.items[2]
    if !form_is_native_append(e, push) || len(push.items) != 3 { return }
    target, addressed := native_cleanup_address(push.items[1])
    if !addressed || target != name { return }
    item := push.items[2]
    // Neither a nested early return nor a replacement of the builder's
    // array is a direct projection. Permit plain field reads and unary calls.
    if !is_symbol(item, iter.items[0].text) {
        if record_mentions(item, map_name(name)) { return }
        if local_row_helper(e, item) == nil {
            head, valid_head := form_head_symbol_text(item)
            if !valid_head || item.items[0].local_call { return }
            if _, known := find_struct_decl(e, map_name(head)); !known { return }
            for arg in item.items[1:] {
                if arg.kind != .Symbol && arg.kind != .Keyword && local_row_helper(e, arg) == nil { return }
            }
        }
    }
    return iter.items[0], item, true
}

// A tagged value may rebuild a field on just some branches and return the
// original elsewhere. Keep the positive evidence tied to the tested tags.
local_payload_rebuild :: proc(e: ^Emitter, fn: ^Proc_Decl, field, ty: string) -> string {
    param := fn.params[0]
    body := fn.body[0]
    built :: proc(e: ^Emitter, body: CST_Form, param: Param, field, ty: string) -> bool {
        _, _, ok := local_built_array(e, body, param.name, param.ty, field, ty)
        return ok
    }
    if decl_head_name(body) != "let" || len(body.items) != 3 { return "" }
    binding := body.items[1]
    if binding.kind != .Vector || len(binding.items) != 2 || binding.items[0].kind != .Symbol ||
       map_name(binding.items[0].text) == param.name || binding.items[1].kind != .Symbol ||
       !strings.has_prefix(map_value_path(binding.items[1].text), fmt.tprintf("%s.", param.name)) { return "" }
    arm := body.items[2]
    tags: [dynamic]string
    for decl_head_name(arm) == "if" && len(arm.items) == 4 {
        test := arm.items[1]
        if decl_head_name(test) != "=" || len(test.items) != 3 || !is_symbol(test.items[1], binding.items[0].text) ||
           test.items[2].kind != .Symbol || !strings.has_prefix(test.items[2].text, ".") { return "" }
        if built(e, arm.items[2], param, field, ty) { append(&tags, test.items[2].text) }
        arm = arm.items[3]
    }
    if len(tags) == 0 { return "" }
    fallback := ", fallback returns input" if result_symbol_maps_to_name(arm, param.name) else ""
    label := "arm" if len(tags) == 1 else "arms"
    return fmt.tprintf(" in %s %s%s", strings.join(tags[:], ", "), label, fallback)
}

// Distinguish forwarding from a rebuilt descriptor, either unconditional
// or for a set of visible case arms. Only a direct builder has one loop
// whose appended expression can be inspected independently.
local_builder_evidence :: proc(
    e: ^Emitter, call: CST_Form, fn: ^Proc_Decl, field, ty, source: string,
) -> (description: string, row, appended: CST_Form) {
    if fn.params[0].ty != fn.returns.single_ty { return }
    if result_symbol_maps_to_name(fn.body[0], fn.params[0].name) {
        description = fmt.tprintf("shares storage with %s via %s", source, call.items[0].text)
        return
    }
    built: bool
    row, appended, built = local_built_array(e, fn.body[0], fn.params[0].name, fn.params[0].ty, field, ty)
    arms := ""
    if !built {
        arms = local_payload_rebuild(e, fn, field, ty)
        if arms == "" { return }
    }
    description = fmt.tprintf("rebuilt by %s from %s%s", call.items[0].text, source, arms)
    return
}

local_nested_evidence :: proc(
    e: ^Emitter, row, appended: CST_Form, ty: string, nested: Local_Element_Buffer, from: string,
) -> string {
    if is_symbol(appended, row.text) { return fmt.tprintf("shares storage with %s", from) }
    if !strings.has_prefix(nested.suffix, "[].") { return "" }
    fields := nested.suffix[3:]
    dot := strings.index_byte(fields, '.')
    if dot <= 0 { return "" }
    item, _ := dynamic_array_element_type(ty)
    arg := local_constructor_member(e, appended, item, fields[:dot])
    actual := fmt.tprintf("%s.%s", row.text, fields[:dot])
    if is_symbol(arg, actual) { return fmt.tprintf("shares storage with %s", from) }
    projected := local_row_helper(e, arg)
    if projected == nil || !is_symbol(arg.items[1], actual) { return "" }
    detail, _, _ := local_builder_evidence(e, arg, projected, fields[dot+1:], nested.ty, from)
    return detail
}

inspect_local_builder :: proc(
    lowering: ^Ownership_IR_Lowering, call: CST_Form, place: int, ty: string, block: int,
    prefix := "", site := Span{},
) {
    e := lowering.emitter
    helper := local_row_helper(e, call)
    if helper == nil || helper.params[0].ty != ty || helper.returns.single_ty != ty { return }
    record, found := find_struct_decl(e, ty)
    if !found { return }
    for member in record.fields {
        if !type_text_is_dynamic_array(member.ty) { continue }
        field := member.source_name if member.source_name != "" else member.name
        source := fmt.tprintf("%s.%s", call.items[1].text, field)
        detail, row, appended := local_builder_evidence(e, call, helper, field, member.ty, source)
        if detail == "" { continue }
        effect := Inspected_Element{
            place = place, block = block, site = call.span if prefix == "" else site,
            suffix = fmt.tprintf("%s.%s", prefix, field), operation = .Build, target = detail,
        }
        append(&lowering.inspection.elements, effect)
        if row.kind != .Symbol { continue }
        for nested in local_element_buffers(e, member.ty) {
            from := fmt.tprintf("%s%s", source, nested.suffix)
            child := effect
            child.target = local_nested_evidence(e, row, appended, member.ty, nested, from)
            if child.target == "" { continue }
            child.suffix = fmt.tprintf("%s%s", effect.suffix, nested.suffix)
            append(&lowering.inspection.elements, child)
        }
    }
}
