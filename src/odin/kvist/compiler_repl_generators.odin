package kvist

import "base:runtime"
import "core:fmt"
import "core:strings"

// A submission must use the same declaration boundaries for compilation,
// persistence and commit. The controller owns this snapshot until the end
// of the request. Only the target indices of committed calls survive it.
Repl_Generator_Context :: struct {
    destinations: map[string]int,
    bypass_prompt_cache: bool,
}

repl_generator_context_delete :: proc(snapshot: ^Repl_Generator_Context) {
    for head in snapshot.destinations { delete(head) }
    delete(snapshot.destinations)
    snapshot^ = {}
}

// Keep the last import for each interactive alias (or :refer path). Both
// source discovery and actual package loading must see the same selection.
repl_active_imports :: proc(forms: []CST_Top_Form) -> (imports: [dynamic]CST_Top_Form) {
    seen: map[string]bool
    for i := len(forms)-1; i >= 0; i -= 1 {
        if decl_head_name(forms[i].form) != "import" { continue }
        key, ok := repl_form_decl_name(forms[i].form)
        if !ok || seen[key] { continue }
        seen[key] = true
        append(&imports, forms[i])
    }
    for i in 0..<len(imports)/2 {
        j := len(imports)-1-i
        imports[i], imports[j] = imports[j], imports[i]
    }
    return
}

repl_generator_context :: proc(path, history, source: string) -> (snapshot: Repl_Generator_Context) {
    when !EXPERIMENTAL_TYPED_MACROS { return }
    allocator := context.allocator
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    borrowed := repl_generator_context_borrow(path, history, source)
    context.allocator = allocator
    snapshot.bypass_prompt_cache = borrowed.bypass_prompt_cache
    for name, slot in borrowed.destinations { snapshot.destinations[strings.clone(name)] = slot }
    return
}

// The compiler already owns an arena for the submission.
repl_generator_context_borrow :: proc(path, history, source: string) -> (snapshot: Repl_Generator_Context) {
    interactive: [dynamic]CST_Top_Form
    for text in ([2]string{history, source}) {
        parsed, _, valid := read_top_forms_with_origin(text, .Eval)
        // Keep the other buffer's declarations when this one is incomplete.
        // Normal compilation reports the original reader error.
        if !valid { continue }
        append(&interactive, ..parsed[:])
    }
    forms := repl_active_imports(interactive[:])
    prompt_source_imports := false
    for &top in forms {
        top.source_path = path
        if _, _, imported := source_import_alias_and_path(top.form, path); imported {
            prompt_source_imports = true
        }
    }
    has_calls := false
    for top in interactive {
        head := decl_head_name(top.form)
        if head == "import" { continue }
        if head != "" && head != "package" && !is_top_level_decl_head(head) { has_calls = true }
        append(&forms, top)
    }
    // Entry declarations and imports are visible at the prompt, even when
    // the generator has never been invoked in the entry package.
    visible: [dynamic]CST_Top_Form
    if has_calls && path != "" {
        if files, _, ok := read_root_package_files(path); ok {
            visible = flatten_package_forms(files)
        }
    }
    append(&visible, ..forms[:])
    snapshot.destinations = typed_macro_source_destinations(visible[:])
    // Only generator requests need this extra cache guard. A plain import
    // can still use the normal resident execution path.
    snapshot.bypass_prompt_cache = prompt_source_imports && len(snapshot.destinations) > 0
    return
}

// A package edit or a new import can change what an existing call means.
// Never silently move an already registered name or replay it as an expression.
repl_check_retained_generator :: proc(
    form: CST_Form, committed, visible: map[string]int,
) -> (Compile_Error, bool) {
    head := decl_head_name(form)
    if committed[head] == visible[head] { return {}, true }
    name, slot := repl_generator_target(form, committed)
    if slot == 0 { return {}, true }
    if replacement, _ := repl_generator_target(form, visible); replacement == name { return {}, true }
    return {
        message = fmt.tprintf("%s no longer generates retained function %s at this argument. Drop %s before changing the target", head, name, name),
        span = form.items[slot].span,
        source_path = REPL_SESSION_PATH,
    }, false
}
