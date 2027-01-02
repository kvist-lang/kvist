package kvist

import "core:strings"

// Ordinary Odin groups can expose result types without choosing the
// emitted callee. Only a unique viable member identifies a declaration.
// Both fields borrow from the current emitter, never from another scope.
Overload_Results :: struct {
    member: ^Proc_Decl,
    fields: []Named_Return,
    fixed_inputs: u64, // Parameter slots with static text in every nested field.
}

// Preserve declaration identity through aliases. Two distinct keys can
// have identical storage and still select different overloads.
Nominal_Argument :: struct {
    record: ^Struct_Decl,
    scalar: ^Const_Decl,
}

nominal_argument :: proc(e: ^Emitter, ty: string) -> Nominal_Argument {
    if caller_type_variable(e, ty) { return {} }
    if record, known := find_struct_decl(e, ty); known {
        for field in record.fields {
            if field.is_using { return {} }
        }
        return {record = record}
    }
    name := resolved_zero_type_text(e, ty, preserve_distinct = true)
    if idx, found := e.const_indices[name]; found {
        literal := &e.decls[idx].const_decl
        if literal.is_type_alias && strings.has_prefix(literal.type_alias, "distinct ") &&
           type_name_is_plain_scalar(e, name, 0) {
            return {scalar = literal}
        }
    }
    return {}
}

Result_Argument :: struct {
    nominal: Nominal_Argument,
    shape: Overload_Argument_Shape,
}

result_argument :: proc(e: ^Emitter, arg: CST_Form) -> Result_Argument {
    if (arg.kind not_in bit_set[CST_Form_Kind]{.Symbol, .List, .Number, .String, .Bool}) { return {} }
    if arg.kind == .List && len(arg.items) > 0 && arg.items[0].local_call { return {} }
    ty, known := obvious_form_type(e, arg)
    if !known || caller_type_variable(e, ty) { return {} }
    // Only use the family of an inferred scalar. A declared return
    // type and a map element convey the same evidence as a local.
    if shape := overload_argument_shape(ty); shape != .Unknown { return {shape = shape} }
    return {nominal = nominal_argument(e, ty)}
}

// Exclude disjoint types only. Numeric widths, promoted fields and
// opaque parameters can require conversions that only Odin can rank.
result_argument_excludes :: proc(e: ^Emitter, actual: Result_Argument, ty: string) -> bool {
    if actual == {} { return false }
    if overload_shapes_disagree(actual.shape, ty) { return true }
    expected := nominal_argument(e, ty)
    if actual.shape != .Unknown { return expected.record != nil }
    if actual.nominal != {} && expected != {} { return actual.nominal != expected }
    return actual.nominal.record != nil && (type_text_is_plain_value_scalar(ty) || ty == "string")
}

// Argument adaptation, default expansion and tuple inference share the
// same candidates. Each candidate maps its own parameter positions.
// The caller owns the list and borrows its declarations.
ordinary_overload_candidates :: proc(e: ^Emitter, group: ^Const_Decl, args: []CST_Form, infer_arguments := true) -> (viable: [dynamic]^Proc_Decl) {
    named := first_keyword_arg_tail_start(args)
    arity := len(args)
    if named >= 0 { arity = named + (len(args)-named)/2 }
    actuals: []Result_Argument
    defer delete(actuals)
    candidates: for member in group.overload_members {
        fn, known := find_proc_decl(e, member)
        if !known { delete(viable); return nil }
        if !proc_accepts_positional_arg_count(fn, arity) { continue }
        if named >= 0 && len(fn.params) != arity { delete(viable); return nil }
        if infer_arguments && actuals == nil {
            actuals = make([]Result_Argument, len(args))
            for arg, i in args { actuals[i] = result_argument(e, arg) }
        }
        call := selected_arguments(fn, args, e)
        if call.decl == nil || call.named_start != named { delete(viable); return nil }
        for i in 0..<len(args) {
            if named >= 0 && i >= named && (i-named)%2 == 0 { continue }
            slot, mapped := call_parameter_index(call, i)
            if !mapped { delete(viable); return nil }
            if infer_arguments && result_argument_excludes(e, actuals[i], fn.params[slot].ty) { continue candidates }
        }
        append(&viable, fn)
    }
    return
}

// When arity alone fixes the complete signature, a borrowed slice can
// use the same conversion and lifetime checks as a direct call. Never use
// the conversion itself to rank overloads. Odin still dispatches the group.
overload_input_signature :: proc(e: ^Emitter, name: string, args: []CST_Form) -> ^Proc_Decl {
    group, found := find_overload_decl(e, name)
    if !found || group.operation != nil || group.derived_overload != nil || len(group.extension_members) != 0 { return nil }
    if _, local := lookup_local_type(e, name); local { return nil }
    viable := ordinary_overload_candidates(e, group, args, infer_arguments = false)
    defer delete(viable)
    if len(viable) != 1 { return nil }
    fn := viable[0]
    call := selected_arguments(fn, args, e)
    // Named candidates are already complete. Omitted positional defaults
    // require a selected member and cannot be filled in through the group.
    if call.named_start < 0 && len(args) != len(fn.params) { return nil }
    for arg, i in args {
        slot, mapped := call_parameter_index(call, i)
        if mapped && needs_slice_view(e, arg, fn.params[slot].ty) { return fn }
    }
    return nil
}

// Query the group as emitted. Only a selected direct call can supply a
// Kvist default. A missing argument in an Odin group cannot rely on it.
overload_results :: proc(e: ^Emitter, name: string, args: []CST_Form) -> (decision: Overload_Results) {
    group, found := find_overload_decl(e, name)
    if !found || group.operation != nil || group.derived_overload != nil || len(group.extension_members) != 0 { return {} }
    if _, local := lookup_local_type(e, name); local { return {} }
    viable := ordinary_overload_candidates(e, group, args)
    defer delete(viable)
    named := first_keyword_arg_tail_start(args)
    for fn in viable {
        if named < 0 && len(fn.params) > len(args) {
            for param in fn.params[len(args):] {
                if !default_is_odin_caller_intrinsic(param.default_value) { return {} }
            }
        }
        vars := proc_decl_generic_candidates(fn)
        defer delete(vars)
        if len(vars) != 0 { return {} }
        fields := fn.returns.named[:]
        if len(fields) < 2 { return {} }
        if decision.fields == nil {
            decision = {member = fn, fields = fields}
            continue
        }
        decision.member = nil
        if len(fields) != len(decision.fields) { return {} }
        for field, i in fields {
            if field.ty != decision.fields[i].ty { return {} }
        }
    }
    if decision.member != nil {
        call := selected_arguments(decision.member, args, e)
        for arg, i in args {
            if !arg.fixed_record || arg.kind != .Symbol { continue }
            slot, known := call_parameter_index(call, i)
            if !known || slot >= 64 { continue }
            param := decision.member.params[slot]
            // Embedding a value may transfer the record to the result.
            // The static text proof follows that value across the transfer.
            if param.mutable { continue }
            if ty, ok := obvious_form_type(e, arg); ok && ty == param.ty {
                decision.fixed_inputs |= u64(1) << uint(slot)
            }
        }
    }
    if named >= 0 && decision.member != nil {
        slots := direct_argument_slots(decision.member, args)
        defer delete(slots)
        if len(slots) == 0 { return {} }
    }
    return
}

// Type agreement cannot establish storage provenance. A unique member
// supplies the declaration for the normal per-slot cleanup and borrow
// checks. Records have no implicit field cleanup on a failing try, so a
// nested text field must be proven static on every exit.
overload_result_reader :: proc(e: ^Emitter, decision: Overload_Results, fixed_records: ^u64 = nil) -> ^Proc_Decl {
    if decision.member == nil { return nil }
    proven: u64
    fields := decision.fields
    for field, i in fields[:len(fields)-1] {
        ty := field.ty
        if type_text_is_plain_value(e, ty) || ty == "string" || plain_storage_elements(ty) { continue }
        if _, record := find_struct_decl(e, ty); !record || field.ownership == .Owned { return nil }
        covered, managed, text := result_cleanup_shape(e, ty, allow_handles = true)
        if !covered || managed { return nil }
        if text {
            proof := Result_Path_Proof{e = e, fixed_record = true, seen = make(map[Result_Dependency_Key]bool)}
            defer delete(proof.seen)
            key := Result_Dependency_Key{decl = decision.member, result_index = i, parameters = decision.fixed_inputs}
            if !result_path_proc(&proof, key) { return nil }
            if i < 64 { proven |= u64(1) << uint(i) }
        }
    }
    if fixed_records != nil { fixed_records^ = proven }
    return decision.member
}
