package kvist

import "core:strings"

// The first argument node is stable for the lifetime of the lowered form,
// including shallow copies used in package builds. Expansion can give
// several calls the same span. Never persist these keys or reuse them
// across compilations or after rebuilding the declaration array.
Direct_Return_Calls :: map[^CST_Form]Direct_Return_Call

// A unary identity records a single source slot. For a named tuple each
// formal has its own source slot. The emitter checks storage contracts
// after imported names and parameter ownership are available.
Direct_Return_Call :: struct {
    target: int, // Index in the lowered program, not in a selected package.
    slot:   int, // Index in form.items. Named calls include the keyword.
    head:   string,
    arity:  int, // Number of source forms, including keywords.
    arguments: []int, // Tuple only. Never treat a tuple as a unary identity.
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

index_direct_returns :: proc(decls: []IR_Decl) -> (calls: Direct_Return_Calls) {
    targets: map[string]int
    defer delete(targets)
    for &decl, index in decls {
        if decl.kind == .Proc && (returns_generic_input(&decl.proc_decl) || direct_named_return(&decl.proc_decl)) {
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
                    if fn.returns.kind == .Named {
                        call.arguments = direct_named_arguments(fn, args)
                    } else {
                        call.slot = direct_return_slot(fn, args)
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
resolve_source_call :: proc(e: ^Emitter, head: string, args: []CST_Form) -> (string, ^Proc_Decl, int) {
    name, direct, slot := resolve_direct_source_call(e, head, args)
    if direct != nil { return name, direct, slot }
    if member, selected := resolve_overload_member(e, name, args); member != nil {
        if selected { return member.name, member, 0 }
        // Keep Odin's overload group in ordinary calls. A local may shadow
        // the member name, and Odin still verifies the full signature.
        return name, member, 0
    }
    return name, nil, 0
}
