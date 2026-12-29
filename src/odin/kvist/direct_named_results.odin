package kvist

import "core:strings"

// Only a single, explicit return gives this simple correspondence. The
// general path analysis still handles branches, aliases and forwarding.
direct_named_return :: proc(fn: ^Proc_Decl) -> bool {
    if fn == nil || fn.returns.kind != .Named || len(fn.returns.named) < 2 ||
       len(fn.body) != 1 || decl_head_name(fn.body[0]) != "return" ||
       len(fn.body[0].items) != len(fn.returns.named)+1 { return false }
    for param in fn.params {
        if param.has_default || strings.contains(param.ty, "$") { return false }
    }
    for ret in fn.returns.named {
        if type_text_is_slice(ret.ty) || type_text_is_string(ret.ty) { return true }
    }
    return false
}

// One-based value positions in form.items, indexed by formal parameter.
// Restrict the fast path to unambiguous complete calls. In particular a
// keyword used as a value needs the normal viability and diagnostic rules.
direct_named_arguments :: proc(fn: ^Proc_Decl, args: []CST_Form) -> []int {
    count := len(fn.params)
    if count == 0 || len(args) < count || len(args) > 2*count { return nil }
    named := first_keyword_arg_tail_start(args)
    if (named < 0 && len(args) != count) || (named >= 0 && named+(len(args)-named)/2 != count) { return nil }
    positions := make([]int, count)
    for arg, i in args {
        if named >= 0 && i >= named && (i-named)%2 == 0 { continue }
        param, found := ownership_ir_call_parameter_index(fn, args, named, i)
        if !found || positions[param] != 0 || arg.kind == .Keyword {
            delete(positions)
            return nil
        }
        positions[param] = i+1
    }
    return positions
}

Direct_Result :: struct {
    kind: Result_Lifecycle_Kind,
    slot: int, // Borrowed storage lives in the value at form.items[slot].
}

// Read the body selected for this call, never just its declared types.
// Rewrites and interactive fragments may have no entry in the lowered table.
direct_named_result :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form, index: int) -> Direct_Result {
    if e == nil || !direct_named_return(fn) || index < 0 || index >= len(fn.returns.named) { return {} }
    ret := fn.returns.named[index]
    if ret.ownership != .Default || (!type_text_is_slice(ret.ty) && ret.ty != "string") { return {} }
    if _, local := lookup_local_type(e, fn.name); local { return {} }
    record_view_dependency(e, fn.name)
    value := fn.body[0].items[index+1]
    if value.kind == .List && len(value.items) > 0 && !value.items[0].local_call {
        if ret.ty == "string" && len(value.items) == 2 &&
           imported_interop_call_matches(e, value.items[0].text, "core:strings", "clone") {
            return {kind = .Owned_Delete}
        }
        if decl_head_name(value) == "make" && type_text_is_slice(ret.ty) &&
           try_storage_slot(e, fn, index) == .Owned_Delete {
            return {kind = .Owned_Delete}
        }
        // A slice changes the bounds, not the backing allocation.
        if decl_head_name(value) == "__kvist_slice" && len(value.items) == 4 {
            value = value.items[1]
        }
    }
    if value.kind != .Symbol || len(args) == 0 { return {} }
    name := map_name(value.text)
    defer delete(name)
    for param, p in fn.params {
        if name != param.name || param.ty != ret.ty || param.ownership == .Owned { continue }
        call, indexed := e.direct_returns[&args[0]]
        if indexed && len(call.arguments) == len(fn.params) && call.arity == len(args) &&
           fn == &e.decls[call.target].proc_decl {
            return {kind = .Borrowed, slot = call.arguments[p]}
        }
        positions := direct_named_arguments(fn, args)
        defer delete(positions)
        if len(positions) > 0 { return {kind = .Borrowed, slot = positions[p]} }
    }
    return {}
}
