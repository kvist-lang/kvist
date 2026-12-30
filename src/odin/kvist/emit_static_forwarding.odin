package kvist

import "core:fmt"
import "core:strings"

// Odin dev-2026-09 may reuse an instantiation of inner($f) when outer($f)
// forwards two different constant procedures of the same type. A nominal
// type local to outer is unique per instantiation. Pass it to a private
// copy of inner as a compile-time argument. Forward that same type through
// deeper calls. An argument introduced at the current call gets its own
// local type, even if a different argument came through a wrapper.
Callback_Origin :: struct {
    name, tag: string,
    inherited: bool,
}

static_proc_param :: proc(p: Param) -> bool {
    return strings.has_prefix(p.name, "$") && type_text_is_proc(p.ty)
}

callback_used_as_argument :: proc(name: string, form: CST_Form) -> bool {
    if form.kind == .List && len(form.items) > 0 {
        if is_symbol(form.items[0], "quote") || is_symbol(form.items[0], "quasiquote") { return false }
        for arg in form.items[1:] {
            if arg.kind != .Symbol { continue }
            mapped := map_name(arg.text)
            defer delete(mapped)
            if name == mapped { return true }
        }
    }
    for item in form.items {
        if callback_used_as_argument(name, item) { return true }
    }
    return false
}

callback_origins :: proc(e: ^Emitter, decl: Proc_Decl, forwarded: []int) -> []Callback_Origin {
    origins := make([dynamic]Callback_Origin, context.temp_allocator)
    for param, i in decl.params {
        if !static_proc_param(param) { continue }
        name := param.name[1:]
        inherited := false
        for slot in forwarded {
            if i == slot { inherited = true; break }
        }
        needed := inherited
        if !needed {
            for form in decl.body {
                if callback_used_as_argument(name, form) { needed = true; break }
            }
        }
        if needed {
            stem := fmt.tprintf("callback_type_%d", i)
            tag := transform_item_name(e, nil, decl.body[:], stem)
            append(&origins, Callback_Origin{name, tag, inherited})
        }
    }
    return origins[:]
}

// Captured and plain calls must agree on parameter identity. Each
// specialization forwards its inherited tags before its runtime values.
static_callback_arguments :: proc(
    e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form,
) -> (tags: [dynamic]string, slots: [dynamic]int) {
    if len(e.callback_origins) == 0 || e.captured_proc_specializations == nil { return }
    tags = make([dynamic]string, context.temp_allocator)
    slots = make([dynamic]int, context.temp_allocator)
    for param, i in callee.params {
        if !static_proc_param(param) || i >= len(args) || args[i].kind != .Symbol { continue }
        name := map_name(args[i].text)
        defer delete(name)
        local := lookup_local_binding(e, name)
        if local == nil || !local.static_callback { continue }
        for origin in e.callback_origins {
            if origin.name == name {
                append(&tags, origin.tag)
                append(&slots, i)
                break
            }
        }
    }
    return
}

// Odin cannot always infer the parameter of a partially polymorphic
// procedure when a second static callback depends on it. Bind the type
// before those procedures in the private forwarding signature. The tags
// still distinguish callbacks that happen to share a signature.
forwarded_callback_types :: proc(params: []Param, slots: []int) -> (names: [dynamic]string) {
    context.allocator = context.temp_allocator
    for slot in slots { append_proc_generic_candidates(&names, params[slot].ty) }
    return
}

append_forwarded_callback_types :: proc(e: ^Emitter, tags: ^[dynamic]string, params: []Param, slots: []int, args: []CST_Form) {
    candidates := forwarded_callback_types(params, slots)
    if len(candidates) == 0 { return }
    context.allocator = context.temp_allocator
    names, types: [dynamic]string
    for slot in slots {
        local := lookup_local_binding(e, map_name(args[slot].text))
        actual, _ := strings.replace_all(local.ty, "$", "", context.temp_allocator)
        _ = bind_generic_candidates_from_types(&names, &types, candidates[:], params[slot].ty, actual)
    }
    for candidate in candidates {
        // Inference omits the identity substitution A -> A.
        ty := candidate
        for name, i in names { if candidate == name { ty = types[i]; break } }
        append(tags, ty)
    }
}

static_callback_forward :: proc(
    e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form, emitted: []string, emitted_name: ^string,
) -> (string, bool) {
    tags, slots := static_callback_arguments(e, callee, args)
    if len(slots) == 0 { return "", false }
    // A call forwarding only the first procedure needs a different
    // signature from one forwarding both. Slot order is declaration order.
    spec := Captured_Proc_Specialization{
        original_name = callee.name, forwarded_decl = callee,
        forwarded_params = slots[:],
    }
    name := proc_specialization_name(spec)
    found := false
    for existing in e.captured_proc_specializations^ {
        if existing.forwarded_decl == callee && proc_specialization_name(existing) == name {
            found = true
            break
        }
    }
    if !found { append(e.captured_proc_specializations, spec) }
    append_forwarded_callback_types(e, &tags, callee.params[:], slots[:], args)
    append(&tags, ..emitted)
    if emitted_name != nil { emitted_name^ = name }
    return emit_call_text(name, tags[:]), true
}
