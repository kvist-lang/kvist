package kvist

// Direct and forwarded calls must agree about which native operations
// can move the backing array. Inside a helper, only that declaration's
// bindings can shadow the builtin.
storage_native_growth :: proc(e: ^Emitter, form: CST_Form, decl: ^Proc_Decl = nil) -> bool {
    if len(form.items) < 3 || form.items[0].local_call { return false }
    head := form.items[0]
    switch head.text {
    case "kvist.append": return true
    case "append", "reserve", "resize":
        if decl != nil { return procedure_uses_builtin(e, decl, head.text) }
        return native_call_is_unshadowed(e, head)
    }
    return false
}

// Relocation is independent of a parameter's cleanup contract. A single
// reachable growth site invalidates an earlier view conservatively. The
// absence of a site does not prove that an opaque call preserves storage.
storage_may_relocate :: proc(e: ^Emitter, arg: Call_Argument) -> bool {
    if e == nil || arg.decl == nil { return false }
    visited: map[Buffer_Parameter]bool
    defer delete(visited)
    return storage_relocation_reachable(e, {arg.decl, arg.slot}, &visited)
}

storage_relocation_reachable :: proc(
    e: ^Emitter, key: Buffer_Parameter, visited: ^map[Buffer_Parameter]bool,
) -> bool {
    if visited^[key] { return false }
    visited^[key] = true
    decl := key.decl
    record_view_dependency(e, decl.name)
    param := decl.params[key.slot]
    proof := Result_Path_Proof{e = e}
    frame := Result_Path_Frame{proof = &proof, key = {decl = decl}}
    for site in parameter_cleanup_sites(e, decl, key.slot) {
        form := site.form
        if storage_native_growth(e, form, decl) {
            if result_symbol_maps_to_name(form.items[1], param.name) { return true }
            continue
        }
        fn, known := result_path_callee(frame, form)
        if !known { continue }
        call := selected_arguments(fn, form.items[1:], e)
        for value, i in call.actuals {
            if !result_symbol_maps_to_name(value, param.name) { continue }
            slot, valid := call_parameter_index(call, i)
            if valid && storage_relocation_reachable(e, {fn, slot}, visited) { return true }
        }
    }
    return false
}
