package kvist

import "core:fmt"
import "core:strings"

// Without a callback there is no implicit last collection argument.
// $Self selects the receiver. (result Self) denotes its associated item.
parse_value_operation :: proc(
    name, source_name: string, form: CST_Form, params: []Param, members: [dynamic]string,
) -> (Const_Decl, Compile_Error, bool) {
    index := -1
    for p, i in params {
        if p.has_default {
            return {}, Compile_Error{message = "operation requires fixed arity", span = form.items[1].span}, false
        }
        if p.ty == "$Self" && index < 0 {
            index = i
        } else if strings.contains(p.ty, "$") || type_text_is_proc(p.ty) || p.ty == "Self" {
            return {}, Compile_Error{message = "value operation requires one $Self and concrete value arguments", span = form.items[1].span}, false
        }
    }
    if index < 0 {
        return {}, Compile_Error{message = "value operation requires one $Self receiver", span = form.items[1].span}, false
    }
    contract := new(Operation_Contract)
    contract^ = {syntax = form, source_name = extension_display_name(source_name), params = params, receiver_index = index}
    ret := form.items[3]
    if decl_head_name(ret) == "result" {
        if len(ret.items) != 2 || !is_symbol(ret.items[1], "Self") {
            return {}, Compile_Error{message = "value operation associated result must be (result Self)", span = ret.span}, false
        }
        contract.associated = true
    } else {
        result, err, ok := parse_type_text(ret)
        if !ok { return {}, err, false }
        if strings.contains(result, "$") || result == "Self" {
            return {}, Compile_Error{message = "expected a concrete result or (result Self)", span = ret.span}, false
        }
        contract.result = result
    }
    return Const_Decl{name = name, is_overload = true, overload_members = members, operation = contract}, {}, true
}

value_member_error :: proc(e: ^Emitter, op: ^Operation_Contract, impl: ^Proc_Decl, member: ^Operation_Member) -> string {
    for p, i in op.params {
        if i != op.receiver_index && !callback_type_texts_equivalent(e, p.ty, impl.params[i].ty) {
            return fmt.tprintf("argument %d must be %s", i+1, p.ty)
        }
    }
    receiver := impl.params[op.receiver_index].ty
    result := impl.returns.single_ty
    if type_text_is_slice(receiver) || type_text_is_fixed_array(receiver) {
        element, ok := collection_element_type(receiver)
        if !ok || !strings.has_prefix(element, "$") { return "array receiver requires a generic element type" }
        member.receiver = "[]"
        if type_text_is_fixed_array(receiver) {
            if !strings.has_prefix(receiver, "[$") { return "fixed array receiver requires a generic length" }
            member.receiver = "[$N]"
        }
        if op.associated {
            if result != element[1:] { return "associated result must match the array element" }
            member.item = "$Item"
        }
    } else {
        if strings.contains(receiver, "$") { return "expected a concrete receiver or a generic slice" }
        member.receiver = resolve_callback_type_aliases(e, receiver)
        if op.associated {
            if strings.contains(result, "$") { return "associated result must be concrete for a named receiver" }
            member.item = resolve_callback_type_aliases(e, result)
        }
    }
    if !op.associated && !callback_type_texts_equivalent(e, result, op.result) {
        return fmt.tprintf("operation must return %s", op.result)
    }
    return ""
}

// A core macro normally wins over :refer. Give priority only to a
// deliberately imported operation, including a cached transitive package.
prefer_referred_operations :: proc(aliases: []Alias_Prefix, packages: []Loaded_Source_Package) {
    for &alias in aliases {
        if !alias.allow_unqualified_exports { continue }
        for pkg in packages {
            if pkg.prefix != alias.prefix { continue }
            for name in pkg.protocols {
                if contains_text(alias.refer_names[:], name) && contains_text(alias.exports[:], name) {
                    append(&alias.referred_protocols, strings.clone(name))
                }
            }
        }
    }
    for &core in aliases {
        if !core.preserve_qualified_calls { continue }
        for alias in aliases {
            if !alias.allow_unqualified_exports { continue }
            for pkg in packages {
                if pkg.prefix != alias.prefix { continue }
                for name in pkg.operations {
                    if !contains_text(alias.refer_names[:], name) || !contains_text(alias.exports[:], name) { continue }
                    for candidate, i in core.exports {
                        if candidate == name {
                            delete(candidate)
                            unordered_remove(&core.exports, i)
                            break
                        }
                    }
                }
            }
        }
    }
}
