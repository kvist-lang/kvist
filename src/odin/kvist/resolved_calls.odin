package kvist

import "core:strings"

// Call arguments belong to one selected declaration in the current
// lexical scope. Borrow both slices from the caller. Do not cache them
// across rewrites, specializations or changes to an imported body.
Resolved_Arguments :: struct {
    decl: ^Proc_Decl,
    actuals: []CST_Form,
    named_start: int,
}

// A keyword can be a positional value even at the start of a valid
// keyword tail. Share the emitter's viability decision with every consumer
// of a selected declaration. Without a declaration only syntax is known.
// An ambiguous call has no parameter contract until the caller clarifies it.
selected_arguments :: proc(decl: ^Proc_Decl, actuals: []CST_Form, e: ^Emitter = nil) -> Resolved_Arguments {
    if decl == nil { return {nil, actuals, first_keyword_arg_tail_start(actuals)} }
    resolution := keyword_args_call_resolution(e, decl, actuals)
    if resolution.mode == .Ambiguous { return {nil, actuals, -1} }
    return {decl, actuals, resolution.split}
}

// A local callback or a group with several possible signatures has no
// inspectable parameter contract. Keep the source positions available.
direct_arguments :: proc(e: ^Emitter, form: CST_Form) -> Resolved_Arguments {
    head, valid := form_head_symbol_text(form)
    if !valid { return {} }
    decl: ^Proc_Decl
    if e != nil && !form.items[0].local_call {
        name: string
        name, decl, _ = resolve_proc_call_decl(e, head)
        // A supplied accumulator transfers exactly as it does on the
        // direct call, even when the default itself was not needed.
        if decl == nil {
            decl = default_overload_member(e, name, form.items[1:])
            if decl == nil { decl = overload_input_signature(e, name, form.items[1:]) }
        }
        delete(name)
    }
    return selected_arguments(decl, form.items[1:], e)
}

// Both indices are zero based. Actual indices include the keyword tokens
// in a named tail. A label is never the actual value of a parameter.
Call_Argument :: struct {
    decl: ^Proc_Decl,
    actual, slot: int,
    site: Span,
}

call_argument :: proc(call: Resolved_Arguments, actual: int) -> Call_Argument {
    arg := Call_Argument{actual = actual, slot = -1}
    if actual < 0 || actual >= len(call.actuals) { return arg }
    arg.site = call.actuals[actual].span
    if slot, ok := call_parameter_index(call, actual); ok {
        arg.decl, arg.slot = call.decl, slot
    }
    return arg
}

call_parameter_index :: proc(call: Resolved_Arguments, arg_index: int) -> (int, bool) {
    decl, args, named_start := call.decl, call.actuals, call.named_start
    if decl == nil || arg_index < 0 || arg_index >= len(args) {
        return -1, false
    }
    if named_start < 0 || arg_index < named_start {
        if arg_index < len(decl.params) {
            return arg_index, true
        }
        return -1, false
    }
    named_offset := arg_index-named_start
    if named_offset%2 == 0 || arg_index == 0 {
        return -1, false
    }
    parameter_name, ok_name := brace_key_name(args[arg_index-1])
    if !ok_name {
        return -1, false
    }
    defer delete(parameter_name)
    for parameter, parameter_index in decl.params {
        if parameter.name == parameter_name {
            return parameter_index, true
        }
    }
    return -1, false
}

// The first argument node is stable for the lifetime of the lowered form,
// including shallow copies used in package builds. Expansion can give
// several calls the same span. Never persist these keys or reuse them
// across compilations or after rebuilding the declaration array.
Direct_Return_Calls :: map[^CST_Form]Direct_Return_Call

// A unary identity records a single source slot. For tuples and maps each
// formal has its own source slot. The emitter checks storage contracts
// after imported names and parameter ownership are available.
Direct_Return_Call :: struct {
    target: int, // Index in the lowered program, not in a selected package.
    slot:   int, // Index in form.items. Named calls include the keyword.
    head:   string,
    arity:  int, // Number of source forms, including keywords.
    arguments: []int, // Positions for all parameters. A unary identity uses slot instead.
}

// A T -> T signature alone does not establish the origin of the result.
returns_generic_input :: proc(fn: ^Proc_Decl) -> bool {
    if len(fn.params) != 1 || len(fn.body) != 1 || !callback_signature_available(fn) { return false }
    param := fn.params[0]
    if !strings.has_prefix(param.ty, "$") || !valid_odin_decl_name(param.ty[1:]) ||
       fn.returns.single_ty != param.ty[1:] || fn.body[0].kind != .Symbol { return false }
    returned := map_name(fn.body[0].text)
    defer delete(returned)
    return returned == param.name
}

direct_return_slot :: proc(fn: ^Proc_Decl, args: []CST_Form) -> int {
    if len(args) == 1 { return 1 }
    if len(args) == 2 && args[0].kind == .Keyword {
        key, matched := brace_key_name(args[0])
        defer delete(key)
        if matched && key == fn.params[0].name { return 2 }
    }
    return 0
}

// One-based value positions in form.items, indexed by formal parameter.
// Restrict the fast path to unambiguous complete calls. In particular a
// keyword used as a value needs the normal viability and diagnostic rules.
direct_argument_slots :: proc(fn: ^Proc_Decl, args: []CST_Form) -> []int {
    count := len(fn.params)
    if count == 0 || len(args) < count || len(args) > 2*count { return nil }
    call := selected_arguments(fn, args)
    named := call.named_start
    if named >= 0 && (len(args)-named)%2 != 0 { return nil }
    if (named < 0 && len(args) != count) || (named >= 0 && named+(len(args)-named)/2 != count) { return nil }
    positions := make([]int, count)
    for arg, i in args {
        if named >= 0 && i >= named && (i-named)%2 == 0 { continue }
        param, found := call_parameter_index(call, i)
        if !found || positions[param] != 0 || arg.kind == .Keyword {
            delete(positions)
            return nil
        }
        positions[param] = i+1
    }
    return positions
}

// The caller owns only fallback. Lowered and generated calls use the
// same mapping. Never borrow positions for a different specialization.
direct_call_arguments :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form) -> (positions, fallback: []int) {
    if len(args) == 0 { return }
    if call, indexed := e.direct_returns[&args[0]]; indexed && len(call.arguments) == len(fn.params) &&
       call.arity == len(args) && fn == &e.decls[call.target].proc_decl {
        return call.arguments, nil
    }
    fallback = direct_argument_slots(fn, args)
    return fallback, fallback
}

index_direct_returns :: proc(decls: []IR_Decl) -> (calls: Direct_Return_Calls) {
    targets: map[string]int
    defer delete(targets)
    for &decl, index in decls {
        if decl.kind != .Proc { continue }
        fn := &decl.proc_decl
        if returns_generic_input(fn) || direct_named_return(fn) || direct_map_return(fn) {
            targets[decl.proc_decl.name] = index
        }
    }
    if len(targets) == 0 { return }

    visit :: proc(form: CST_Form, decls: []IR_Decl, targets: map[string]int, calls: ^Direct_Return_Calls) {
        if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
            head := form.items[0]
            if head.text == "quote" { return }
            if !head.local_call && len(form.items) > 1 {
                name := map_name(head.text)
                defer delete(name)
                if index, ok := targets[name]; ok {
                    fn := &decls[index].proc_decl
                    args := form.items[1:]
                    call := Direct_Return_Call{target = index, head = head.text, arity = len(args)}
                    if fn.returns.kind == .Single && !type_text_is_map(fn.returns.single_ty) {
                        call.slot = direct_return_slot(fn, args)
                    } else {
                        call.arguments = direct_argument_slots(fn, args)
                    }
                    if call.slot != 0 || len(call.arguments) > 0 { calls^[&args[0]] = call }
                }
            }
        }
        for item in form.items {
            if len(item.items) > 0 { visit(item, decls, targets, calls) }
        }
    }
    for &decl in decls {
        if decl.kind != .Proc { continue }
        for form in decl.proc_decl.body { visit(form, decls, targets, &calls) }
    }
    return
}

// Selection is conditional on lexical scope. The same syntax may be
// emitted inside different specializations. Keep the type substitution
// in the caller's scope and record the dependency on every lifetime read.
direct_return_target :: proc(e: ^Emitter, head: string, args: []CST_Form) -> (^Proc_Decl, int) {
    if e == nil || len(e.direct_returns) == 0 || len(args) == 0 { return nil, 0 }
    call, found := e.direct_returns[&args[0]]
    if !found || len(args) != call.arity || call.head != head { return nil, 0 }
    ensure_emitter_indexes(e)
    // Preserve normal declaration precedence if two spellings map to one name.
    name := e.decls[call.target].proc_decl.name
    if selected, ok := e.proc_indices[name]; !ok || selected != call.target { return nil, 0 }
    fn := indexed_proc_decl(e, call.target)
    if _, local := lookup_local_type(e, fn.name); local { return nil, 0 }
    return fn, call.slot
}

// After selection, inference and argument emission can project the same
// mapping from just the actual argument slice. A different declaration
// (including a managed specialization) uses its own parameter contract.
direct_return_argument_slot :: proc(e: ^Emitter, fn: ^Proc_Decl, args: []CST_Form) -> int {
    if e == nil || len(e.direct_returns) == 0 || len(args) == 0 { return 0 }
    call, found := e.direct_returns[&args[0]]
    if !found || call.slot != len(args) || fn != &e.decls[call.target].proc_decl { return 0 }
    if _, local := lookup_local_type(e, fn.name); local { return 0 }
    return call.slot
}

// Generated calls and REPL fragments can be created after lowering.
// Resolve those against the live emitter and keep the same proof.
resolve_direct_source_call :: proc(e: ^Emitter, head: string, args: []CST_Form) -> (string, ^Proc_Decl, int) {
    if fn, slot := direct_return_target(e, head, args); fn != nil { return fn.name, fn, slot }
    name, fn, found := resolve_proc_call_decl(e, head)
    if !found { return name, nil, 0 }
    if (len(args) == 1 || len(args) == 2) && returns_generic_input(fn) {
        return name, fn, direct_return_slot(fn, args)
    }
    return name, fn, 0
}

// A member selected for inference need not be Odin's final target.
// Only direct calls carry a result origin.
resolve_source_call :: proc(e: ^Emitter, head: string, args: []CST_Form, issue: ^string = nil) -> (string, ^Proc_Decl, int) {
    name, direct, slot := resolve_direct_source_call(e, head, args)
    if direct != nil { return name, direct, slot }
    if member, selected := resolve_overload_member(e, name, args, issue); member != nil {
        if selected { return member.name, member, 0 }
        // Keep Odin's overload group in ordinary calls. A local may shadow
        // the member name, and Odin still verifies the full signature.
        return name, member, 0
    }
    return name, overload_input_signature(e, name, args), 0
}
