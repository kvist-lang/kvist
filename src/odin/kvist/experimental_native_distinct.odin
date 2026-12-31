package kvist

import "core:fmt"
import "core:strings"

// The map must be declared before the source is traversed. Read the
// projection's explicit result without invoking it, even for empty input.
// The pipeline emitter still checks its actual argument and ownership.
distinct_projection_type :: proc(e: ^Emitter, callback: CST_Form, input: string, kind: Transform_Step_Kind = .Map) -> string {
    if field, selector := field_from_selector(callback); selector {
        defer delete(field)
        ty, _ := struct_field_type_for_update(e, input, field)
        return ty
    }
    returns: Return_Spec
    if callback.kind == .Symbol {
        name := map_name(callback.text)
        defer delete(name)
        if binding := lookup_local_binding(e, name); binding != nil && !callback.bound_transform {
            if !binding.static_callback { return "" }
            ty, _ := proc_type_single_return_type(binding.ty)
            return ty
        }
        fn: ^Proc_Decl
        if kind == .Keep || kind == .Keep_Indexed {
            fn, _ = keep_callback_member(e, callback, name, input, kind == .Keep_Indexed)
        } else {
            fn, _ = transform_unary_member(e, callback, name, input)
        }
        if fn == nil { return "" }
        if sig, _, generic := generic_unary_signature(e, fn, input, callback.span); generic { return sig.output }
        returns = fn.returns
    } else if decl_head_name(callback) == "fn" {
        fn, _, ok := parse_callback_literal(e, callback, input)
        if !ok { return "" }
        returns = fn.returns
    }
    if returns.kind == .Named && len(returns.named) > 0 { return returns.named[0].ty }
    return returns.single_ty
}

// Selectors and generic projections depend on preceding stages. A library finish
// with a single offer gives the same item type as its feed procedure.
distinct_key_type :: proc(e: ^Emitter, step: Transform_Step, prefix: []Transform_Step, source: string) -> string {
    input := source
    if step.callback.kind == .Symbol {
        if !strings.has_prefix(step.callback.text, ".") {
            if known := distinct_projection_type(e, step.callback, ""); known != "" { return known }
        }
        for prior in prefix {
            #partial switch prior.kind {
            case .Map, .Map_Indexed, .Keep, .Keep_Indexed:
                input = distinct_projection_type(e, prior.callback, input, prior.kind)
            case .Mapcat:
                input = distinct_projection_type(e, prior.callback, input, prior.kind)
                if input != "Data" {
                    if item, array := collection_element_type(input); array {
                        input = item
                    } else if member := transform_reduction_member(e, input); member != nil {
                        input = member.item
                    } else {
                        return ""
                    }
                }
            case .Library:
                input = distinct_projection_type(e, prior.callback.items[2], "")
            }
        }
    }
    return distinct_projection_type(e, step.callback, input)
}

native_distinct_map_type :: proc(key: string) -> string {
    return fmt.tprintf("map[%s]bool", key)
}

emit_native_distinct :: proc(
    e: ^Emitter, b: ^strings.Builder, step: Transform_Step, text: string, depth: int,
) {
    key := transform_temp_name(e)
    append_indent(b, depth)
    fmt.sbprintf(b, "%s := %s\n", key, text)
    append_indent(b, depth)
    fmt.sbprintf(b, "if !%s[%s] {{\n", step.state_name, key)
    append_indent(b, depth+1)
    fmt.sbprintf(b, "%s[%s] = true\n", step.state_name, key)
}
