package kvist

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

type_text_is_string :: proc(text: string) -> bool {
    return text == "string"
}

type_text_can_borrow_return_from_param :: proc(return_ty, param_ty: string) -> bool {
    if return_ty == "Data" {
        return param_ty == "Data"
    }
    if type_text_is_dynamic_array(return_ty) || type_text_is_map(return_ty) {
        return return_ty == param_ty
    }
    if type_text_is_string(return_ty) {
        return type_text_is_string(param_ty)
    }
    if type_text_is_slice_or_fixed_array(return_ty) {
        return type_text_is_slice_or_fixed_array(param_ty) || type_text_is_dynamic_array(param_ty)
    }
    return false
}

borrowed_return_type_text :: proc(e: ^Emitter, returns: Return_Spec) -> (string, bool) {
    if returns.kind == .Single {
        ty := native_array_type(e, returns.single_ty)
        if ty == "Data" || type_text_is_dynamic_array(ty) || type_text_is_map(ty) ||
           type_text_is_string(ty) || type_text_is_slice_or_fixed_array(ty) {
            return ty, true
        }
        return "", false
    }
    if returns.kind == .Named {
        for named in returns.named {
            if named.ty == "Data" ||
               type_text_is_dynamic_array(named.ty) ||
               type_text_is_map(named.ty) ||
               type_text_is_string(named.ty) ||
               type_text_is_slice_or_fixed_array(named.ty) {
                return named.ty, true
            }
        }
    }
    return "", false
}

return_spec_is_owned_result :: proc(returns: Return_Spec) -> bool {
    if returns.kind == .Single {
        return type_text_is_owned_result(returns.single_ty)
    }
    if returns.kind == .Named {
        for named in returns.named {
            if type_text_is_owned_result(named.ty) {
                return true
            }
        }
    }
    return false
}

map_type_parts :: proc(text: string) -> (key, value: string, ok: bool) {
    if !type_text_is_map(text) {
        return "", "", false
    }
    split := strings.index(text, "]")
    if split < 0 || split+1 > len(text) {
        return "", "", false
    }
    return text[4:split], text[split+1:], true
}

number_literal_type :: proc(text: string) -> string {
    // e and E are digits in hexadecimal literals.
    digits := text
    if len(text) > 0 && (text[0] == '-' || text[0] == '+') { digits = text[1:] }
    if strings.has_prefix(digits, "0x") { return "int" }
    for ch in text {
        if ch == '.' || ch == 'e' || ch == 'E' {
            return "f64"
        }
    }
    return "int"
}

infer_homogeneous_items_type :: proc(e: ^Emitter, items: []CST_Form, what: string) -> (string, Compile_Error, bool) {
    if len(items) == 0 {
        return "", Compile_Error{message = fmt.tprintf("cannot infer type for empty %s literal; add a type context or use an explicit constructor", what)}, false
    }
    first_ty, err_first, ok_first := infer_literal_value_type(e, items[0])
    if !ok_first {
        return "", err_first, false
    }
    for item in items[1:] {
        item_ty, err_item, ok_item := infer_literal_value_type(e, item)
        if !ok_item {
            return "", err_item, false
        }
        if item_ty != first_ty {
            return "", Compile_Error{message = fmt.tprintf("%s literal must be homogeneous; saw both %s and %s", what, first_ty, item_ty), span = item.span}, false
        }
    }
    return first_ty, Compile_Error{}, true
}

infer_literal_value_type :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    #partial switch form.kind {
    case .Number:
        return number_literal_type(form.text), Compile_Error{}, true
    case .String, .Regex:
        return "string", Compile_Error{}, true
    case .Bool:
        return "bool", Compile_Error{}, true
    case .Keyword:
        mark_keyword_type(e)
        return "keyword", Compile_Error{}, true
    case .Symbol:
        if ty, ok := lookup_local_type(e, map_name(form.text)); ok {
            return ty, Compile_Error{}, true
        }
        return "", Compile_Error{message = fmt.tprintf("cannot infer literal type from symbol %s", form.text), span = form.span}, false
    case .Vector:
        if len(form.items) == 0 {
            return "", Compile_Error{message = "cannot infer type for empty vector literal; add a type context or use arr/empty", span = form.span}, false
        }
        elem_ty, err_elem, ok_elem := infer_homogeneous_items_type(e, form.items[:], "vector")
        if !ok_elem {
            return "", err_elem, false
        }
        return fmt.tprintf("[dynamic]%s", elem_ty), Compile_Error{}, true
    case .Brace:
        if len(form.items) == 0 {
            return "", Compile_Error{message = "cannot infer type for empty map literal; add a type context or use map/empty", span = form.span}, false
        }
        if len(form.items)%2 != 0 {
            return "", Compile_Error{message = "map literal expects key/value pairs", span = form.span}, false
        }
        key_ty, err_key, ok_key := infer_literal_value_type(e, form.items[0])
        if !ok_key {
            return "", err_key, false
        }
        value_ty, err_value, ok_value := infer_literal_value_type(e, form.items[1])
        if !ok_value {
            return "", err_value, false
        }
        i := 2
        for i < len(form.items) {
            next_key_ty, err_next_key, ok_next_key := infer_literal_value_type(e, form.items[i])
            if !ok_next_key {
                return "", err_next_key, false
            }
            if next_key_ty != key_ty {
                return "", Compile_Error{message = fmt.tprintf("map literal keys must be homogeneous; saw both %s and %s", key_ty, next_key_ty), span = form.items[i].span}, false
            }
            next_value_ty, err_next_value, ok_next_value := infer_literal_value_type(e, form.items[i+1])
            if !ok_next_value {
                return "", err_next_value, false
            }
            if next_value_ty != value_ty {
                return "", Compile_Error{message = fmt.tprintf("map literal values must be homogeneous; saw both %s and %s", value_ty, next_value_ty), span = form.items[i+1].span}, false
            }
            i += 2
        }
        return fmt.tprintf("map[%s]%s", key_ty, value_ty), Compile_Error{}, true
    case .Set:
        if len(form.items) == 0 {
            return "", Compile_Error{message = "cannot infer type for empty set literal; add a type context or use set/empty", span = form.span}, false
        }
        elem_ty, err_elem, ok_elem := infer_homogeneous_items_type(e, form.items[:], "set")
        if !ok_elem {
            return "", err_elem, false
        }
        return fmt.tprintf("map[%s]struct{{}}", elem_ty), Compile_Error{}, true
    case .List:
        if len(form.items) >= 1 && form.items[0].kind == .Symbol {
            head_name := map_name(form.items[0].text)
            if _, ok := find_struct_decl(e, head_name); ok {
                return head_name, Compile_Error{}, true
            }
            if _, ok := find_union_decl(e, head_name); ok {
                return head_name, Compile_Error{}, true
            }
            delete(head_name)
        }
        return "", Compile_Error{message = "cannot infer inline literal type from this expression", span = form.span}, false
    case .Nil:
        return "", Compile_Error{message = "cannot infer literal type from nil", span = form.span}, false
    }
    return "", Compile_Error{message = "unsupported inline literal type inference", span = form.span}, false
}

// An indexed value has the container's declared element type, independent
// of the key expression. Only transparent aliases expose a map's shape.
indexed_value_type :: proc(e: ^Emitter, ty: string) -> (string, bool) {
    if ty == "string" { return "byte", true }
    if elem, ok := collection_element_type(ty); ok { return elem, true }
    if caller_type_variable(e, ty) { return "", false }
    _, value, ok := map_type_parts(resolved_zero_type_text(e, ty, preserve_distinct = true))
    return value, ok
}

indexed_symbol_type :: proc(e: ^Emitter, text: string, span: Span) -> (string, bool) {
    open := strings.index(text, "[")
    if open <= 0 {
        return "", false
    }
    rest := text[open+1:]
    close_rel := strings.index(rest, "]")
    if close_rel < 0 {
        return "", false
    }
    close := open + 1 + close_rel
    base_text := text[:open]
    suffix := text[close+1:]

    base_ty, ok_base_ty := obvious_form_type(e, CST_Form{kind = .Symbol, text = base_text, span = span})
    if !ok_base_ty {
        return "", false
    }

    elem_ty, ok_elem_ty := indexed_value_type(e, base_ty)
    if !ok_elem_ty { return "", false }

    if suffix == "" {
        return elem_ty, true
    }
    if len(suffix) > 1 && suffix[0] == '.' {
        fields, ok_fields := split_field_path_text(suffix[1:])
        if ok_fields {
            defer delete(fields)
            field_ty, _, ok_field_ty := struct_field_type_for_update_path(e, elem_ty, fields[:], "field access", span)
            if ok_field_ty {
                return field_ty, true
            }
        }
    }
    return "", false
}

append_proc_generic_candidates :: proc(values: ^[dynamic]string, text: string) {
    params := generic_type_params_in_text(text)
    defer delete(params)
    for param in params {
        append_unique_text(values, param)
    }
}

proc_decl_generic_candidates :: proc(proc_decl: ^Proc_Decl) -> (values: [dynamic]string) {
    for param in proc_decl.params {
        append_proc_generic_candidates(&values, param.ty)
        if param.ty == "typeid" && strings.has_prefix(param.name, "$") {
            append_unique_text(&values, param.name[1:])
        }
    }
    when CORE_COLLECTIONS {
        for item in proc_decl.protocol_items {
            if item.name != "" { append_unique_text(&values, item.name) }
        }
    }
    #partial switch proc_decl.returns.kind {
    case .Single:
        append_proc_generic_candidates(&values, proc_decl.returns.single_ty)
    case .Named:
        for ret in proc_decl.returns.named {
            append_proc_generic_candidates(&values, ret.ty)
        }
    case:
    }
    return values
}

bind_generic_candidate :: proc(
    names, types: ^[dynamic]string, candidates: []string, expected, actual: string, from_caller := false,
) -> bool {
    name := expected
    if strings.has_prefix(name, "$") {
        name = name[1:]
    }
    if !generic_param_in_slice(candidates, name) {
        return true
    }
    if !from_caller && (actual == name || actual == fmt.tprintf("$%s", name)) {
        return true
    }
    for existing, idx in names^ {
        if existing == name {
            return types^[idx] == actual
        }
    }
    append(names, name)
    append(types, actual)
    return true
}

proc_type_param_types :: proc(ty: string) -> (types: [dynamic]string, ok: bool) {
    params, _, parsed := proc_type_parts(ty)
    if !parsed {
        return types, false
    }
    parts := split_top_level_commas(params)
    defer delete(parts)
    for part in parts {
        trimmed := strings.trim_space(part)
        if trimmed == "" {
            continue
        }
        colon := top_level_colon_index(trimmed)
        if colon >= 0 {
            append(&types, strings.clone(strings.trim_space(trimmed[colon+1:])))
        } else {
            append(&types, strings.clone(trimmed))
        }
    }
    return types, true
}

bind_generic_candidates_from_types :: proc(names, types: ^[dynamic]string, candidates: []string, expected, actual: string) -> bool {
    if !bind_generic_candidate(names, types, candidates, expected, actual) {
        return false
    }

    if strings.has_prefix(expected, "^") && strings.has_prefix(actual, "^") {
        return bind_generic_candidates_from_types(names, types, candidates, expected[1:], actual[1:])
    }

    expected_elem, ok_expected_elem := collection_element_type(expected)
    actual_elem, ok_actual_elem := collection_element_type(actual)
    if ok_expected_elem && ok_actual_elem {
        return bind_generic_candidates_from_types(names, types, candidates, expected_elem, actual_elem)
    }

    if expected_key, expected_value, ok_expected_map := map_type_parts(expected); ok_expected_map {
        if actual_key, actual_value, ok_actual_map := map_type_parts(actual); ok_actual_map {
            return bind_generic_candidates_from_types(names, types, candidates, expected_key, actual_key) &&
                   bind_generic_candidates_from_types(names, types, candidates, expected_value, actual_value)
        }
    }

    expected_params, ok_expected_proc := proc_type_param_types(expected)
    if ok_expected_proc {
        defer delete(expected_params)
        actual_params, ok_actual_proc := proc_type_param_types(actual)
        if ok_actual_proc {
            defer delete(actual_params)
            if len(expected_params) == len(actual_params) {
                for expected_param, idx in expected_params {
                    if !bind_generic_candidates_from_types(names, types, candidates, expected_param, actual_params[idx]) {
                        return false
                    }
                }
            }
        }
        expected_returns, valid := proc_type_return_types(expected)
        defer delete(expected_returns)
        actual_returns, known := proc_type_return_types(actual)
        defer delete(actual_returns)
        if valid && known && len(expected_returns) == len(actual_returns) {
            for result, i in expected_returns {
                if !bind_generic_candidates_from_types(names, types, candidates, result, actual_returns[i]) {
                    return false
                }
            }
        }
    }

    return true
}

bind_proc_callback_generic_candidates :: proc(e: ^Emitter, names, types: ^[dynamic]string, candidates: []string, expected_ty: string, arg: CST_Form) -> bool {
    if !strings.has_prefix(expected_ty, "proc(") {
        return true
    }

    return_ty, ok_return_ty := proc_type_single_return_type(expected_ty)
    if ok_return_ty {
        if actual_return_ty, ok_actual_return_ty := source_callback_return_item_type(e, arg); ok_actual_return_ty {
            if !bind_generic_candidate(names, types, candidates, return_ty, actual_return_ty) {
                return false
            }
        }
    }

    if arg.kind != .Symbol {
        return true
    }
    actual_name := map_name(arg.text)
    actual_decl, ok_actual_decl := find_proc_decl(e, actual_name)
    if !ok_actual_decl || len(actual_decl.params) == 0 {
        return true
    }
    open := strings.index(expected_ty, "(")
    close := strings.index(expected_ty, ")")
    if open < 0 || close <= open+1 {
        return true
    }
    expected_param_ty := strings.trim_space(expected_ty[open+1:close])
    return bind_generic_candidate(names, types, candidates, expected_param_ty, actual_decl.params[0].ty)
}

proc_decl_obvious_call_return_type :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form) -> (string, bool) {
    if proc_decl.returns.kind != .Single {
        return "", false
    }

    names, types, ok_bindings := proc_decl_call_type_bindings(e, proc_decl, args)
    if !ok_bindings {
        return "", false
    }
    defer delete(names)
    defer delete(types)

    result := specialize_return_spec(e, proc_decl.returns, names[:], types[:])
    return result.single_ty, result.kind == .Single
}

// Use the same declaration for argument context, generic inference, callback
// specialization and ownership. A name alone is insufficient for an overload.
resolve_call_with_args :: proc(e: ^Emitter, head: string, args: []CST_Form) -> (string, ^Proc_Decl, bool) {
    name, decl, _ := resolve_source_call(e, head, args)
    return name, decl, decl != nil
}

Collection_Shape :: enum { Unknown, Data, Array }

collection_shape :: proc(e: ^Emitter, ty: string) -> Collection_Shape {
    if type_text_is_managed_value(e, ty) { return .Data }
    if type_text_is_slice_or_fixed_array(ty) || type_text_is_dynamic_array(ty) { return .Array }
    return .Unknown
}

// The second result distinguishes a statically selected call from a
// candidate used only for inference while Odin resolves the overload.
resolve_overload_member :: proc(e: ^Emitter, name: string, args: []CST_Form, issue: ^string = nil) -> (^Proc_Decl, bool) {
    group, found := find_overload_decl(e, name)
    if !found || first_keyword_arg_tail_start(args) >= 0 { return nil, false }
    if _, shadowed := lookup_local_type(e, name); shadowed { return nil, false }
    when CORE_COLLECTIONS {
        if derived := group.derived_overload; derived != nil {
            when EXPERIMENTAL_EXTENSIONS {
                if len(derived.receivers) > 1 {
                    selected, _ := multi_receiver_member(e, group, args)
                    return selected, selected != nil
                }
            }
            idx := derived.receivers[0].index
            if idx >= len(args) { return nil, false }
            if ty, known := obvious_form_type(e, args[idx]); known {
                if concrete := derived_overload_member(e, group, ty); concrete != nil { return concrete, true }
            }
            return find_proc_decl(e, derived.generic)
        }
        if group.operation != nil {
            if len(args) != len(group.operation.params) { return nil, false }
            receiver := args[group.operation.receiver_index]
            if receiver.kind == .Vector || receiver.kind == .Brace || receiver.kind == .Set { return nil, false }
            if ty, known := obvious_form_type(e, receiver); known {
                member, external := operation_member_for_type(e, group, ty)
                // The contract selected exactly one receiver. A direct
                // reference also lets the linker see the chosen operation.
                if member != nil && !external {
                    _, shadowed := lookup_local_type(e, member.name)
                    return member, !shadowed
                }
                return member, external
            }
            return nil, false
        }
        if len(group.extension_members) > 0 && len(args) > 0 {
            receiver := args[len(args)-1]
            if receiver.kind != .Vector && receiver.kind != .Brace && receiver.kind != .Set {
                if ty, known := obvious_form_type(e, receiver); known {
                    if impl := extension_for_type(e, group, ty, len(args)); impl != nil { return impl, true }
                }
            }
        }
        if member := native_array_writer(e, group, args); member != nil {
            return member, true
        }
    }
    if member := collection_overload_member(e, group, args); member != nil {
        return member, false
    }
    member := default_overload_member(e, name, args, issue)
    return member, member != nil
}

// Ordinary defaults are expanded at the call site. Odin sees only the full
// signature, so it cannot choose a shorter call that needs a Kvist default.
// Resolve explicit and omitted arguments together so that the ownership
// pass sees the same declaration. Never rank conversions or opaque types.
default_overload_member :: proc(e: ^Emitter, name: string, args: []CST_Form, issue: ^string = nil) -> ^Proc_Decl {
    group, known := find_overload_decl(e, name)
    if !known || group.operation != nil || group.derived_overload != nil ||
       len(group.extension_members) != 0 || first_keyword_arg_tail_start(args) >= 0 { return nil }
    if _, shadowed := lookup_local_type(e, name); shadowed { return nil }

    // Most groups have no defaults. Avoid inspecting argument types there
    // and when arity alone decides the call.
    n := len(args)
    count := 0
    defaults := false
    for member in group.overload_members {
        decl, found := find_proc_decl(e, member)
        if !found { return nil }
        if !proc_accepts_positional_arg_count(decl, n) { continue }
        count += 1
        for param in decl.params {
            if param.has_default && !default_is_odin_caller_intrinsic(param.default_value) {
                defaults = true
                break
            }
        }
    }
    if !defaults { return nil }
    actuals: []Overload_Argument_Shape
    if count > 1 {
        actuals = make([]Overload_Argument_Shape, n)
        for arg, i in args {
            if ty, known := obvious_form_type(e, arg); known { actuals[i] = overload_argument_shape(ty) }
        }
    }
    defer delete(actuals)

    candidate: ^Proc_Decl
    ambiguous, complete := false, false
    members: for member in group.overload_members {
        decl, _ := find_proc_decl(e, member)
        if !proc_accepts_positional_arg_count(decl, n) { continue }
        for shape, i in actuals {
            if overload_shapes_disagree(shape, decl.params[i].ty) { continue members }
        }
        if len(decl.params) == n { complete = true }
        if candidate != nil { ambiguous = true }
        candidate = decl
    }
    if candidate == nil || len(candidate.params) == 0 || !candidate.params[len(candidate.params)-1].has_default {
        return nil
    }
    _, shadowed := lookup_local_type(e, candidate.name)
    if ambiguous || shadowed {
        // A complete call is still available for Odin's overload resolver.
        if !complete && issue != nil {
            if ambiguous {
                issue^ = fmt.tprintf("ambiguous defaults for overload %s. Supply the missing arguments or call a member directly", name)
            } else {
                issue^ = fmt.tprintf("cannot apply defaults for overload %s because %s is shadowed. Supply the missing arguments", name, candidate.name)
            }
        }
        return nil
    }
    return candidate
}

Overload_Argument_Shape :: enum { Unknown, Number, String, Boolean, Procedure }

overload_argument_shape :: proc(ty: string) -> Overload_Argument_Shape {
    if is_numeric_scalar_type(ty) { return .Number }
    if ty == "string" { return .String }
    if ty == "bool" { return .Boolean }
    if type_text_is_proc(ty) { return .Procedure }
    return .Unknown
}

// Only exclude disjoint families. Two numeric candidates can both
// accept a literal, and an opaque parameter may accept any shape.
overload_shapes_disagree :: proc(actual: Overload_Argument_Shape, parameter: string) -> bool {
    if actual == .Unknown { return false }
    expected := overload_argument_shape(parameter)
    return expected != .Unknown && actual != expected
}

// A string can carry a borrow, so keep the overload for ownership
// analysis. Once arguments are emitted we can safely spell the only
// viable overload without changing how the arguments were passed.
emitted_array_writer :: proc(e: ^Emitter, name: string, args: []CST_Form) -> ^Proc_Decl {
    if len(args) != 2 { return nil }
    group, found := find_overload_decl(e, name)
    if !found || group.operation != nil || group.derived_overload != nil { return nil }
    if _, local := lookup_local_type(e, name); local { return nil }
    return native_array_writer(e, group, args, spelling_only = true)
}

// A pointer to a dynamic array fixes the element type. In the two-member
// overload (^[dynamic]$T, T) / (^[dynamic]Data, Data), a known native
// destination excludes the retaining Data implementation. Keep the group
// for aliases, generic callers and anything requiring an implicit conversion.
native_array_writer :: proc(e: ^Emitter, group: ^Const_Decl, args: []CST_Form, spelling_only := false) -> ^Proc_Decl {
    if len(args) != 2 || len(group.overload_members) != 2 || len(group.extension_members) != 0 ||
       args[0].kind != .Symbol || args[1].kind != .Symbol { return nil }
    dst_name := map_name(args[0].text)
    defer delete(dst_name)
    dst, bound := lookup_local_type(e, dst_name)
    prefix :: "^[dynamic]"
    if !bound || !strings.has_prefix(dst, prefix) { return nil }
    elem := dst[len(prefix):]
    value_name := map_name(args[1].text)
    defer delete(value_name)
    value, local := lookup_local_type(e, value_name)
    // append transfers its input in the generic declaration. Only select
    // it here when copying a value carries no ownership or borrow.
    if !local || elem != value { return nil }
    if !type_text_is_plain_value(e, elem) && !(spelling_only && elem == "string") { return nil }
    generic: ^Proc_Decl
    for name in group.overload_members {
        decl, found := find_proc_decl(e, name)
        if !found || len(decl.params) != 2 || decl.returns.kind != .None ||
           len(decl.where_constraints) != 0 { return nil }
        a, b := decl.params[0].ty, decl.params[1].ty
        if a == "^[dynamic]Data" && b == "Data" { continue }
        if generic != nil || !strings.has_prefix(a, "^[dynamic]$") || a[len(prefix)+1:] != b { return nil }
        if _, shadowed := lookup_local_type(e, name); shadowed { return nil }
        generic = decl
    }
    return generic
}

// One positional argument must distinguish Data from every native array
// candidate (or vice versa). Never rank generic, opaque or same-shape
// alternatives. Bare literals need context and cannot provide that proof.
collection_overload_member :: proc(e: ^Emitter, group: ^Const_Decl, args: []CST_Form) -> ^Proc_Decl {
    for arg, i in args {
        if arg.kind == .Vector || arg.kind == .Brace || arg.kind == .Set { continue }
        candidates: [Collection_Shape]^Proc_Decl
        counts: [Collection_Shape]int
        for member in group.overload_members {
            decl, known := find_proc_decl(e, member)
            if !known { return nil }
            if !proc_accepts_positional_arg_count(decl, len(args)) { continue }
            shape := collection_shape(e, decl.params[i].ty)
            counts[shape] += 1
            candidates[shape] = decl
        }
        if counts[.Unknown] != 0 || counts[.Data] == 0 || counts[.Array] == 0 { continue }
        if actual, known := obvious_form_type(e, arg); known {
            shape := collection_shape(e, actual)
            if counts[shape] == 1 { return candidates[shape] }
        }
    }
    return nil
}

// A concrete struct without promoted fields cannot be a different
// struct or a scalar. Opaque types and generic parameters may still
// match. This filter never ranks implicit conversions.
Binding_Argument :: struct {
    record: ^Struct_Decl,
    shape: Overload_Argument_Shape,
}

binding_argument :: proc(e: ^Emitter, arg: CST_Form) -> Binding_Argument {
    if (arg.kind not_in bit_set[CST_Form_Kind]{.Symbol, .List, .Number, .String, .Bool}) { return {} }
    if arg.kind == .List && len(arg.items) > 0 && arg.items[0].local_call { return {} }
    ty, known := obvious_form_type(e, arg)
    if !known || caller_type_variable(e, ty) { return {} }
    // Indexing a known container fixes the element type even when the
    // key is a call. Other calls may depend on contextual overload selection.
    indexed := len(arg.items) == 3 && is_symbol(arg.items[0], "__kvist_index") && arg.items[1].kind == .Symbol
    if arg.kind != .List || indexed {
        if shape := overload_argument_shape(ty); shape != .Unknown { return {shape = shape} }
    }
    return {record = nominal_argument(e, ty).record}
}

// Destructuring fixes the result count. For try, require agreement on
// arity as well as types. Odin still selects the member. Matching result
// types alone say nothing about which arguments it borrows or consumes.
overload_binding_results :: proc(e: ^Emitter, name: string, call: CST_Form, count := 0) -> []Named_Return {
    if count == 1 || call.items[0].local_call { return nil }
    group, found := find_overload_decl(e, name)
    if !found || group.operation != nil || group.derived_overload != nil || len(group.extension_members) != 0 { return nil }
    if _, local := lookup_local_type(e, name); local { return nil }
    args := call.items[1:]
    if first_keyword_arg_tail_start(args) >= 0 { return nil }
    actuals: []Binding_Argument
    defer delete(actuals)
    common: []Named_Return
    candidates: for member in group.overload_members {
        fn, known := find_proc_decl(e, member)
        if !known { return nil }
        if !proc_accepts_positional_arg_count(fn, len(args)) { continue }
        if count != 0 && len(fn.returns.named) != count { continue }
        vars := proc_decl_generic_candidates(fn)
        defer delete(vars)
        if len(vars) != 0 { return nil }
        if actuals == nil {
            actuals = make([]Binding_Argument, len(args))
            for arg, i in args { actuals[i] = binding_argument(e, arg) }
        }
        for actual, i in actuals {
            expected := fn.params[i].ty
            if overload_shapes_disagree(actual.shape, expected) { continue candidates }
            // A known argument shape excludes an ordinary record.
            // Opaque types and records with promoted fields stay viable.
            if actual.shape != .Unknown && nominal_argument(e, expected).record != nil { continue candidates }
            if actual.record == nil { continue }
            if other, concrete := find_struct_decl(e, expected); concrete {
                if other != actual.record { continue candidates }
            } else if type_text_is_plain_value_scalar(expected) || expected == "string" {
                continue candidates
            }
        }
        if len(fn.returns.named) < 2 { return nil }
        if common == nil {
            common = fn.returns.named[:]
            continue
        }
        if len(fn.returns.named) != len(common) { return nil }
        for result, i in common {
            if result.ty != fn.returns.named[i].ty { return nil }
        }
    }
    return common
}

overload_obvious_call_return_type :: proc(e: ^Emitter, overload_name: string, args: []CST_Form) -> (string, bool) {
    overload_decl, ok_overload := find_overload_decl(e, overload_name)
    if !ok_overload {
        return "", false
    }
    selected := ""
    for member in overload_decl.overload_members {
        proc_decl, ok_proc := find_proc_decl(e, member)
        if !ok_proc || !proc_accepts_positional_arg_count(proc_decl, len(args)) {
            continue
        }
        return_ty, ok_return_ty := proc_decl_obvious_call_return_type(e, proc_decl, args)
        if !ok_return_ty {
            return "", false
        }
        if selected == "" {
            selected = return_ty
        } else if selected != return_ty {
            delete(return_ty)
            delete(selected)
            return "", false
        } else {
            delete(return_ty)
        }
    }
    return selected, selected != ""
}

// Caller-scoped type variables are values of an outer generic declaration.
// They can have the same spelling as a type parameter of the selected callee.
caller_type_variable :: proc(e: ^Emitter, ty: string) -> bool {
    if e == nil || ty == "" || !type_identifier_start(ty[0]) { return false }
    for local in e.local_types {
        if local.ty == "typeid" && extension_type_name(local.name) == ty { return true }
        if !strings.contains(local.ty, "$") { continue }
        params := generic_type_params_in_text(local.ty)
        defer delete(params)
        if generic_param_in_slice(params[:], ty) { return true }
    }
    return false
}

// Protocol selection still needs its concrete receiver and associated item.
// Only an independent parameter may keep its binder after specialization.
independent_mapping_parameter :: proc(fn: ^Proc_Decl, name: string) -> bool {
    for item in fn.protocol_items {
        if item.name == name || extension_type_name(fn.params[item.index].ty) == name { return false }
    }
    for req in fn.mapping_requirements {
        if req.receiver == name { return false }
    }
    return true
}

proc_decl_call_type_bindings :: proc(
    e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form,
    callback_issue: ^Compile_Error = nil, forwarded: ^[dynamic]string = nil,
) -> (names: [dynamic]string, types: [dynamic]string, ok: bool) {
    candidates := proc_decl_generic_candidates(proc_decl)
    defer delete(candidates)
    if len(candidates) == 0 {
        return names, types, true
    }

    if slot := direct_return_argument_slot(e, proc_decl, args); slot != 0 {
        ty, known := obvious_form_type(e, args[slot-1])
        if !known { return names, types, false }
        bound := bind_generic_candidate(&names, &types, candidates[:], proc_decl.params[0].ty, ty)
        return names, types, bound && len(names) == 1
    }
    actuals := make([]CST_Form, len(proc_decl.params))
    provided := make([]bool, len(proc_decl.params))
    defer delete(actuals)
    defer delete(provided)
    call := selected_arguments(proc_decl, args, e)
    if call.decl == nil { return names, types, false }
    for arg, index in args {
        if slot, known := call_parameter_index(call, index); known {
            actuals[slot] = arg
            provided[slot] = true
        }
    }
    // Infer callback input types from the data arguments first. A mismatched
    // callback must be checked against that signature, not erase it through
    // a conflicting inference and leave the call unchecked.
    // A contextual literal in a bare T slot can take a Data type established
    // by another argument, in either order. Keep typed expressions, arrays
    // and callback signatures subject to the usual exact binding checks.
    Pass :: enum { Values, Literals, Callbacks }
    for pass in Pass {
        parameters: for slot in 0..<len(proc_decl.params) {
            idx := slot
            when CORE_COLLECTIONS {
                if pass == .Callbacks && len(proc_decl.protocol_items) > 0 {
                    idx = next_protocol_callback(proc_decl.params[:], provided, candidates[:], names[:])
                    if idx < 0 { break }
                }
            }
            if !provided[idx] { continue }
            param := proc_decl.params[idx]
            if type_text_is_proc(param.ty) {
                if pass != .Callbacks { continue }
                provided[idx] = false
            } else {
                literal := actuals[idx].kind in bit_set[CST_Form_Kind]{.Number, .String, .Keyword, .Bool, .Nil, .Vector, .Brace, .Set}
                if pass != (.Literals if literal else .Values) { continue }
            }
            if pass == .Literals {
                name := strings.trim_prefix(param.ty, "$")
                for existing, i in names {
                    if existing == name && type_text_is_managed_value(e, types[i]) {
                        continue parameters
                    }
                }
            }
            if param.ty == "typeid" && strings.has_prefix(param.name, "$") {
                if actual_ty, _, known := parse_type_text(actuals[idx]); known {
                    if !bind_generic_candidate(&names, &types, candidates[:], param.name, actual_ty) {
                        delete(actual_ty)
                        return names, types, false
                    }
                    // Type bindings borrow from the compile arena, like the
                    // inferred types returned by obvious_form_type.
                }
                continue
            }
            remaining: [dynamic]string
            for candidate in candidates {
                if pass != .Callbacks || !generic_param_in_slice(names[:], candidate) {
                    append(&remaining, candidate)
                }
            }
            when CORE_COLLECTIONS {
                if pass == .Callbacks && len(proc_decl.mapping_requirements) > 0 {
                    resolved := false
                    for req in proc_decl.mapping_requirements {
                        if req.callback_index != idx { continue }
                        mapping, _ := forwarded_mapping(e, proc_decl, args, req, actuals[idx].span)
                        if mapping.output == "" { continue }
                        signature := fmt.tprintf("proc(%s) -> %s", mapping.inputs, mapping.output)
                        if !bind_generic_candidates_from_types(&names, &types, remaining[:], param.ty, signature) {
                            delete(remaining)
                            return names, types, false
                        }
                        resolved = true
                    }
                    if len(proc_decl.protocol_items) > 0 && !resolved {
                        mapping, _ := protocol_item_callback(e, proc_decl, names[:], types[:], idx, actuals[idx], unbound = remaining[:])
                        if mapping.output != "" {
                            signature := fmt.tprintf("proc(%s) -> %s", mapping.inputs, mapping.output)
                            if !bind_generic_candidates_from_types(&names, &types, remaining[:], param.ty, signature) {
                                delete(remaining)
                                return names, types, false
                            }
                            resolved = true
                        }
                    }
                    // A callback used inside another reducer has no direct
                    // operation requirement. Its literal can still bind T.
                    if !resolved && decl_head_name(actuals[idx]) == "fn" {
                        if lit, _, valid := parse_callback_literal(e, actuals[idx]); valid {
                            if !bind_generic_candidates_from_types(&names, &types, remaining[:], param.ty, proc_literal_type_text(lit)) {
                                delete(remaining)
                                return names, types, false
                            }
                            resolved = true
                        }
                    }
                    if resolved {
                        delete(remaining)
                        continue
                    }
                }
                if pass == .Callbacks && idx == 0 && call.named_start < 0 {
                    mapping, _ := mapping_callback(e, proc_decl, args)
                    if mapping.output != "" {
                        result, _ := proc_type_single_return_type(param.ty)
                        bound := bind_generic_candidate(&names, &types, remaining[:], result, mapping.output)
                        delete(remaining)
                        if !bound { return names, types, false }
                        continue
                    }
                }
            }
            when STATIC_PROTOCOLS {
                if pass == .Callbacks {
                    mapping, issue := contextual_unary_callback(e, param, actuals[idx], names[:], types[:])
                    if issue.message != "" {
                        if callback_issue != nil { callback_issue^ = issue }
                        delete(remaining)
                        return names, types, false
                    }
                    if mapping.output != "" {
                        result, _ := proc_type_single_return_type(param.ty)
                        bound := bind_generic_candidate(&names, &types, remaining[:], result, mapping.output)
                        delete(remaining)
                        if !bound { return names, types, false }
                        continue
                    }
                }
            }
            if pass == .Callbacks && !bind_proc_callback_generic_candidates(e, &names, &types, remaining[:], param.ty, actuals[idx]) {
                delete(remaining)
                return names, types, false
            }
            if actual_ty, ok_actual_ty := obvious_form_type(e, actuals[idx]); ok_actual_ty {
                when EXPERIMENTAL_EXTENSIONS {
                    // Odin normally binds the length. A procedure with a
                    // protocol input needs its concrete body in Kvist first.
                    if len(proc_decl.protocol_items) > 0 && type_text_is_fixed_array(actual_ty) {
                        if _, fixed := derived_array_element(param.ty); fixed {
                            length := param.ty[1:strings.index_byte(param.ty, ']')]
                            close := strings.index_byte(actual_ty, ']')
                            if close <= 1 || !bind_generic_candidate(&names, &types, candidates[:], length, actual_ty[1:close]) {
                                delete(remaining)
                                return names, types, false
                            }
                        }
                    }
                }
                when CORE_COLLECTIONS {
                    name := extension_type_name(param.ty)
                    outer := extension_type_name(actual_ty)
                    if pass == .Values && len(proc_decl.protocol_items) > 0 && generic_param_in_slice(candidates[:], name) &&
                       independent_mapping_parameter(proc_decl, name) && caller_type_variable(e, outer) {
                        delete(remaining)
                        if !bind_generic_candidate(&names, &types, candidates[:], name, outer, from_caller = true) {
                            return names, types, false
                        }
                        if forwarded != nil { append_unique_text(forwarded, name) }
                        continue
                    }
                    for &item in proc_decl.protocol_items {
                        if item.index != idx { continue }
                        element, known := protocol_item_type(e, &item, actual_ty)
                        if !known || (item.name != "" && !bind_generic_candidate(&names, &types, candidates[:], item.name, element)) {
                            delete(remaining)
                            return names, types, false
                        }
                    }
                }
                if !bind_generic_candidates_from_types(&names, &types, remaining[:], param.ty, actual_ty) {
                    delete(remaining)
                    return names, types, false
                }
            }
            delete(remaining)
        }
    }

    for candidate in candidates {
        if !generic_param_in_slice(names[:], candidate) &&
           (type_text_mentions_generic_param(proc_decl.returns.single_ty, candidate) || strings.contains(proc_decl.returns.single_ty, candidate)) {
            return names, types, false
        }
    }

    return names, types, true
}

specialize_params :: proc(params: []Param, names, types: []string) -> (out: [dynamic]Param) {
    for param in params {
        specialized := param
        specialized.ty = substitute_type_names(param.ty, names, types)
        if param.has_default && form_is_zero_call(param.default_value) {
            specialized.default_value = specialize_zero_default(param.default_value, names, types)
        }
        append(&out, specialized)
    }
    return out
}

specialize_return_spec :: proc(e: ^Emitter, returns: Return_Spec, names, types: []string) -> Return_Spec {
    specialized := returns
    #partial switch returns.kind {
    case .Single:
        when CORE_COLLECTIONS {
            if returns.associated != nil {
                specialized.single_ty = associated_result_type(e, returns.associated, names, types)
                if specialized.single_ty == "" { return {} }
                specialized.associated = nil
                return specialized
            }
        }
        specialized.single_ty = substitute_type_names(returns.single_ty, names, types)
    case .Named:
        named: [dynamic]Named_Return
        for ret in returns.named {
            append(&named, Named_Return{
                name = ret.name,
                ty = substitute_type_names(ret.ty, names, types),
                ownership = ret.ownership,
            })
        }
        specialized.named = named
    case:
    }
    return specialized
}

proc_decl_specialized_signature_for_args :: proc(e: ^Emitter, proc_decl: ^Proc_Decl, args: []CST_Form, callback_issue: ^Compile_Error = nil) -> (params: [dynamic]Param, returns: Return_Spec, ok: bool) {
    names, types, ok_bindings := proc_decl_call_type_bindings(e, proc_decl, args, callback_issue)
    defer delete(names)
    defer delete(types)
    if !ok_bindings {
        return params, returns, false
    }
    if len(names) == 0 {
        for param in proc_decl.params {
            append(&params, param)
        }
        return params, proc_decl.returns, true
    }
    result := specialize_return_spec(e, proc_decl.returns, names[:], types[:])
    if result.kind != proc_decl.returns.kind { return params, returns, false }
    return specialize_params(proc_decl.params[:], names[:], types[:]), result, true
}

// Keep the spelling of declarations, including distinct types. Collection
// operations and cleanup work on the shape of a transparent array alias.
native_array_type :: proc(e: ^Emitter, ty: string) -> string {
    if e == nil || ty == "" || !type_identifier_start(ty[0]) { return ty }
    ensure_emitter_indexes(e)
    if _, found := e.const_indices[ty]; !found { return ty }
    resolved := resolved_zero_type_text(e, ty, preserve_distinct = true)
    if type_text_is_dynamic_array(resolved) || type_text_is_slice(resolved) || type_text_is_fixed_array(resolved) {
        return resolved
    }
    return ty
}

obvious_form_type :: proc(e: ^Emitter, form: CST_Form) -> (string, bool) {
    ty, known := obvious_form_type_unresolved(e, form)
    return native_array_type(e, ty), known
}

obvious_form_type_unresolved :: proc(e: ^Emitter, form: CST_Form) -> (string, bool) {
    // Core macros lower type-obvious intrinsics such as count and casts to
    // odin-call. Preserve that result information so an enclosing block can
    // infer its IIFE return type without requiring an annotation from outside.
    if form.kind == .List && len(form.items) >= 2 &&
       is_symbol(form.items[0], "odin-call") &&
       form.items[1].kind == .String {
        callee := unquote_string(form.items[1].text)
        switch callee {
        case "len", "cap", "size_of", "align_of":
            delete(callee)
            return "int", true
        case "offset_of":
            delete(callee)
            return "uintptr", true
        case "float":
            delete(callee)
            return "f64", true
        case "char":
            delete(callee)
            return "rune", true
        case "bool", "int", "i8", "i16", "i32", "i64", "i128",
             "uint", "u8", "u16", "u32", "u64", "u128",
             "uintptr", "rune", "byte",
             "f16", "f32", "f64", "complex32", "complex64", "complex128",
             "string", "cstring", "rawptr", "any", "keyword":
            delete(callee)
            return form.items[1].text[1:len(form.items[1].text)-1], true
        }
        delete(callee)
    }
    if form.kind == .List && len(form.items) == 3 && is_symbol(form.items[0], "__kvist_index") {
        target_ty, ok_target_ty := obvious_form_type(e, form.items[1])
        if !ok_target_ty {
            return "", false
        }
        return indexed_value_type(e, target_ty)
    }
    if form.kind == .List && len(form.items) == 2 &&
       (is_symbol(form.items[0], "addr") ||
        is_symbol(form.items[0], "deref") ||
        is_symbol(form.items[0], "^")) {
        target_ty, ok_target_ty := obvious_form_type(e, form.items[1])
        if !ok_target_ty {
            return "", false
        }
        if is_symbol(form.items[0], "addr") {
            return fmt.tprintf("^%s", target_ty), true
        }
        if len(target_ty) > 1 && target_ty[0] == '^' {
            return target_ty[1:], true
        }
        return "", false
    }
    if target_form, fields, field_span, ok_place := field_path_place_parts(form); ok_place {
        target_ty, ok_target_ty := obvious_form_type(e, target_form)
        if !ok_target_ty {
            // A qualified enum value can supply the type of a block's
            // final expression, including the guarded tail of a case.
            // A known local receiver still goes through field lookup.
            if form.kind == .Symbol && len(fields) == 1 {
                name := map_name(target_form.text)
                if enum_decl, found := case_enum_decl(e, name); found && !case_type_shadowed(e, name) {
                    for variant in enum_decl.variants {
                        if variant.name == fields[0] { return name, true }
                    }
                }
                delete(name)
            }
            return "", false
        }
        ty, _, ok_ty := struct_field_type_for_update_path(e, target_ty, fields[:], "field access", field_span)
        return ty, ok_ty
    }
    if form.kind == .Symbol {
        if len(form.text) > 1 && form.text[0] == '&' {
            if ty, ok := lookup_local_type(e, map_name(form.text[1:])); ok {
                return fmt.tprintf("^%s", ty), true
            }
        }
        if ty, ok := known_form_type(e, form); ok {
            return ty, true
        }
        if symbol_is_simple_deref_suffix(form.text) {
            if ty, ok := lookup_local_type(e, map_name(form.text[:len(form.text)-1])); ok && len(ty) > 0 && ty[0] == '^' {
                return ty[1:], true
            }
            return "", false
        }
        if ty, ok := indexed_symbol_type(e, form.text, form.span); ok {
            return ty, true
        }
        name := map_name(form.text)
        if ty, ok := lookup_local_type(e, name); ok {
            return ty, true
        }
        if ty, known := procedure_symbol_value_type(e, name); known {
            return ty, true
        }
        for result_ty, result_idx in e.repl_recent_result_types {
            if name == fmt.tprintf("kvist_repl_star_%d", result_idx+1) {
                return result_ty, true
            }
        }
        ensure_emitter_indexes(e)
        if idx, found := e.const_indices[name]; found {
            decl := &e.decls[idx]
            if decl.const_decl.has_ty {
                return decl.const_decl.ty, true
            }
            if decl.const_decl.value.kind == .List &&
               len(decl.const_decl.value.items) == 2 &&
               is_symbol(decl.const_decl.value.items[0], "quote") {
                return "Data", true
            }
            // An unannotated static `def` still has the type of its literal
            // initializer. This matters when the symbol appears inside a
            // contextually-Data collection: the value must be lifted rather
            // than emitted as a native value in an Odin []Data literal.
            if ty, _, ok_ty := infer_literal_value_type(e, decl.const_decl.value); ok_ty {
                return ty, true
            }
        }
        if idx, found := e.decl_indices[name]; found &&
           e.decls[idx].kind == .Var && e.decls[idx].var_decl.has_ty {
            ty := e.decls[idx].var_decl.ty
            if name_in_list(e.repl_var_names, name) { return ty, true }
            // A case on a typed package variable takes a snapshot in a let.
            // Local bindings have already had first choice above.
            when EXHAUSTIVE_CASE {
                if _, enum_known := case_enum_decl(e, ty); enum_known {
                    return ty, true
                }
            }
        }
        return "", false
    }
    if form.kind == .Number || form.kind == .String || form.kind == .Regex || form.kind == .Bool || form.kind == .Keyword {
        if ty, _, ok := infer_literal_value_type(e, form); ok {
            return ty, true
        }
    }
    if form.kind == .List && len(form.items) >= 2 && len(form.items) <= 3 {
        if form.items[0].kind == .Keyword {
            return "Data", true
        }
        if form.items[0].kind == .Symbol {
            if head_ty, ok_head_ty := obvious_form_type(e, form.items[0]); ok_head_ty && head_ty == "Data" {
                return "Data", true
            }
        }
    }
    if form.kind == .List && len(form.items) >= 1 && form.items[0].kind == .Symbol {
        head_name := map_name(form.items[0].text)
        if len(form.items) == 2 && form.items[1].kind == .Vector && !form.items[0].local_call &&
           type_text_is_dynamic_array(native_array_type(e, head_name)) {
            return head_name, true
        }
        if _, ok := find_struct_decl(e, head_name); ok {
            return head_name, true
        }
        if _, ok := find_union_decl(e, head_name); ok {
            return head_name, true
        }
        when EXHAUSTIVE_CASE {
            // An explicit enum conversion has the type named at the call,
            // unless a local function shadows the type.
            if len(form.items) == 2 && !form.items[0].local_call {
                if _, found := case_enum_decl(e, head_name); found {
                    if _, local := lookup_local_type(e, head_name); !local {
                        return head_name, true
                    }
                }
            }
        }
        delete(head_name)
    }
    if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
        if len(form.items) == 2 &&
           (form.items[1].kind == .Vector ||
            form.items[1].kind == .Brace ||
            form.items[1].kind == .Set) &&
           (strings.has_prefix(form.items[0].text, "[") ||
            strings.has_prefix(form.items[0].text, "map[")) {
            if literal_ty, _, ok_literal_ty := parse_type_text(form.items[0]); ok_literal_ty {
                return literal_ty, true
            }
        }
        // Scalar conversion forms are also type-producing expressions. Keep
        // their obvious type so a surrounding block-expression IIFE can
        // capture the converted local with an explicit parameter type.
        if len(form.items) == 2 {
            conversion_ty := normalize_surface_type_symbol(form.items[0].text)
            if type_text_is_builtin_odin_scalar(conversion_ty) {
                return conversion_ty, true
            }
        }
        if is_symbol(form.items[0], "quote") && len(form.items) == 2 {
            return "Data", true
        }
        if is_symbol(form.items[0], "quasiquote") && len(form.items) == 2 {
            return "Data", true
        }
        if is_symbol(form.items[0], "Data") && len(form.items) == 2 {
            return "Data", true
        }
        if is_symbol(form.items[0], "type") && len(form.items) == 2 {
            return "keyword", true
        }
        if is_symbol(form.items[0], "make") && len(form.items) >= 2 {
            ty, _, ok_ty := parse_type_text(form.items[1])
            return ty, ok_ty
        }
        if is_symbol(form.items[0], "zero") && len(form.items) >= 2 {
            ty, next, _, ok := parse_type_text_from_forms(form.items[:], 1)
            return ty, ok && next == len(form.items)
        }
        if is_symbol(form.items[0], "zero-of") && len(form.items) == 2 {
            return obvious_form_type(e, form.items[1])
        }
        if is_symbol(form.items[0], "if") && len(form.items) == 4 {
            then_ty, ok_then_ty := obvious_form_type(e, form.items[2])
            else_ty, ok_else_ty := obvious_form_type(e, form.items[3])
            // Imported allocation helpers do not expose Odin signatures to
            // the Kvist IR. Their lifetime classification still identifies
            // an owned string result, which is enough to unify `if` branches.
            if !ok_then_ty && form_is_owned_alloc_call(form.items[2], .String, e) {
                then_ty, ok_then_ty = "string", true
            }
            if !ok_else_ty && form_is_owned_alloc_call(form.items[3], .String, e) {
                else_ty, ok_else_ty = "string", true
            }
            if ok_then_ty && ok_else_ty && inferred_branch_types_match(e, then_ty, else_ty) {
                return then_ty, true
            }
            if EXPERIMENTAL_EXTENSIONS {
                if form.items[3].kind == .Nil && ok_then_ty && nested_array_type(then_ty) { return then_ty, true }
                if form.items[2].kind == .Nil && ok_else_ty && nested_array_type(else_ty) { return else_ty, true }
            }
        }
        if is_symbol(form.items[0], "let") || form_head_is_do(form) || form_head_is_case(form) || form_head_is_match(form) {
            return obvious_block_expr_type(e, form)
        }
        switch form.items[0].text {
        case "+", "-", "*", "/", "%", "%%", "min", "max":
            selected := ""
            for operand in form.items[1:] {
                operand_ty, ok_operand_ty := obvious_form_type(e, operand)
                if !ok_operand_ty {
                    continue
                }
                if operand_ty == "f64" {
                    return operand_ty, true
                }
                if operand_ty == "f32" || selected == "" {
                    selected = operand_ty
                }
            }
            if selected != "" {
                return selected, true
            }
        case "==", "=", "!=", "<", "<=", ">", ">=", "not", "!", "and", "or":
            return "bool", true
        }
        if member, implicit := implicit_data_member(e, form.items[0].text); implicit {
            switch member {
            case "item-at", "key-at", "value-at", "tagged-value", "retain": return "Data", true
            case "int": return "i64", true
            case "float": return "f64", true
            case "bool", "nil?", "bool?", "int?", "float?", "string?", "symbol?", "keyword?", "list?", "vector?", "map?", "set?", "tagged?": return "bool", true
            case "string", "keyword", "symbol", "text", "tag": return "string", true
            case "count": return "int", true
            case "kind": return "Data_Kind", true
            }
        }
        head_name := map_name(form.items[0].text)
        if proc_ty, ok_proc_ty := proc_value_call_type(e, form); ok_proc_ty {
            if return_ty, ok_return_ty := proc_type_single_return_type(proc_ty); ok_return_ty {
                return return_ty, true
            }
        }
        if (head_is_core_assoc(form.items[0].text) ||
            head_is_core_update(form.items[0].text) ||
            head_is_core_dissoc(form.items[0].text)) &&
           len(form.items) >= 2 {
            return shallow_update_return_type(e, form)
        }
        if form_head_is_as_thread(form) {
            return obvious_as_thread_type(e, form)
        }
        if (head_name == "odin_slice" || head_name == "__kvist_slice") && len(form.items) >= 2 {
            source_ty, ok_source_ty := obvious_form_type(e, form.items[1])
            if ok_source_ty {
                if type_text_is_string(source_ty) {
                    return "string", true
                }
                elem_ty, ok_elem_ty := collection_element_type(source_ty)
                if ok_elem_ty {
                    return fmt.tprintf("[]%s", elem_ty), true
                }
            }
        }
        // A split returns string descriptors. A callback capturing one
        // indexed part needs the element type even without a binding hint.
        if native_string_split_call(e, form) { return "[]string", true }
        if head_name == "odin_get" && len(form.items) >= 3 {
            if source_ty, ok_source_ty := obvious_form_type(e, form.items[1]); ok_source_ty && source_ty == "Data" {
                return "Data", true
            } else if ok_source_ty {
                return indexed_value_type(e, source_ty)
            }
        }
        layout := transform_call_layout(form)
        if layout.kind == .Collect {
            output, _, known := transform_collection_target(e, form, layout)
            return output.ty, known
        }
        if layout.kind == .Fold { return obvious_form_type(e, form.items[layout.target]) }
        if source, ok_source_call := source_call_decl(e, form); ok_source_call {
            if item_ty, _, ok_item_ty := source_call_item_type(e, source, form); ok_item_ty {
                return fmt.tprintf("[dynamic]%s", item_ty), true
            }
            return fmt.tprintf("[dynamic]%s", source.item_ty), true
        }
        if form.items[0].text == "thread-start" {
            spec, _, ok_spec := thread_start_signature(e, form)
            if ok_spec {
                return thread_task_type(spec), true
            }
        }
        if _, proc_decl, ok := resolve_call_with_args(e, form.items[0].text, form.items[1:]); ok && proc_decl != nil {
            return proc_decl_obvious_call_return_type(e, proc_decl, form.items[1:])
        }
        if return_ty, ok_return_ty := overload_obvious_call_return_type(e, head_name, form.items[1:]); ok_return_ty {
            return return_ty, true
        }
    }
    if form.kind == .Vector || form.kind == .Brace || form.kind == .Set {
        if ty, _, ok := infer_literal_value_type(e, form); ok {
            return ty, true
        }
    }
    return "", false
}

emit_set_literal :: proc(e: ^Emitter, elem_type: string, form: CST_Form) -> (string, Compile_Error, bool) {
    values, err_values, ok_values := emit_vector_item_texts(e, form, elem_type)
    if !ok_values {
        return "", err_values, false
    }
    if !has_multiline_items(values[:]) {
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        strings.write_string(&builder, "map[")
        strings.write_string(&builder, elem_type)
        strings.write_string(&builder, "]struct{}{")
        for value, idx in values {
            if idx > 0 {
                strings.write_string(&builder, ", ")
            }
            strings.write_string(&builder, value)
            strings.write_string(&builder, " = {}")
        }
        strings.write_byte(&builder, '}')
        return strings.clone(strings.to_string(builder)), Compile_Error{}, true
    }

    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "map[")
    strings.write_string(&builder, elem_type)
    strings.write_string(&builder, "]struct{}{\n")
    for value in values {
        append_indented_multiline(&builder, fmt.tprintf("%s = {{}}", value), "    ", ",")
        strings.write_byte(&builder, '\n')
    }
    strings.write_byte(&builder, '}')
    return strings.clone(strings.to_string(builder)), Compile_Error{}, true
}

emit_inferred_literal :: proc(e: ^Emitter, form: CST_Form, expected_type := "") -> (string, Compile_Error, bool) {
    #partial switch form.kind {
    case .Vector:
        prefix := expected_type
        if prefix == "" {
            elem_ty, err_elem, ok_elem := infer_homogeneous_items_type(e, form.items[:], "vector")
            if !ok_elem {
                return "", err_elem, false
            }
            prefix = fmt.tprintf("[dynamic]%s", elem_ty)
        }
        if type_text_is_dynamic_soa(prefix) {
            return emit_dynamic_soa_vector_literal(e, prefix, form)
        }
        if type_text_is_dynamic_array(native_array_type(e, prefix)) {
            mark_dynamic_literals(e)
        }
        return emit_vector_literal(e, prefix, form)
    case .Brace:
        prefix := expected_type
        if prefix == "" {
            if len(form.items) == 0 {
                return emit_brace_literal(e, "", form)
            }
            inferred, err_inferred, ok_inferred := infer_literal_value_type(e, form)
            if !ok_inferred {
                return "", err_inferred, false
            }
            prefix = inferred
        } else if !type_text_is_map(prefix) {
            return "", Compile_Error{
                message = fmt.tprintf("map literal does not match expected type %s; maps are always single values", prefix),
                span = form.span,
            }, false
        }
        mark_dynamic_literals(e)
        return emit_brace_literal(e, prefix, form)
    case .Set:
        elem_ty := ""
        if expected_type != "" {
            expected_elem, ok_elem := set_element_type(expected_type)
            if !ok_elem {
                return "", Compile_Error{message = fmt.tprintf("set literal does not match expected type %s", expected_type), span = form.span}, false
            }
            elem_ty = expected_elem
        } else {
            inferred, err_inferred, ok_inferred := infer_literal_value_type(e, form)
            if !ok_inferred {
                return "", err_inferred, false
            }
            inferred_elem, ok_elem := set_element_type(inferred)
            if !ok_elem {
                return "", Compile_Error{message = "internal error inferring set literal type", span = form.span}, false
            }
            elem_ty = inferred_elem
        }
        mark_dynamic_literals(e)
        return emit_set_literal(e, elem_ty, form)
    }
    return "", Compile_Error{message = "internal error: expected literal form", span = form.span}, false
}

emit_typed_literal_value :: proc(e: ^Emitter, type_form: CST_Form, type_text: string, value: CST_Form) -> (string, Compile_Error, bool, bool) {
    #partial switch value.kind {
    case .Vector:
        if type_form_needs_dynamic_literals(type_form) || type_text_is_dynamic_array(native_array_type(e, type_text)) {
            mark_dynamic_literals(e)
        }
        if type_text_is_dynamic_soa(type_text) {
            text, err, ok := emit_dynamic_soa_vector_literal(e, type_text, value)
            return text, err, ok, true
        }
        text, err, ok := emit_vector_literal(e, type_text, value)
        return text, err, ok, true
    case .Brace:
        text, err, ok := emit_inferred_literal(e, value, type_text)
        return text, err, ok, true
    case .Set:
        text, err, ok := emit_inferred_literal(e, value, type_text)
        return text, err, ok, true
    }
    return "", Compile_Error{}, false, false
}

push_local_type_scope :: proc(e: ^Emitter) {
    append(&e.local_type_scope_marks, len(e.local_types))
    append(&e.local_struct_scope_marks, len(e.local_structs))
    append(&e.local_union_scope_marks, len(e.local_unions))
    append(&e.callback_context_scope_marks, len(e.callback_contexts))
}

pop_local_type_scope :: proc(e: ^Emitter) {
    if len(e.local_type_scope_marks) == 0 {
        return
    }
    mark := e.local_type_scope_marks[len(e.local_type_scope_marks)-1]
    resize(&e.local_type_scope_marks, len(e.local_type_scope_marks)-1)
    resize(&e.local_types, mark)

    struct_mark := e.local_struct_scope_marks[len(e.local_struct_scope_marks)-1]
    resize(&e.local_struct_scope_marks, len(e.local_struct_scope_marks)-1)
    resize(&e.local_structs, struct_mark)

    union_mark := e.local_union_scope_marks[len(e.local_union_scope_marks)-1]
    resize(&e.local_union_scope_marks, len(e.local_union_scope_marks)-1)
    resize(&e.local_unions, union_mark)

    callback_mark := e.callback_context_scope_marks[len(e.callback_context_scope_marks)-1]
    resize(&e.callback_context_scope_marks, len(e.callback_context_scope_marks)-1)
    resize(&e.callback_contexts, callback_mark)
}

bind_local_type :: proc(
    e: ^Emitter,
    name,
    ty: string,
    ownership := Ownership_Mode.Default,
    mutable := false,
    caller_backed_data := false,
    static_callback := false,
    runtime_capture := false,
) {
    append(&e.local_types, Param{
        name = name,
        ty = ty,
        ownership = ownership,
        mutable = mutable,
        caller_backed_data = caller_backed_data,
        static_callback = static_callback,
        runtime_capture = runtime_capture,
    })
}

bind_managed_local_owner :: proc(e: ^Emitter, name, owner_flag: string, caller_backed_data: bool) {
    for i := len(e.local_types) - 1; i >= 0; i -= 1 {
        if e.local_types[i].name == name {
            e.local_types[i].owner_flag = owner_flag
            e.local_types[i].caller_backed_data = caller_backed_data
            return
        }
    }
}

lookup_managed_local_owner :: proc(e: ^Emitter, name: string) -> (string, bool) {
    for i := len(e.local_types) - 1; i >= 0; i -= 1 {
        // A borrowed loop item also shadows the outer owner's flag.
        if e.local_types[i].name == name {
            flag := e.local_types[i].owner_flag
            return flag, flag != ""
        }
    }
    return "", false
}

lookup_local_binding :: proc(e: ^Emitter, name: string) -> ^Param {
    for i := len(e.local_types) - 1; i >= 0; i -= 1 {
        if e.local_types[i].name == name { return &e.local_types[i] }
    }
    return nil
}

lookup_local_type :: proc(e: ^Emitter, name: string) -> (string, bool) {
    if local := lookup_local_binding(e, name); local != nil { return local.ty, true }
    return "", false
}

bind_callback_context :: proc(e: ^Emitter, name, capture_type: string, capture_names: []string) {
    ctx := Callback_Context{name = name, capture_type = capture_type, local_count = len(e.local_types)}
    for capture_name in capture_names {
        append(&ctx.capture_names, capture_name)
    }
    append(&e.callback_contexts, ctx)
}

bind_field_callback_context :: proc(e: ^Emitter, name, field: string) {
    append(&e.callback_contexts, Callback_Context{name = name, field_selector = field, local_count = len(e.local_types)})
}

lookup_callback_context :: proc(e: ^Emitter, name: string) -> (^Callback_Context, bool) {
    for i := len(e.callback_contexts) - 1; i >= 0; i -= 1 {
        if e.callback_contexts[i].name == name {
            // A later local with the same name shadows the original callback.
            for local in e.local_types[e.callback_contexts[i].local_count:] {
                if local.name == name { return nil, false }
            }
            return &e.callback_contexts[i], true
        }
    }
    return nil, false
}

// Odin cannot take a slice of inline storage in a by-value parameter.
// A pointer along the path or a local hiding the parameter changes that.
// Copying the array implicitly could leave an escaping view of a local.
slice_parameter_error :: proc(e: ^Emitter, target: CST_Form) -> (Compile_Error, bool) {
    if e == nil || (target.kind != .Symbol && decl_head_name(target) != "__kvist_field") { return {}, false }
    root, fields, _, field := field_path_place_parts(target)
    defer {
        for name in fields { delete(name) }
        delete(fields)
    }
    if !field { root = target }
    if root.kind != .Symbol { return {}, false }
    name := map_name(root.text)
    defer delete(name)
    param := lookup_local_binding(e, name)
    if param == nil || !param.value_parameter { return {}, false }
    ty := param.ty
    for member in fields {
        if strings.has_prefix(ty, "^") { return {}, false }
        decl, known := find_struct_decl(e, ty)
        if !known { return {}, false }
        slot, found := find_struct_field(decl, member)
        if !found { return {}, false }
        ty = slot.ty
    }
    if !type_text_is_fixed_array(ty) || strings.has_prefix(ty, "[^]") { return {}, false }
    return {span = target.span, message = fmt.tprintf("cannot slice a fixed array in by-value parameter `%s`. Bind the array to a local with let before slicing, or pass a pointer to the original storage", root.text)}, true
}

known_form_type :: proc(e: ^Emitter, form: CST_Form) -> (string, bool) {
    if form.kind == .Symbol {
        name := form.text
        if symbol_is_simple_deref_suffix(name) {
            if ty, ok := lookup_local_type(e, map_name(name[:len(name)-1])); ok && len(ty) > 0 && ty[0] == '^' {
                return ty[1:], true
            }
            return "", false
        }
        dot := strings.index(name, ".")
        if dot > 0 && dot+1 < len(name) {
            base_name := map_name(name[:dot])
            defer delete(base_name)
            if target_ty, ok_target := lookup_local_type(e, base_name); ok_target {
                fields, ok_fields := split_field_path_text(name[dot+1:])
                if ok_fields {
                    defer delete(fields)
                    field_ty, _, ok_field_ty := struct_field_type_for_update_path(e, target_ty, fields[:], "field access", form.span)
                    if ok_field_ty {
                        return field_ty, true
                    }
                }
            }
        }
        return lookup_local_type(e, map_name(name))
    }
    return "", false
}

obvious_binding_type :: proc(e: ^Emitter, binding: Binding) -> (string, bool) {
    if binding.is_destructure || binding.name == "" {
        return "", false
    }
    if binding.is_typed {
        return native_array_type(e, binding.ty), true
    }
    if binding.value.kind == .List && len(binding.value.items) > 0 && binding.value.items[0].kind == .Symbol {
        switch binding.value.items[0].text {
        case "str", "core.str", "core/str", "fmt.aprintf", "fmt/aprintf":
            return "string", true
        case:
        }
        if form_is_owned_alloc_call(binding.value, .String, e) {
            return "string", true
        }
    }
    if binding.value.kind == .Symbol {
        return obvious_form_type(e, binding.value)
    }
    if binding.value.kind == .Number || binding.value.kind == .String || binding.value.kind == .Regex || binding.value.kind == .Bool {
        if ty, _, ok := infer_literal_value_type(e, binding.value); ok {
            return ty, true
        }
    }
    if ty, ok := obvious_form_type(e, binding.value); ok {
        return ty, true
    }
    if binding.value.kind == .List && len(binding.value.items) >= 1 && binding.value.items[0].kind == .Symbol {
        head_name := map_name(binding.value.items[0].text)
        if _, ok := find_struct_decl(e, head_name); ok {
            return head_name, true
        }
        if _, ok := find_union_decl(e, head_name); ok {
            return head_name, true
        }
        delete(head_name)
    }
    if binding.value.kind == .List && len(binding.value.items) >= 2 && binding.value.items[0].kind == .Symbol {
        head := binding.value.items[0].text
        if head == "make" {
            type_text, _, ok_type := parse_type_text(binding.value.items[1])
            if ok_type {
                return type_text, true
            }
        }
    }
    if binding.value.kind == .List &&
       len(binding.value.items) == 2 &&
       (binding.value.items[1].kind == .Vector || binding.value.items[1].kind == .Brace || binding.value.items[1].kind == .Set) {
        type_text, _, ok_type := parse_type_text(binding.value.items[0])
        if ok_type {
            return type_text, true
        }
    }
    if binding.value.kind == .List && len(binding.value.items) > 0 && binding.value.items[0].kind == .Symbol {
        head := binding.value.items[0].text
        head_name := map_name(head)
        if (head_is_core_assoc(head) || head_is_core_update(head) || head_is_core_dissoc(head)) &&
           len(binding.value.items) >= 2 {
            return shallow_update_return_type(e, binding.value)
        }
        if form_head_is_as_thread(binding.value) {
            return obvious_as_thread_type(e, binding.value)
        }
        if head == "thread-start" {
            spec, _, ok_spec := thread_start_signature(e, binding.value)
            if ok_spec {
                return thread_task_type(spec), true
            }
        }
        if proc_decl, ok := find_proc_decl(e, head_name); ok {
            return proc_decl_obvious_call_return_type(e, proc_decl, binding.value.items[1:])
        }
    }
    if binding.value.kind == .Vector || binding.value.kind == .Brace || binding.value.kind == .Set {
        if ty, _, ok := infer_literal_value_type(e, binding.value); ok {
            return ty, true
        }
    }
    return "", false
}

bind_obvious_binding_types :: proc(e: ^Emitter, binding: Binding, track_map_text := false) {
    if _, element_ty, ok_native := binding_native_sequence_type(e, binding); ok_native {
        if _, ok_pattern := validate_native_sequence_binding_pattern(binding); ok_pattern {
            for item in binding.target.items {
                if item.text != "_" {
                    bind_local_type(e, map_name(item.text), element_ty)
                }
            }
        }
        return
    }
    if binding_is_data_destructure(e, binding) {
        names: [dynamic]string
        if _, ok_pattern := validate_data_pattern_names(binding.target, &names, true); ok_pattern {
            for name in names {
                bind_local_type(e, name, "Data")
            }
        }
        delete(names)
        return
    }
    if binding_needs_tuple_slots(binding) {
        types, issue := binding_tuple_types(e, binding.value, len(binding.pattern))
        defer delete(types)
        if issue.message == "" {
            for name, i in binding.pattern {
                if name != "" { bind_local_type(e, name, types[i]) }
            }
        }
        return
    }
    if binding.is_destructure || binding.is_result_binding {
        if binding.value.kind == .List && len(binding.value.items) > 0 && binding.value.items[0].kind == .Symbol {
            if proc_ty, known := proc_value_call_type(e, binding.value); known {
                types, parsed := proc_type_return_types(proc_ty)
                defer delete(types)
                if parsed && len(types) == len(binding.pattern) {
                    for name, idx in binding.pattern {
                        if name != "" {
                            bind_local_type(e, name, types[idx])
                        }
                    }
                }
                return
            }
            head_name := map_name(binding.value.items[0].text)
            defer delete(head_name)
            if (head_name == "decode_data" || head_name == "decode_data_strict") && len(binding.pattern) == 3 && len(binding.value.items) >= 2 {
                if target_ty, _, ok_target_ty := parse_type_text(binding.value.items[1]); ok_target_ty {
                    if binding.pattern[0] != "" {
                        bind_local_type(e, binding.pattern[0], target_ty)
                    }
                    if binding.pattern[1] != "" {
                        bind_local_type(e, binding.pattern[1], "data__Decode_Error")
                    }
                    if binding.pattern[2] != "" {
                        bind_local_type(e, binding.pattern[2], "bool")
                    }
                }
                return
            }
            if (head_name == "validate_data" || head_name == "validate_data_strict") && len(binding.pattern) == 2 {
                if binding.pattern[0] != "" {
                    bind_local_type(e, binding.pattern[0], "data__Decode_Error")
                }
                if binding.pattern[1] != "" {
                    bind_local_type(e, binding.pattern[1], "bool")
                }
                return
            }
            for name, idx in binding.pattern {
                if name == "" {
                    continue
                }
                if result_ty, ok_result_ty := known_foreign_result_type(
                    e,
                    binding.value,
                    idx,
                    len(binding.pattern),
                ); ok_result_ty {
                    bind_local_type(e, name, result_ty)
                }
            }
            results: []Named_Return
            if proc_decl, ok := named_result_call_decl(e, binding.value); ok {
                if concrete, specialized := managed_proc_specialization_for_args(e, proc_decl, binding.value.items[1:]); specialized {
                    proc_decl = concrete
                }
                results = proc_decl.returns.named[:]
            } else {
                results = overload_binding_results(e, head_name, binding.value, len(binding.pattern))
            }
            if len(results) == len(binding.pattern) {
                for name, idx in binding.pattern {
                    if name != "" { bind_local_type(e, name, results[idx].ty) }
                }
            }
        }
        return
    }
    if binding.value.local_rule {
        if binding.value.kind == .Symbol {
            // A partial keeps the original procedure under a fresh alias.
            // Later bindings can use the result of calling that alias.
            if _, decl, known := resolve_proc_call_decl(e, binding.value.text); known && decl != nil {
                bind_local_type(e, binding.name, proc_decl_type_text(decl), static_callback = true)
            }
            return
        }
        literal, _, ok := parse_proc_literal_form(binding.value)
        if ok { bind_local_type(e, binding.name, proc_literal_type_text(literal), static_callback = true) }
        return
    }
    if ty, ok_ty := obvious_binding_type(e, binding); ok_ty {
        // Resolve the initializer while its inputs are still visible.
        borrows: [Map_Part]Expiring_Text
        text: Expiring_Text
        if track_map_text && type_text_is_map(ty) {
            for part in Map_Part {
                if map_contains_text(ty, part) { _, borrows[part] = projected_map_origin(e, binding.value, part) }
            }
        } else if track_map_text && ty == "string" {
            if binding.deferred_delete || binding.defer_with_cleanup { text = .Cleanup }
            else { text = local_text_origin(e, binding.value) }
        }
        bind_local_type(e, binding.name, ty, runtime_capture = binding.target.runtime_capture)
        local := &e.local_types[len(e.local_types)-1]
        local.map_borrows, local.text_borrow = borrows, text
    } else if decl_head_name(binding.value) == "fn" {
        // A literal can shadow a package callback even when the binding
        // lacks an annotation. Keep the two procedures distinct at lookup.
        if _, shadows := find_proc_decl(e, binding.name); shadows {
            literal, _, valid := parse_proc_literal_form(binding.value)
            if valid { bind_local_type(e, binding.name, proc_literal_type_text(literal)) }
        }
    }
}
