package kvist

import "core:strings"

Result_Projection :: enum { Missing, Unique, Unknown }

// A by-value using field exposes its own fields and can supply its type
// to a call. Neither operation changes the root that owns the backing.
// Count paths, including duplicate paths to the same type, before using
// this evidence for a storage proof. Pointer indirection is not a copy.
result_projection :: proc(e: ^Emitter, ty, field, target: string, depth := 0) -> (string, Result_Projection) {
    if depth > 16 { return "", .Unknown }
    if target != "" && callback_type_texts_equivalent(e, ty, target) { return ty, .Unique }
    record, known := find_struct_decl(e, ty)
    if !known { return "", .Missing }
    if field != "" {
        if direct, found := find_struct_field(record, field); found { return direct.ty, .Unique }
    }
    selected := ""
    for member in record.fields {
        if !member.is_using { continue }
        if strings.has_prefix(member.ty, "^") { return "", .Unknown }
        found, match := result_projection(e, member.ty, field, target, depth+1)
        if match == .Missing { continue }
        if match != .Unique || selected != "" { return "", .Unknown }
        selected = found
    }
    if selected != "" { return selected, .Unique }
    return "", .Missing
}

result_projected_type :: proc(e: ^Emitter, root: string, fields: []string) -> (string, bool) {
    ty := root
    for field in fields {
        member, match := result_projection(e, ty, field, "")
        if match != .Unique { return "", false }
        ty = member
    }
    return ty, true
}

// Only direct calls allow an implicit field projection. Procedure
// values require exact parameter types. Leave all competing conversions,
// defaults and generic candidates to Odin instead of ranking them here.
result_projected_overload :: proc(e: ^Emitter, group: ^Const_Decl, inputs: []string) -> ^Proc_Decl {
    if group.operation != nil || group.derived_overload != nil || len(group.extension_members) != 0 { return nil }
    selected: ^Proc_Decl
    members: for name in group.overload_members {
        fn, found := find_proc_decl(e, name)
        if !found { return nil }
        if !proc_accepts_positional_arg_count(fn, len(inputs)) { continue }
        if len(fn.params) != len(inputs) || len(fn.where_constraints) != 0 { return nil }
        // A generic argument cannot prove selection, but a disjoint
        // concrete parameter still rules out the whole candidate.
        generics := proc_decl_generic_candidates(fn)
        defer delete(generics)
        for input, i in inputs {
            target := fn.params[i].ty
            if strings.contains(target, "$") || generic_param_in_slice(generics[:], target) { continue }
            _, match := result_projection(e, input, "", target)
            if match == .Missing {
                // A missing subrecord excludes a concrete record or scalar.
                // Other conversions (unions, untyped literals) may compete.
                if _, record := find_struct_decl(e, input); !record { return nil }
                if _, record := find_struct_decl(e, target); !record &&
                   !type_text_is_plain_value_scalar(target) && target != "string" { return nil }
                continue members
            }
            if match != .Unique { return nil }
        }
        if len(generics) != 0 || selected != nil { return nil }
        selected = fn
    }
    return selected
}
