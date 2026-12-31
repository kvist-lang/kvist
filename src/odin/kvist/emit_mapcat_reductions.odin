package kvist

import "core:fmt"

// A push source calls the downstream segment with the same state pointer.
// The adapter returns only the accumulator, so the shared stop level also
// carries downstream completion back to the caller of reduce-step.
Mapcat_Expansion :: struct {
    member: ^Operation_Member,
    position: int,
}

has_mapcat :: proc(steps: []Transform_Step) -> bool {
    for step in steps { if step.kind == .Mapcat { return true } }
    return false
}

// Keep native loops for ordinary arrays and Data. Use the same projection
// signatures as distinct-by, including selectors after a change of type.
// Actual callback calls are checked again when emitting the segment.
has_reducible_mapcat :: proc(e: ^Emitter, steps: []Transform_Step, input: string) -> bool {
    if !CORE_COLLECTIONS || !has_mapcat(steps) { return false }
    ty := input
    for step in steps {
        if !transform_changes_value(step.kind) { continue }
        ty = distinct_projection_type(e, step.callback, ty, step.kind)
        if step.kind != .Mapcat || ty == "Data" { continue }
        if item, array := collection_element_type(native_array_type(e, ty)); array {
            ty = item
        } else {
            return ty != "" && transform_reduction_member(e, ty) != nil
        }
    }
    return false
}

// The inner receiver is borrowed during the synchronous reduction. An
// owned field would require an explicit cleanup policy for the receiver.
mapcat_receiver_issue :: proc(e: ^Emitter, fn: ^Proc_Decl, ty: string, span: Span) -> Compile_Error {
    owns := fn.returns.single_ownership == .Owned || type_text_has_managed_lifecycle(e, ty) ||
            fn.owned_result_fields_uncertain || len(fn.owned_result_fields) > 0 || len(fn.owned_result_leaf_fields) > 0
    if !owns && fn.name == "" && len(fn.body) > 0 {
        fields, _, uncertain := proc_decl_infer_owned_result_fields(e, fn)
        defer delete(fields)
        owns = uncertain || len(fields) > 0
    }
    if owns {
        return {message = fmt.tprintf("mapcat needs a borrowed Reducible source. Keep the owner of %s alive outside the transform", extension_display_name(ty)), span = span}
    }
    return {}
}
