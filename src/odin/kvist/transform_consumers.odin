package kvist

import "core:strings"

// The source supplies items through the selected iterator or Reducible
// implementation. Only these primitive forms assign a transform position.
// Slots include the call head at index zero. An absent slot is -1.
Transform_Call_Layout :: struct {
    kind: enum {None, Collect, Append, Fold},
    transform, source, target, reducer: int,
}

transform_consumer_layout :: proc(head: string, count: int) -> Transform_Call_Layout {
    switch head {
    case "into":
        // A type expression can span several forms. A value occupies one.
        if count >= 4 { return {.Collect, count-2, count-1, 1, -1} }
    case "transform-into!":
        if count == 4 { return {.Append, 2, 3, 1, -1} }
    case "transduce":
        if count == 5 { return {.Fold, 1, 4, 3, 2} }
    }
    return {.None, -1, -1, -1, -1}
}

transform_call_layout :: proc(form: CST_Form) -> Transform_Call_Layout {
    if form.kind == .List && len(form.items) > 0 && !form.items[0].local_call {
        return transform_consumer_layout(decl_head_name(form), len(form.items))
    }
    return {.None, -1, -1, -1, -1}
}

// Only a collect operation copies the destination's entries into new
// storage. Appending mutates its target and a reducer controls its initial
// accumulator. A shallow copy says nothing about nested borrows.
transform_copies_argument :: proc(form: CST_Form, index: int) -> bool {
    layout := transform_call_layout(form)
    return layout.kind == .Collect && layout.target == index && layout.transform == index+1
}

// Keep the declared spelling for diagnostics and emitted signatures. Both
// branches return an owned string, including when a local supplied its type.
Transform_Collection_Target :: struct {
    ty: string,
    seeded: bool,
}

transform_collection_target :: proc(
    e: ^Emitter, form: CST_Form, layout: Transform_Call_Layout,
) -> (Transform_Collection_Target, Compile_Error, bool) {
    target := form.items[layout.target]
    if e != nil && layout.transform == layout.target+1 && (target.kind == .List || target.kind == .Symbol) {
        if ty, known := obvious_form_type(e, target); known && type_text_is_dynamic_array(ty) {
            return {strings.clone(ty), true}, {}, true
        }
    }
    ty, next, issue, valid := parse_type_text_from_forms(form.items[:], layout.target)
    if !valid { return {}, issue, false }
    if next != layout.transform {
        delete(ty)
        return {}, {message = "into transform expects output type, transform, and source", span = form.span}, false
    }
    return {ty, false}, {}, true
}
