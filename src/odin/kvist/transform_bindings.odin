package kvist

import "core:fmt"
import "core:strings"

// Transform positions already disambiguate steps from ordinary calls.
// An initializer needs the same arity checks plus lexical and declaration
// lookup. In particular, a function named comp still denotes a function.
transform_binding_head :: proc(e: ^Emitter, form: CST_Form, owner: string = "") -> bool {
    head := decl_head_name(form)
    if head == "" || form.items[0].local_call { return false }
    if head != "comp" {
        kind, step := transform_step_kind(head, e)
        if !step || len(form.items) != (1 if kind == .Distinct else 2) { return false }
    }
    // A library macro may already have selected the transform grammar.
    // A binding at its use site must not reinterpret that selection.
    if form.items[0].resolved_transform_head { return true }
    name := map_name(head)
    defer delete(name)
    if _, local := lookup_local_type(e, name); local { return false }
    // A qualified step has already passed transform_step_kind's check
    // that it denotes a recognized collection operation.
    if strings.contains(head, "__") { return true }
    // Imported declarations have already qualified their own functions.
    // A consumer's unqualified comp or take must not capture this call.
    if strings.contains(owner, "__") && form.items[0].source_text == "" { return true }
    ensure_emitter_indexes(e)
    return !(name in e.decl_indices) && !(name in e.source_indices)
}

// A simple symbol on the right of def can have been parsed as a type
// alias. Only resolve such an alias if it names a known transform.
transform_alias_target :: proc(decl: IR_Decl) -> string {
    if decl.kind != .Const || decl.const_decl.has_ty { return "" }
    if decl.const_decl.is_type_alias { return decl.const_decl.type_alias }
    if decl.const_decl.value.kind == .Symbol { return map_name(decl.const_decl.value.text) }
    return ""
}

lower_global_transforms :: proc(e: ^Emitter) -> [dynamic]int {
    bindings: [dynamic]int
    has_transform := false
    for &decl, i in e.decls {
        if decl.kind == .Transform { has_transform = true }
        if decl.kind != .Const || decl.const_decl.has_ty || decl.const_decl.is_type_alias { continue }
        if transform_binding_head(e, decl.const_decl.value, decl.const_decl.name) { append(&bindings, i) }
    }
    if !has_transform && len(bindings) == 0 { return bindings }
    ensure_emitter_indexes(e)
    for i in bindings {
        decl := &e.decls[i]
        bind_global_transform(e, i, decl.const_decl.value)
    }
    // A forward alias needs no use-site lookup. Preserve its source span
    // and follow the target through the ordinary composition resolver.
    for changed := true; changed; {
        changed = false
        for &decl, i in e.decls {
            target := transform_alias_target(decl)
            if target == "" || !(target in e.transform_indices) { continue }
            ref := decl.const_decl.value
            if ref.kind != .Symbol { ref = {kind = .Symbol, text = target, span = decl.span} }
            bind_global_transform(e, i, transform_comp_spec_from_forms({ref}, ref.span))
            append(&bindings, i)
            changed = true
        }
    }
    return bindings
}

bind_global_transform :: proc(e: ^Emitter, i: int, spec: CST_Form) {
    decl := &e.decls[i]
    name := decl.const_decl.name
    decl.kind = .Transform
    decl.transform_decl = {name = name, spec = spec}
    decl.const_decl = {}
    delete_key(&e.const_indices, name)
    delete_key(&e.decl_indices, name)
    e.transform_indices[name] = i
}

// A def binds configuration once. Re-evaluating a call or a mutable
// variable at each consumer would silently give deftransform semantics.
transform_initializer_value :: proc(e: ^Emitter, value: CST_Form) -> (CST_Form, bool) {
    // Resolve a named constant now, before any consumer's local scope
    // can shadow it. Bound traversal also handles cyclic aliases.
    current := value
    for _ in 0..=len(e.decls) {
        if current.kind != .Symbol { return current, true }
        name := map_name(current.text)
        defer delete(name)
        idx, known := e.const_indices[name]
        if !known { break }
        constant := &e.decls[idx].const_decl
        current = constant.value
        if constant.is_type_alias { current = {kind = .Symbol, text = constant.type_alias} }
    }
    return {}, false
}

// Only complete constructors can be replayed safely. An omitted field
// might run a default expression in the scope of each consumer.
freeze_library_configuration :: proc(e: ^Emitter, arg: ^CST_Form, depth: int = 0) -> bool {
    // Bound recursive constructors as well as plain symbol aliases.
    if depth > 16 { return false }
    value, known := transform_initializer_value(e, arg^)
    if !known { return false }
    if value.kind == .Number || value.kind == .Bool {
        arg.kind, arg.text = value.kind, value.text
        return true
    }
    head := decl_head_name(value)
    if head == "" { return false }
    name := map_name(head)
    defer delete(name)
    index, found := e.decl_indices[name]
    if !found || e.decls[index].kind != .Struct { return false }
    record := &e.decls[index].struct_decl
    // Copy every level before replacing symbols. Named initializers may
    // also be emitted as ordinary values with their original fields.
    copy := transform_copy_form(value)
    copy.span = arg.span
    arg^ = copy
    args := arg.items[1:]
    named := struct_args_use_named_fields(args)
    if len(args) != len(record.fields) * (2 if named else 1) { return false }
    for &field, i in args {
        if named && i%2 == 0 { continue }
        if !freeze_library_configuration(e, &field, depth+1) { return false }
    }
    return true
}

check_transform_configuration :: proc(
    e: ^Emitter, owner: ^IR_Decl, form: CST_Form, checked: ^map[string]bool,
) -> (Compile_Error, bool) {
    if form.kind == .Symbol {
        name := map_name(form.text)
        defer delete(name)
        if idx, found := e.transform_indices[name]; found && !checked^[name] {
            target := &e.decls[idx]
            checked^[target.transform_decl.name] = true
            return check_transform_configuration(e, target, target.transform_decl.spec, checked)
        }
        return {}, true
    }
    head := decl_head_name(form)
    if head == "comp" {
        for step in form.items[1:] {
            if err, ok := check_transform_configuration(e, owner, step, checked); !ok { return err, false }
        }
    } else if head == "experimental-step" {
        if err, ok := library_stage_shape(form); !ok {
            err.source_path, err.source_file = owner.source_path, owner.source_file
            return err, false
        }
        arg := &form.items[1].items[4]
        if !freeze_library_configuration(e, arg) {
            return {message = "global library step requires a static argument. Supply all fields or use let for a runtime value", span = arg.span,
                    source_path = owner.source_path, source_file = owner.source_file}, false
        }
    } else if kind, known := transform_step_kind(head, e); known && transform_count_step(kind) && len(form.items) == 2 {
        value := &form.items[1]
        literal, ok := transform_initializer_value(e, value^)
        if !ok || literal.kind != .Number {
            return {
                message = fmt.tprintf("global transform %s requires a static limit. Use let for a runtime limit or deftransform to evaluate it per use", extension_display_name(head)),
                span = value.span, source_path = owner.source_path, source_file = owner.source_file,
            }, false
        }
        value.kind, value.text = .Number, literal.text
    }
    return {}, true
}

lower_checked_global_transforms :: proc(e: ^Emitter) -> (Compile_Error, bool) {
    bindings := lower_global_transforms(e)
    defer delete(bindings)
    if len(bindings) > 0 {
        checked := make(map[string]bool, context.temp_allocator)
        for i in bindings {
            decl := &e.decls[i]
            if err, ok := check_transform_configuration(e, decl, decl.transform_decl.spec, &checked); !ok {
                return err, false
            }
        }
    }
    return {}, true
}

lower_transform_bindings :: proc(decls: []IR_Decl) -> (Compile_Error, bool) {
    e := Emitter{decls = decls}
    if err, ok := lower_checked_global_transforms(&e); !ok { return err, false }
    return lower_local_transforms(&e)
}
