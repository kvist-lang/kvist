package kvist

import "core:strings"

View_Reader :: struct {
    e: ^Emitter,
    view: string,
    params: []Param,
    results: []Named_Return,
    body: []CST_Form,
    depth: int,
    remaining: ^int,
}

view_argument :: proc(arg: CST_Form, name: string) -> bool {
    if decl_head_name(arg) == "__kvist_slice" && len(arg.items) >= 2 {
        return result_symbol_maps_to_name(arg.items[1], name)
    }
    return result_symbol_maps_to_name(arg, name)
}

// A local callback or stream alias must not inherit the proof for an
// unrelated declaration. Reject a competing binding even in another arm.
view_target_shadowed :: proc(scope: ^View_Reader, name: string) -> bool {
    if _, local := lookup_local_type(scope.e, name); local { return true }
    if case_type_shadowed(scope.e, name) { return true }
    for result in scope.results { if result.name == name { return true } }
    for p in scope.params { if extension_type_name(p.name) == name { return true } }
    for form in scope.body {
        if view_target_binding(form, name) { return true }
    }
    return false
}

view_target_binding :: proc(form: CST_Form, name: string) -> bool {
    if is_local_decl_head(decl_head_name(form)) && len(form.items) >= 2 &&
       result_symbol_maps_to_name(form.items[1], name) { return true }
    if form.kind == .Vector {
        for part in form.items {
            symbol := part
            symbol.text = strings.trim_left(strings.trim_suffix(part.text, ":"), "&")
            if result_symbol_maps_to_name(symbol, name) { return true }
        }
    }
    for part in form.items {
        if view_target_binding(part, name) { return true }
    }
    return false
}

// Only the recognized synchronous io.Writer boundary may consume the
// buffer without a visible Kvist body. The writer must respect that
// contract. An arbitrary foreign procedure cannot establish it by name.
check_view_argument :: proc(scope: ^View_Reader, form: CST_Form, index: int) -> Compile_Error {
    refused := Compile_Error{message = "cannot prove synchronous use of a borrowed library view. Read its elements by value or use a checked Kvist helper", span = form.items[index+1].span}
    if form.items[0].local_call || scope.depth >= 16 || scope.remaining^ <= 0 { return refused }
    scope.remaining^ -= 1
    e := scope.e
    name := map_name(form.items[0].text)
    defer delete(name)
    if view_target_shadowed(scope, name) { return refused }
    helper, found := find_proc_decl(e, name)
    if !found {
        // A constant procedure alias or a global callback can shadow len.
        if _, declared := e.decl_indices[name]; declared { return refused }
        if name == "len" && len(form.items) == 2 {
            // Top-level Odin declarations also participate in name lookup.
            for decl in e.decls {
                if decl.kind != .Raw || !strings.contains(decl.raw_text, name) { continue }
                names := collect_raw_odin_decl_names_from_source(strings.trim_space(decl.raw_text))
                defer delete_string_slice(&names)
                if contains_text(names[:], name) { return refused }
            }
            return {}
        }
        if index == 1 && len(form.items) == 3 && scope.view == "[]byte" && strings.has_suffix(name, ".write") {
            alias := strings.trim_suffix(name, ".write")
            if e.odin_import_paths[alias] == "core:io" && !view_target_shadowed(scope, alias) { return {} }
        }
        return refused
    }
    if len(helper.body) == 0 || len(helper.params) != len(form.items)-1 ||
       helper.params[index].ty != scope.view || first_keyword_arg_tail_start(form.items[1:]) >= 0 { return refused }
    record_view_dependency(e, name)
    nested := View_Reader{e, scope.view, helper.params[:], helper.returns.named[:], helper.body[:], scope.depth+1, scope.remaining}
    for child in nested.body {
        if err := library_view_read_error(child, helper.params[index].name, &nested); err.message != "" {
            return scratch_diagnostic(e, name, err)
        }
    }
    return {}
}

check_library_view_reducer :: proc(e: ^Emitter, view: string, sink: Reduction_Consumer) -> Compile_Error {
    callback := sink.reducer
    invalid := Compile_Error{message = "borrowed library view requires an immediate reducer with a plain accumulator or a named map projection", span = callback.span}
    if !type_text_is_plain_value(e, sink.result_ty) { return invalid }
    fn: Proc_Literal
    name := ""
    defer delete(name)
    if callback.kind == .Symbol {
        name = map_name(callback.text)
        if _, local := lookup_local_type(e, name); local || case_type_shadowed(e, name) { return invalid }
        decl, ok := find_proc_decl(e, name)
        if !ok { return invalid }
        record_view_dependency(e, name)
        fn = {params = decl.params, body = decl.body, returns = decl.returns}
    } else {
        parsed: bool
        fn, _, parsed = parse_proc_literal_form(callback)
        if !parsed { return invalid }
    }
    if len(fn.params) != 2 || fn.params[0].ty != sink.result_ty || fn.params[1].ty != view ||
       fn.returns.kind != .Single || fn.returns.single_ty != sink.result_ty || len(fn.body) == 0 { return invalid }
    remaining := 256
    scope := View_Reader{e, view, fn.params[:], fn.returns.named[:], fn.body[:], 0, &remaining}
    for form in fn.body {
        if issue := library_view_read_error(form, fn.params[1].name, &scope); issue.message != "" {
            if name != "" { return scratch_diagnostic(e, name, issue) }
            return issue
        }
    }
    return {}
}
