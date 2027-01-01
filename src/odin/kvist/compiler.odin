package kvist

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "core:sync"
import "core:time"
import "base:runtime"

Repl_Context_Expansion_Cache :: struct {
    key:      string,
    expanded: [dynamic]CST_Top_Form,
    macros:   [dynamic]User_Macro,
    aliases:  [dynamic]Alias_Prefix,
}

repl_context_expansion_cache: Repl_Context_Expansion_Cache
repl_context_expansion_cache_mutex: sync.RW_Mutex

repl_context_cache_top_form_clone :: proc(top: CST_Top_Form) -> CST_Top_Form {
    cloned := clone_cst_top_form(top)
    cloned.source_path = strings.clone(top.source_path)
    cloned.source_file = strings.clone(top.source_file)
    return cloned
}

clone_alias_prefix :: proc(alias: Alias_Prefix) -> Alias_Prefix {
    return Alias_Prefix{
        alias = strings.clone(alias.alias),
        prefix = strings.clone(alias.prefix),
        raw_prefix = strings.clone(alias.raw_prefix),
        exports = clone_string_slice(alias.exports[:]),
        raw_exports = clone_string_slice(alias.raw_exports[:]),
        refer_names = clone_string_slice(alias.refer_names[:]),
        referred_protocols = clone_string_slice(alias.referred_protocols[:]),
        core_import = alias.core_import,
        preserve_qualified_calls = alias.preserve_qualified_calls,
        allow_unqualified_exports = alias.allow_unqualified_exports,
    }
}

repl_context_expansion_cache_clear :: proc() {
    delete(repl_context_expansion_cache.key)
    for &top in repl_context_expansion_cache.expanded {
        delete(top.source_path)
        delete(top.source_file)
        delete_cst_top_form(&top)
    }
    delete(repl_context_expansion_cache.expanded)
    delete_user_macro_slice(&repl_context_expansion_cache.macros)
    alias_prefix_slice_delete(&repl_context_expansion_cache.aliases)
    repl_context_expansion_cache = {}
}

repl_context_expansion_cache_borrow :: proc(
    key: string,
) -> (
    expanded: []CST_Top_Form,
    macros: []User_Macro,
    aliases: []Alias_Prefix,
    found: bool,
) {
    if key == "" {
        return nil, nil, nil, false
    }
    sync.rw_mutex_shared_lock(&repl_context_expansion_cache_mutex)
    if repl_context_expansion_cache.key != key {
        sync.rw_mutex_shared_unlock(&repl_context_expansion_cache_mutex)
        return nil, nil, nil, false
    }
    return repl_context_expansion_cache.expanded[:],
           repl_context_expansion_cache.macros[:],
           repl_context_expansion_cache.aliases[:],
           true
}

repl_context_expansion_cache_release :: proc(found: bool) {
    if found {
        sync.rw_mutex_shared_unlock(&repl_context_expansion_cache_mutex)
    }
}

repl_context_expansion_cache_store :: proc(
    key: string,
    expanded: []CST_Top_Form,
    macros: []User_Macro,
    aliases: []Alias_Prefix,
) {
    if key == "" {
        return
    }
    sync.rw_mutex_guard(&repl_context_expansion_cache_mutex)
    if repl_context_expansion_cache.key == key {
        return
    }
    current_allocator := context.allocator
    context.allocator = runtime.default_context().allocator
    defer context.allocator = current_allocator
    repl_context_expansion_cache_clear()
    repl_context_expansion_cache.key = strings.clone(key)
    for top in expanded {
        append(
            &repl_context_expansion_cache.expanded,
            repl_context_cache_top_form_clone(top),
        )
    }
    for macro_decl in macros {
        append(
            &repl_context_expansion_cache.macros,
            clone_user_macro(macro_decl),
        )
    }
    for alias in aliases {
        append(
            &repl_context_expansion_cache.aliases,
            clone_alias_prefix(alias),
        )
    }
}

top_form_belongs_to_package :: proc(top: CST_Top_Form, files: []Package_File) -> bool {
    if top.source_path == "" {
        return false
    }
    for file in files {
        if top.source_path == file.path {
            return true
        }
    }
    return false
}

profile_elapsed_ns :: proc(start: time.Tick) -> i64 {
    return time.duration_nanoseconds(time.tick_since(start))
}

load_path_expanded_forms :: proc(
    path: string,
    profile: ^Compile_Profile = nil,
    extra_imports: []CST_Top_Form = nil,
    declarations_only := false,
    eval_aliases: ^[]Alias_Prefix = nil,
    eval_uses_collections := false,
    imports_dir := "", imports_key := "",
    required: map[string]bool = nil,
    indirect: ^[dynamic]CST_Top_Form = nil,
    import_inputs: []Import_Fingerprint = nil,
    root_source: ^Root_Source = nil,
) -> (expanded: [dynamic]CST_Top_Form, macros: [dynamic]User_Macro, err: Compile_Error, ok: bool) {
    load_start: time.Tick
    if profile != nil {
        load_start = time.tick_now()
    }
    direct_imports: [dynamic]string
    defer delete(direct_imports)
    members: Generated_Members
    previous_members := discovering_members
    discovering_members = &members
    defer discovering_members = previous_members
    generated := Generated_Collections{missing = required}
    counter := 0
    if program_gensym_counter != nil { counter = program_gensym_counter^ }
    imports := Root_Imports{dir = imports_dir, key = imports_key, profile = profile, inputs = import_inputs}
    loaded, err_load, ok_load := load_root_file_forms(
        path, extra_imports, &direct_imports if STATIC_PROTOCOLS else nil, eval_aliases, eval_uses_collections, &imports, &generated, root_source,
    )
    if profile != nil {
        profile.imports_reused = imports.reused
        profile.load_and_resolve_ns += profile_elapsed_ns(load_start)
    }
    if !ok_load {
        return expanded, macros, err_load, false
    }
    if !loaded.has_package {
        loaded.has_package = true
        loaded.package_decl = synthetic_package_decl("main")
    }
    combined: [dynamic]CST_Top_Form
    append(&combined, loaded.package_decl)
    for form in loaded.imports {
        append(&combined, form)
    }
    imports.start = len(combined)
    for form in loaded.decls {
        append(&combined, form)
    }
    macro_start: time.Tick
    if profile != nil {
        macro_start = time.tick_now()
    }
    prefix: ^Root_Imports
    if imports.path != "" && (imports.reused || len(imports.loaded.decls) > 0) { prefix = &imports }
    expanded_forms, expanded_macros, err_expand, ok_expand := macroexpand_top_forms(
        combined[:], true, path, prefix, &generated, retain_derivations = declarations_only,
    )
    if profile != nil {
        profile.macro_expansion_ns += profile_elapsed_ns(macro_start) - imports.publish_ns
    }
    if imports.retry {
        program_gensym_counter^ = counter
        return load_path_expanded_forms(path, profile, extra_imports, declarations_only, eval_aliases,
                                        eval_uses_collections, indirect = indirect, root_source = root_source)
    }
    if !ok_expand {
        return expanded, macros, err_expand, false
    }
    when CORE_COLLECTIONS {
        // Only a genuinely new call needs a second resolution. Load the
        // library in each requesting package through the normal loader,
        // preserving canonical names and the program's gensym sequence.
        if required == nil && len(generated.missing) > 0 {
            if program_gensym_counter != nil { program_gensym_counter^ = counter }
            return load_path_expanded_forms(path, profile, extra_imports, declarations_only, eval_aliases,
                                            eval_uses_collections, required = generated.missing, indirect = indirect, root_source = root_source)
        }
    }
    when STATIC_PROTOCOLS {
        owners := extension_receiver_owners(expanded_forms[:])
        defer delete(owners)
        visible := 0
        for top in expanded_forms {
            if is_extension_registration(decl_head_name(top.form)) && !extension_visible(top, direct_imports[:], owners) {
                if indirect != nil && decl_head_name(top.form) == "experimental-extend-protocol" { append(indirect, top) }
                continue
            }
            expanded_forms[visible] = top
            visible += 1
        }
        resize(&expanded_forms, visible)
    }
    if declarations_only {
        declaration_forms: [dynamic]CST_Top_Form
        for form in expanded_forms {
            if form.deferred_generator || eval_head_is_decl(eval_form_head(form.form)) {
                append(&declaration_forms, form)
            }
        }
        expanded_forms = declaration_forms
    }
    post_start: time.Tick
    if profile != nil {
        post_start = time.tick_now()
    }
    defer if profile != nil {
        profile.post_expand_resolution_ns += profile_elapsed_ns(post_start)
    }
    err_expanded_slash, ok_expanded_slash := validate_surface_package_slash_access(expanded_forms[:], loaded.source_aliases[:])
    if !ok_expanded_slash {
        return expanded, macros, err_expanded_slash, false
    }
    // Expansion rewrites qualified names only. Reuse the exports already
    // read at the entry boundary, excluding implicit and interactive aliases.
    aliases: [dynamic]Alias_Prefix
    for alias in imports.explicit {
        append(&aliases, Alias_Prefix{
            alias = alias.alias, prefix = alias.alias,
            raw_prefix = odin_package_import_alias(alias.alias),
            // A weak core referral can be added to an explicit alias at
            // resolution time. It does not create a k__map declaration.
            exports = imports.core_exports if alias.core_import else alias.exports,
            raw_exports = alias.raw_exports,
            refer_names = alias.refer_names,
        })
    }
    private_macros := collect_private_macro_decl_names(expanded_forms[:])
    defer delete(private_macros)
    rewritten_expanded: [dynamic]CST_Top_Form
    for top in expanded_forms {
        if !top_form_belongs_to_package(top, imports.files) {
            append(&rewritten_expanded, top)
            continue
        }
        rewritten, err_rewrite, ok_rewrite := rewrite_top_form(top, nil, private_macros[:], aliases[:], "")
        if !ok_rewrite {
            return expanded, macros, err_rewrite, false
        }
        append(&rewritten_expanded, rewritten)
    }
    expanded = normalize_expanded_top_forms(rewritten_expanded[:])
    macros = expanded_macros
    return expanded, macros, Compile_Error{}, true
}

load_path_program :: proc(
    path: string,
    profile: ^Compile_Profile = nil,
    expanded_out: ^[]CST_Top_Form = nil,
    imports_dir := "", imports_key := "", import_inputs: []Import_Fingerprint = nil,
    root_source: ^Root_Source = nil,
) -> (AST_Program, Compile_Error, bool) {
    // A complete file program has its own expansion scope. Rebuilds must
    // produce identical names for hashing without resetting the REPL's sequence.
    counter := 0
    previous_counter := program_gensym_counter
    program_gensym_counter = &counter
    defer program_gensym_counter = previous_counter

    indirect: [dynamic]CST_Top_Form
    defer delete(indirect)
    expanded, _, err_expand, ok_expand := load_path_expanded_forms(
        path, profile, imports_dir = imports_dir, imports_key = imports_key, indirect = &indirect, import_inputs = import_inputs, root_source = root_source,
    )
    if !ok_expand {
        return AST_Program{}, err_expand, false
    }
    if expanded_out != nil {
        expanded_out^ = expanded[:]
    }
    parse_start: time.Tick
    if profile != nil {
        parse_start = time.tick_now()
    }
    program, err, ok := parse_program(expanded[:])
    when STATIC_PROTOCOLS {
        if ok && len(indirect) > 0 { note_indirect_adapters(program.decls[:], indirect[:]) }
    }
    if profile != nil {
        profile.ast_parse_ns += profile_elapsed_ns(parse_start)
    }
    return program, err, ok
}

compile_program_with_map :: proc(program: AST_Program, profile: ^Compile_Profile = nil) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    lower_start: time.Tick
    if profile != nil {
        lower_start = time.tick_now()
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if profile != nil {
        profile.lowering_ns += profile_elapsed_ns(lower_start)
    }
    if !ok_lower {
        return result, clone_compile_error(err_lower, result_allocator), false
    }
    temp_result, err_emit, ok_emit := emit_ir_program_with_source_map(lowered, profile)
    if !ok_emit {
        return result, clone_compile_error(err_emit, result_allocator), false
    }
    result.output = strings.clone(temp_result.output, result_allocator)
    result.ownership_plan_adoptions = temp_result.ownership_plan_adoptions
    context.allocator = result_allocator
    for entry in temp_result.source_map {
        append(&result.source_map, clone_source_map_entry(entry, result_allocator))
    }
    for warning in temp_result.warnings {
        append(&result.warnings, clone_compile_warning(warning, result_allocator))
    }
    return result, Compile_Error{}, true
}

compile_program_eval_with_map :: proc(program: AST_Program, eval_source: string, no_print: bool = false) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    eval_form, err_eval, ok_eval := read_single_eval_form(eval_source)
    if !ok_eval {
        return result, err_eval, false
    }
    return compile_program_eval_form_with_map(program, eval_form, no_print, eval_source = eval_source)
}

compile_program_eval_form_with_map :: proc(
    program: AST_Program,
    eval_form: CST_Form,
    no_print: bool = false,
    profile: ^Compile_Profile = nil,
    repl_generation := false,
    repl_prior_proc_names: []string = nil,
    repl_current_proc_names: []string = nil,
    repl_has_runtime := true,
    repl_value_names: []string = nil,
    repl_current_value_names: []string = nil,
    repl_var_names: []string = nil,
    repl_current_var_names: []string = nil,
    repl_recent_result_types: []string = nil,
    repl_inspect_only := false,
    repl_inspection_source_slot := "",
    repl_inspection_source_type := "",
    repl_inspection_result_slot := "",
    repl_inspection_page_offset := 0,
    repl_inspection_page_limit := 0,
    repl_debug_capture_values := true,
    eval_source := "",
) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    lower_start: time.Tick
    if profile != nil {
        lower_start = time.tick_now()
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if profile != nil {
        profile.lowering_ns += profile_elapsed_ns(lower_start)
    }
    if !ok_lower {
        return result, clone_compile_error(err_lower, result_allocator), false
    }

    temp_result: Emit_Result
    err_emit: Compile_Error
    ok_emit: bool
    eval_head := eval_form_head(eval_form)
    if repl_generation {
        repl_value_names := repl_without_transforms(repl_value_names, lowered.decls[:])
        repl_current_value_names := repl_without_transforms(repl_current_value_names, lowered.decls[:])
        for repl_current_proc_name in repl_current_proc_names {
            current_decl: ^Proc_Decl
            for &decl in lowered.decls {
                if decl.kind == .Proc && decl.proc_decl.name == repl_current_proc_name {
                    current_decl = &decl.proc_decl
                }
            }
            if current_decl == nil || !repl_proc_is_concrete(current_decl) {
                return result, clone_compile_error(Compile_Error{
                    message = "persistent REPL defn currently requires concrete parameter and result types",
                    span = eval_form.span,
                }, result_allocator), false
            }
        }
        for value_name in repl_current_value_names {
            current_decl: ^Const_Decl
            for &decl in lowered.decls {
                if decl.kind == .Const && decl.const_decl.name == value_name {
                    current_decl = &decl.const_decl
                }
            }
            if current_decl == nil ||
               !current_decl.has_ty ||
               !repl_storage_type_supported(
                   lowered,
                   current_decl.ty,
                   allow_dynamic_array = true,
                   allow_slice = true,
               ) {
                message :=
                    "persistent REPL def requires an explicit retainable value type"
                if current_decl != nil &&
                   current_decl.has_ty &&
                   repl_storage_type_requires_lifecycle(
                       lowered,
                       current_decl.ty,
                    ) {
                    message =
                        "persistent REPL def with a pointer, foreign view, or opaque resource requires an owned copy until explicit lifecycle adapters are available"
                }
                return result, clone_compile_error(Compile_Error{
                    message = message,
                    span = eval_form.span,
                }, result_allocator), false
            }
        }
        for var_name in repl_current_var_names {
            current_decl: ^Var_Decl
            for &decl in lowered.decls {
                if decl.kind == .Var && decl.var_decl.name == var_name {
                    current_decl = &decl.var_decl
                }
            }
            if current_decl == nil ||
               !current_decl.has_ty ||
               !repl_storage_type_supported(
                   lowered,
                   current_decl.ty,
                   allow_dynamic_array = true,
                   allow_slice = true,
               ) {
                message :=
                    "persistent REPL defvar requires an explicit retainable value type"
                if current_decl != nil &&
                   current_decl.has_ty &&
                   repl_storage_type_requires_lifecycle(
                       lowered,
                       current_decl.ty,
                    ) {
                    message =
                        "persistent REPL defvar with a pointer, foreign view, or opaque resource requires an owned copy until explicit lifecycle adapters are available"
                }
                return result, clone_compile_error(Compile_Error{
                    message = message,
                    span = eval_form.span,
                }, result_allocator), false
            }
        }
        temp_result, err_emit, ok_emit = emit_eval_program_with_source_map(
            lowered,
            eval_form,
            no_print,
            true,
            repl_prior_proc_names,
            repl_current_proc_names,
            repl_has_runtime,
            repl_value_names,
            repl_current_value_names,
            repl_var_names,
            repl_current_var_names,
            repl_recent_result_types,
            repl_inspect_only,
            repl_inspection_source_slot,
            repl_inspection_source_type,
            repl_inspection_result_slot,
            repl_inspection_page_offset,
            repl_inspection_page_limit,
            repl_debug_capture_values,
            profile,
        )
    } else if eval_head_is_decl(eval_head) {
            eval_decl, err_decl, ok_decl := parse_decl(CST_Top_Form{form = eval_form})
            if !ok_decl {
                return result, clone_compile_error(err_decl, result_allocator), false
            }
            eval_decl.source_file = eval_source
            temp_result, err_emit, ok_emit = emit_eval_decl_program_with_source_map(lowered, IR_Decl(eval_decl))
    } else {
        temp_result, err_emit, ok_emit = emit_eval_program_with_source_map(
            lowered,
            eval_form,
            no_print,
            repl_generation,
            repl_prior_proc_names,
        )
    }
    if !ok_emit {
        return result, clone_compile_error(err_emit, result_allocator), false
    }
    result.output = strings.clone(temp_result.output, result_allocator)
    result.ownership_plan_adoptions = temp_result.ownership_plan_adoptions
    context.allocator = result_allocator
    for entry in temp_result.source_map {
        append(&result.source_map, clone_source_map_entry(entry, result_allocator))
    }
    for warning in temp_result.warnings {
        append(&result.warnings, clone_compile_warning(warning, result_allocator))
    }
    return result, Compile_Error{}, true
}

compile_source :: proc(source: string) -> (output: string, err: Compile_Error, ok: bool) {
    result, err_result, ok_result := compile_source_with_map(source)
    if !ok_result {
        return "", err_result, false
    }
    defer source_map_slice_delete(result.source_map)
    defer compile_warning_slice_delete(result.warnings)
    return result.output, {}, true
}

// The in-memory compiler and eval entry points share the same expansion
// and collection discovery as file compilation.
expand_root_source :: proc(
    forms: []CST_Top_Form, eval: ^CST_Form = nil, required: map[string]bool = nil, anchor_path := ".",
) -> (normalized: [dynamic]CST_Top_Form, macros: [dynamic]User_Macro, loaded: Loaded_Forms, err: Compile_Error, ok: bool) {
    members: Generated_Members
    previous_members := discovering_members
    discovering_members = &members
    defer discovering_members = previous_members
    generated := Generated_Collections{missing = required}
    loaded, err, ok = load_root_source_forms(forms, &generated, eval, anchor_path)
    if !ok { return }
    if !loaded.has_package {
        loaded.has_package = true
        loaded.package_decl = synthetic_package_decl("main")
    }
    combined: [dynamic]CST_Top_Form
    append(&combined, loaded.package_decl)
    for form in loaded.imports {
        append(&combined, form)
    }
    for form in loaded.decls {
        append(&combined, form)
    }
    expanded: [dynamic]CST_Top_Form
    expanded, macros, err, ok = macroexpand_top_forms(combined[:], true, anchor_path, generated = &generated)
    if !ok { return }
    when CORE_COLLECTIONS {
        if required == nil && len(generated.missing) > 0 {
            return expand_root_source(forms, eval, generated.missing, anchor_path)
        }
    }
    err, ok = validate_surface_package_slash_access(expanded[:], loaded.source_aliases[:])
    if ok { normalized = normalize_expanded_top_forms(expanded[:]) }
    return
}

compile_source_with_map :: proc(source: string) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    forms, err_forms, ok_forms := read_kvist_top_forms(source)
    if !ok_forms {
        return result, clone_compile_error(err_forms, result_allocator), false
    }
    err_order, ok_order := validate_surface_top_level_order(forms[:])
    if !ok_order {
        return result, clone_compile_error(err_order, result_allocator), false
    }
    err_surface, ok_surface := validate_surface_internal_call_names(forms[:])
    if !ok_surface {
        return result, clone_compile_error(err_surface, result_allocator), false
    }
    err_slash, ok_slash := validate_surface_package_slash_access(forms[:])
    if !ok_slash {
        return result, clone_compile_error(err_slash, result_allocator), false
    }
    normalized, _, _, err_load, ok_load := expand_root_source(forms[:])
    if !ok_load {
        return result, clone_compile_error(err_load, result_allocator), false
    }
    program, err_program, ok_program := parse_program(normalized[:])
    if !ok_program {
        return result, clone_compile_error(err_program, result_allocator), false
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if !ok_lower {
        return result, clone_compile_error(err_lower, result_allocator), false
    }
    temp_result, err_emit, ok_emit := emit_ir_program_with_source_map(lowered)
    if !ok_emit {
        return result, clone_compile_error(err_emit, result_allocator), false
    }
    result.output = strings.clone(temp_result.output, result_allocator)
    result.ownership_plan_adoptions = temp_result.ownership_plan_adoptions
    context.allocator = result_allocator
    for entry in temp_result.source_map {
        append(&result.source_map, clone_source_map_entry(entry, result_allocator))
    }
    for warning in temp_result.warnings {
        append(&result.warnings, clone_compile_warning(warning, result_allocator))
    }
    return result, {}, true
}

read_single_eval_form :: proc(source: string) -> (form: CST_Form, err: Compile_Error, ok: bool) {
    forms, err_forms, ok_forms := read_top_forms_with_origin(source, .Eval)
    if !ok_forms {
        return form, err_forms, false
    }
    defer delete_borrowed_cst_top_form_slice(&forms)
    if len(forms) != 1 {
        return form, Compile_Error{message = "eval expects exactly one form", span = Span{source = .Eval}}, false
    }
    err_surface, ok_surface := validate_surface_internal_call_names(forms[:])
    if !ok_surface {
        return form, err_surface, false
    }
    err_slash, ok_slash := validate_surface_package_slash_access(forms[:])
    if !ok_slash {
        return form, err_slash, false
    }
    form = forms[0].form
    forms[0].form = {}
    return form, {}, true
}

eval_form_head :: proc(form: CST_Form) -> string {
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return ""
    }
    return form.items[0].text
}

eval_head_is_decl :: proc(head: string) -> bool {
    if EXPERIMENTAL_DERIVATION && head == "derive" { return true }
    if STATIC_PROTOCOLS && is_extension_registration(head) { return true }
    switch head {
    case "package", "import", "foreign-import", "def", "def-", "defvar", "defvar-", "defstruct", "defstruct-", "defenum", "defenum-", "defunion", "defunion-", "odin", "@exports", "defn", "defn-", "defmacro", "defmacro-", "deftransform", "deftransform-", "defiter", "defiter-":
        return true
    }
    return false
}

compile_eval_source :: proc(source, eval_source: string, no_print: bool = false) -> (output: string, err: Compile_Error, ok: bool) {
    result, err_result, ok_result := compile_eval_source_with_map(source, eval_source, no_print)
    if !ok_result {
        return "", err_result, false
    }
    defer source_map_slice_delete(result.source_map)
    defer compile_warning_slice_delete(result.warnings)
    return result.output, {}, true
}

compile_eval_source_with_map :: proc(source, eval_source: string, no_print: bool = false) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    forms, err_forms, ok_forms := read_kvist_top_forms(source)
    if !ok_forms {
        return result, clone_compile_error(err_forms, result_allocator), false
    }
    err_order, ok_order := validate_surface_top_level_order(forms[:])
    if !ok_order {
        return result, clone_compile_error(err_order, result_allocator), false
    }
    err_surface, ok_surface := validate_surface_internal_call_names(forms[:])
    if !ok_surface {
        return result, clone_compile_error(err_surface, result_allocator), false
    }
    err_slash, ok_slash := validate_surface_package_slash_access(forms[:])
    if !ok_slash {
        return result, clone_compile_error(err_slash, result_allocator), false
    }
    eval_form, err_eval, ok_eval := read_single_eval_form(eval_source)
    if !ok_eval {
        return result, clone_compile_error(err_eval, result_allocator), false
    }
    normalized, macros, loaded, err_load, ok_load := expand_root_source(forms[:], &eval_form)
    if !ok_load {
        return result, clone_compile_error(err_load, result_allocator), false
    }
    program, err_program, ok_program := parse_program(normalized[:])
    if !ok_program {
        return result, clone_compile_error(err_program, result_allocator), false
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if !ok_lower {
        return result, clone_compile_error(err_lower, result_allocator), false
    }
    stage: Compile_Time_Scope
    begin_compile_time_scope(&stage, normalized[:], macros[:])
    defer end_compile_time_scope(&stage)
    when CORE_COLLECTIONS || EXPERIMENTAL_TYPED_MACROS {
        rewritten, issue, valid := rewrite_eval_symbols(eval_form, forms[:], loaded.eval_aliases)
        if !valid { return result, clone_compile_error(issue, result_allocator), false }
        eval_form = rewritten
    }
    previous_macro_anchor := macro_eval_set_anchor(".")
    expanded_eval_form, err_eval_expand, ok_eval_expand := expand_interactive_form(eval_form, macros[:], loaded.eval_aliases, normalized[:])
    macro_eval_restore_anchor(previous_macro_anchor)
    if !ok_eval_expand {
        if err_eval_expand.span.source != .Eval {
            err_eval_expand.span = eval_form.span
        }
        return result, clone_compile_error(err_eval_expand, result_allocator), false
    }
    defer delete_cst_form(&expanded_eval_form)
    anchor_expanded_eval_spans(&expanded_eval_form, eval_form.span)
    err_eval_slash, ok_eval_slash := validate_surface_package_slash_access_form(expanded_eval_form, loaded.source_aliases[:])
    if !ok_eval_slash {
        return result, clone_compile_error(err_eval_slash, result_allocator), false
    }

    temp_result: Emit_Result
    err_emit: Compile_Error
    ok_emit: bool

    eval_head := eval_form_head(expanded_eval_form)
    if eval_head_is_decl(eval_head) {
        eval_decl, err_decl, ok_decl := parse_decl(CST_Top_Form{form = expanded_eval_form})
        if !ok_decl {
            return result, clone_compile_error(err_decl, result_allocator), false
        }
        eval_decl.source_file = eval_source
        temp_result, err_emit, ok_emit = emit_eval_decl_program_with_source_map(lowered, IR_Decl(eval_decl))
    } else {
        temp_result, err_emit, ok_emit = emit_eval_program_with_source_map(lowered, expanded_eval_form, no_print)
    }
    if !ok_emit {
        return result, clone_compile_error(err_emit, result_allocator), false
    }
    result.output = strings.clone(temp_result.output, result_allocator)
    result.ownership_plan_adoptions = temp_result.ownership_plan_adoptions
    context.allocator = result_allocator
    for entry in temp_result.source_map {
        append(&result.source_map, clone_source_map_entry(entry, result_allocator))
    }
    for warning in temp_result.warnings {
        append(&result.warnings, clone_compile_warning(warning, result_allocator))
    }
    return result, {}, true
}

anchor_expanded_eval_spans :: proc(form: ^CST_Form, enclosing_eval_span: Span) {
    anchor := enclosing_eval_span
    if form.span.source == .Eval {
        anchor = form.span
    } else {
        form.span = enclosing_eval_span
    }
    for index in 0 ..< len(form.items) {
        anchor_expanded_eval_spans(&form.items[index], anchor)
    }
}

compile_path :: proc(path: string) -> (output: string, err: Compile_Error, ok: bool) {
    result, err_result, ok_result := compile_path_with_map(path)
    if !ok_result {
        return "", err_result, false
    }
    defer source_map_slice_delete(result.source_map)
    defer compile_warning_slice_delete(result.warnings)
    source_dir, _ := os.split_path(path)
    if source_dir == "" {
        source_dir = "."
    }
    rebased, err_rebase, ok_rebase := rebase_emitted_odin_imports(result.output, source_dir)
    delete(result.output)
    if !ok_rebase {
        return "", err_rebase, false
    }
    result.output = rebased
    return result.output, {}, true
}

compile_path_with_map :: proc(
    path: string,
    profile: ^Compile_Profile = nil,
    macro_files: ^[dynamic]Macro_File_Dependency = nil,
) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := result_allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator

    reads: [dynamic]Macro_File_Dependency
    previous_reads := macro_file_reads
    macro_file_reads = &reads
    defer macro_file_reads = previous_reads

    program, err_program, ok_program := load_path_program(path, profile)
    if !ok_program {
        context.allocator = old_allocator
        return result, clone_compile_error(err_program, result_allocator), false
    }
    context.allocator = old_allocator
    err_compile: Compile_Error
    ok_compile: bool
    result, err_compile, ok_compile = compile_program_with_map(program, profile)
    if !ok_compile {
        return result, err_compile, false
    }
    copy_macro_file_reads(macro_files, reads[:])
    return result, {}, true
}

compile_path_with_package_artifacts :: proc(
    path: string,
    profile: ^Compile_Profile = nil,
    cache_dir := "",
    macro_files: ^[dynamic]Macro_File_Dependency = nil,
    imports_key := "", import_inputs: []Import_Fingerprint = nil,
) -> (result: Package_Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := result_allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator

    reads: [dynamic]Macro_File_Dependency
    previous_reads := macro_file_reads
    macro_file_reads = &reads
    defer macro_file_reads = previous_reads
    defer context.allocator = old_allocator

    expanded: []CST_Top_Form
    program, err_program, ok_program := load_path_program(path, profile, &expanded, cache_dir, imports_key, import_inputs)
    if !ok_program {
        return result, clone_compile_error(err_program, result_allocator), false
    }
    lower_start: time.Tick
    if profile != nil {
        lower_start = time.tick_now()
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if profile != nil {
        profile.lowering_ns += profile_elapsed_ns(lower_start)
    }
    if !ok_lower {
        return result, clone_compile_error(err_lower, result_allocator), false
    }
    temp_result, err_emit, ok_emit := emit_ir_program_with_package_artifacts(
        lowered,
        path,
        profile,
        cache_dir,
        reads[:],
        expanded,
    )
    if !ok_emit {
        return result, clone_compile_error(err_emit, result_allocator), false
    }

    context.allocator = result_allocator
    copy_macro_file_reads(macro_files, reads[:])
    result.packages_reused = temp_result.packages_reused
    result.packages_emitted = temp_result.packages_emitted
    result.root.output = strings.clone(temp_result.root.output, result_allocator)
    result.root.ownership_plan_adoptions = temp_result.root.ownership_plan_adoptions
    for entry in temp_result.root.source_map {
        append(&result.root.source_map, clone_source_map_entry(entry, result_allocator))
    }
    for warning in temp_result.root.warnings {
        append(&result.root.warnings, clone_compile_warning(warning, result_allocator))
    }
    for artifact in temp_result.artifacts {
        cloned := Generated_Package_Artifact{
            id = strings.clone(artifact.id, result_allocator),
            source_root = strings.clone(artifact.source_root, result_allocator),
            output = strings.clone(artifact.output, result_allocator),
        }
        for entry in artifact.source_map {
            append(&cloned.source_map, clone_source_map_entry(entry, result_allocator))
        }
        for warning in artifact.warnings {
            append(&cloned.warnings, clone_compile_warning(warning, result_allocator))
        }
        for dependency in artifact.dependencies {
            append(&cloned.dependencies, strings.clone(dependency, result_allocator))
        }
        append(&result.artifacts, cloned)
    }
    return result, {}, true
}

rebase_emitted_odin_imports :: proc(source, output_dir: string) -> (output: string, err: Compile_Error, ok: bool) {
    canonical_output_dir, output_dir_err, output_dir_ok := canonicalize_generated_output_dir(output_dir)
    if !output_dir_ok {
        return "", output_dir_err, false
    }
    defer delete(canonical_output_dir)

    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)

    changed := false
    line_start := 0
    for i := 0; i <= len(source); i += 1 {
        if i < len(source) && source[i] != '\n' {
            continue
        }

        line := source[line_start:i]
        rewritten := line
        if strings.has_prefix(line, "import ") {
            first_quote := strings.index(line, "\"")
            if first_quote >= 0 {
                rest := line[first_quote+1:]
                second_quote := strings.index(rest, "\"")
                if second_quote >= 0 {
                    import_path := unquote_string(line[first_quote:first_quote+second_quote+2])
                    defer delete(import_path)
                    if os.is_absolute_path(import_path) {
                        canonical_import_path, import_path_err := os.get_absolute_path(import_path, context.allocator)
                        if import_path_err != nil {
                            strings.write_string(&builder, rewritten)
                            if i < len(source) {
                                strings.write_byte(&builder, '\n')
                            }
                            line_start = i + 1
                            continue
                        }
                        relative_path, rel_err := os.get_relative_path(canonical_output_dir, canonical_import_path, context.allocator)
                        delete(canonical_import_path)
                        import_path_for_output := ""
                        if rel_err == nil {
                            import_path_for_output = relative_path
                        } else {
                            import_path_for_output = import_path
                        }
                        import_relative_path := forward_slash_path(import_path_for_output)
                        if rel_err == nil {
                            delete(relative_path)
                        }
                        rewritten = fmt.tprintf("%s%q%s", line[:first_quote], import_relative_path, rest[second_quote+1:])
                        delete(import_relative_path)
                        changed = true
                    }
                }
            }
        }
        strings.write_string(&builder, rewritten)
        if i < len(source) {
            strings.write_byte(&builder, '\n')
        }
        line_start = i + 1
    }

    if changed {
        return strings.clone(strings.to_string(builder)), Compile_Error{}, true
    }
    return strings.clone(source), Compile_Error{}, true
}

rebase_emitted_odin_imports_for_output_path :: proc(source, output_path: string) -> (output: string, err: Compile_Error, ok: bool) {
    output_dir, _ := os.split_path(output_path)
    if output_dir == "" {
        output_dir = "."
    }
    return rebase_emitted_odin_imports(source, output_dir)
}

forward_slash_path :: proc(path: string) -> string {
    normalized, allocated := strings.replace_all(path, "\\", "/", context.allocator)
    if allocated {
        return normalized
    }
    return strings.clone(path)
}

canonicalize_generated_output_dir :: proc(path: string) -> (canonical: string, err: Compile_Error, ok: bool) {
    if path == "" || path == "." {
        canonical, canonical_err := os.get_absolute_path(".", context.allocator)
        if canonical_err != nil {
            return "", Compile_Error{message = "could not canonicalize generated Odin output directory: ."}, false
        }
        return canonical, Compile_Error{}, true
    }
    if os.exists(path) {
        canonical, canonical_err := os.get_absolute_path(path, context.allocator)
        if canonical_err != nil {
            return "", Compile_Error{message = fmt.tprintf("could not canonicalize generated Odin output directory: %s", path)}, false
        }
        return canonical, Compile_Error{}, true
    }

    parent, leaf := os.split_path(path)
    if leaf == "" {
        return "", Compile_Error{message = fmt.tprintf("could not canonicalize generated Odin output directory: %s", path)}, false
    }
    if parent == "" || parent == path {
        parent = "."
    }

    canonical_parent, parent_err, parent_ok := canonicalize_generated_output_dir(parent)
    if !parent_ok {
        return "", parent_err, false
    }
    joined, join_err := os.join_path({canonical_parent, leaf}, context.allocator)
    delete(canonical_parent)
    if join_err != nil {
        return "", Compile_Error{message = fmt.tprintf("could not canonicalize generated Odin output directory: %s", path)}, false
    }
    cleaned, clean_err := os.clean_path(joined, context.allocator)
    delete(joined)
    if clean_err != nil {
        return "", Compile_Error{message = fmt.tprintf("could not canonicalize generated Odin output directory: %s", path)}, false
    }
    return cleaned, Compile_Error{}, true
}

compile_eval_path :: proc(path, eval_source: string, no_print: bool = false) -> (output: string, err: Compile_Error, ok: bool) {
    result, err_result, ok_result := compile_eval_path_with_map(path, eval_source, no_print)
    if !ok_result {
        return "", err_result, false
    }
    defer source_map_slice_delete(result.source_map)
    defer compile_warning_slice_delete(result.warnings)
    return result.output, {}, true
}

compile_eval_path_with_map :: proc(
    path,
    eval_source: string,
    no_print: bool = false,
    profile: ^Compile_Profile = nil,
    repl_generation := false,
    repl_session_source := "",
    repl_recent_result_types: []string = nil,
    repl_inspect_only := false,
    repl_inspection_source_slot := "",
    repl_inspection_source_type := "",
    repl_inspection_result_slot := "",
    repl_inspection_page_offset := 0,
    repl_inspection_page_limit := 0,
    repl_debug_capture_values := true,
    repl_context_cache_key := "",
    repl_execution_plan: ^Repl_Execution_Plan = nil,
    repl_stale_proc_names: []string = nil,
    repl_scalar_invokes: []Repl_Scalar_Invoke_Metadata = nil,
    repl_incremental_program: ^Repl_Incremental_Program = nil,
    read_macro_files: ^bool = nil,
    repl_generators: ^Repl_Generator_Context = nil,
    repl_committed_generators: map[string]int = nil,
) -> (result: Emit_Result, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := result_allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator

    reads: [dynamic]Macro_File_Dependency
    previous_reads := macro_file_reads
    macro_file_reads = &reads
    defer macro_file_reads = previous_reads
    defer if read_macro_files != nil {
        read_macro_files^ = len(reads) != 0
    }

    eval_form: CST_Form
    repl_batch: Repl_Batch
    repl_destinations: map[string]int
    repl_retained_forms: [dynamic]CST_Top_Form
    repl_import_forms: [dynamic]CST_Top_Form
    err_eval: Compile_Error
    ok_eval: bool
    generators: Repl_Generator_Context
    if repl_generation {
        when EXPERIMENTAL_TYPED_MACROS {
            if repl_generators != nil {
                generators = repl_generators^
            } else {
                generators = repl_generator_context_borrow(path, repl_session_source, eval_source)
            }
            repl_destinations = generators.destinations
        }
        retained_forms, err_session, ok_session :=
            repl_session_forms(repl_session_source, &repl_destinations, repl_committed_generators)
        if !ok_session {
            context.allocator = old_allocator
            return result, clone_compile_error(err_session, result_allocator), false
        }
        repl_retained_forms = retained_forms
        repl_batch, err_eval, ok_eval = read_repl_batch(eval_source, repl_destinations, repl_retained_forms[:])
        eval_form = repl_batch.eval_form
    } else {
        eval_form, err_eval, ok_eval = read_single_eval_form(eval_source)
    }
    if !ok_eval {
        context.allocator = old_allocator
        return result, clone_compile_error(err_eval, result_allocator), false
    }
    if repl_generation {
        all_import_forms: [dynamic]CST_Top_Form
        for top in repl_retained_forms {
            if eval_form_head(top.form) == "import" {
                append(&all_import_forms, top)
            }
        }
        for definition in repl_batch.definitions {
            if eval_form_head(definition) == "import" {
                append(&all_import_forms, CST_Top_Form{form = definition})
            }
        }
        repl_import_forms = repl_active_imports(all_import_forms[:])
    }
    expanded_forms: [dynamic]CST_Top_Form
    macros: [dynamic]User_Macro
    aliases: []Alias_Prefix
    context_cache_key :=
        repl_context_cache_key if repl_generation && !generators.bypass_prompt_cache else ""
    eval_uses_collections := false
    when CORE_COLLECTIONS {
        eval_uses_collections = core_collection_call(eval_form) || uses_core_collections(repl_retained_forms[:]) ||
                                has_macro_definition(repl_retained_forms[:])
        for definition in repl_batch.definitions {
            if is_defmacro_form(definition) || core_collection_call(definition) { eval_uses_collections = true }
        }
        if eval_uses_collections && context_cache_key != "" {
            context_cache_key = fmt.tprintf("%s:core-collections", context_cache_key)
        }
    }
    cached_expanded, cached_macros, cached_aliases, context_cache_hit :=
        repl_context_expansion_cache_borrow(context_cache_key)
    defer repl_context_expansion_cache_release(context_cache_hit)
    err_program: Compile_Error
    ok_program := context_cache_hit
    if context_cache_hit {
        // The shared cache lock keeps nested CST, macro, and alias storage
        // alive. Only the small top-level headers are copied so session forms
        // can be appended without mutating the cached slice.
        append(&expanded_forms, ..cached_expanded)
        append(&macros, ..cached_macros)
        aliases = cached_aliases
    } else {
        expanded_forms, macros, err_program, ok_program =
            load_path_expanded_forms(
                path,
                profile,
                repl_import_forms[:],
                declarations_only = repl_generation,
                eval_aliases = &aliases,
                eval_uses_collections = eval_uses_collections,
            )
    }
    if !ok_program {
        context.allocator = old_allocator
        return result, clone_compile_error(err_program, result_allocator), false
    }
    if !context_cache_hit {
        if repl_generation {
            for &top in expanded_forms {
                if top.deferred_generator { continue }
                rewrite_repl_stream_output_form(&top.form)
            }
        }
        // An unchanged REPL context key does not imply unchanged macro input.
        if len(reads) == 0 {
            repl_context_expansion_cache_store(
                context_cache_key,
                expanded_forms[:],
                macros[:],
                aliases,
            )
        }
    }
    context_form_count := len(expanded_forms)
    alias_names := alias_prefix_names(aliases)
    defer delete(alias_names)
    if repl_generation {
        for top in repl_retained_forms {
            if !is_defmacro_form(top.form) {
                continue
            }
            macro_decl, err_macro, ok_macro := parse_user_macro_decl(top)
            if !ok_macro {
                context.allocator = old_allocator
                return result, clone_compile_error(err_macro, result_allocator), false
            }
            append(&macros, macro_decl)
        }
        for definition in repl_batch.definitions {
            if !is_defmacro_form(definition) {
                continue
            }
            macro_decl, err_macro, ok_macro := parse_user_macro_decl(
                CST_Top_Form{form = definition},
            )
            if !ok_macro {
                context.allocator = old_allocator
                return result, clone_compile_error(err_macro, result_allocator), false
            }
            append(&macros, macro_decl)
        }
    }
    // Session declarations can shadow an explicitly referred macro or
    // an automatic core operation. Recompute after every edit.
    session_locals, prior_locals: Rewrite_Locals
    when CORE_COLLECTIONS {
        names := collect_local_decl_names(expanded_forms[:])
        defer delete(names)
        prior_locals = index_rewrite_locals(names[:], expanded_forms[:])
        if prior_locals.declarations == nil { prior_locals.declarations = make(map[string]Rewrite_Declaration) }
        session_locals = index_rewrite_locals(names[:], expanded_forms[:])
        if session_locals.declarations == nil { session_locals.declarations = make(map[string]Rewrite_Declaration) }
        for top in repl_retained_forms {
            if name, known := decl_symbol_name(top.form); known { session_locals.declarations[name] = rewrite_declaration_kind(top.form) }
        }
        for definition in repl_batch.definitions {
            if name, known := decl_symbol_name(definition); known { session_locals.declarations[name] = rewrite_declaration_kind(definition) }
        }
    }
    defer delete(session_locals.declarations)
    defer delete(prior_locals.declarations)
    context_aliases := aliases
    aliases = repl_collection_aliases(context_aliases, &session_locals)
    eval_form_rewritten, err_rewrite_eval, ok_rewrite_eval := rewrite_form_symbols(eval_form, &session_locals, aliases, "")
    if !ok_rewrite_eval {
        context.allocator = old_allocator
        return result, clone_compile_error(err_rewrite_eval, result_allocator), false
    }
    eval_form = eval_form_rewritten
    stage: Compile_Time_Scope
    stage_forms: [dynamic]CST_Top_Form
    defer delete(stage_forms)
    // Native match needs the same declarations at the prompt as in a
    // file, even without user-defined typed macros. Borrow the package
    // snapshot when no session definitions can change its backing array.
    declarations := expanded_forms[:]
    interactive_count := len(repl_retained_forms)+len(repl_batch.definitions)
    if interactive_count > 0 {
        append(&stage_forms, ..expanded_forms[:])
        // Later session declarations shadow earlier types. Only type
        // definitions, aliases and compile-time helpers need rewriting.
        for i in 0..<interactive_count {
            retained := i < len(repl_retained_forms)
            form := repl_retained_forms[i].form if retained else repl_batch.definitions[i-len(repl_retained_forms)]
            head := decl_head_name(form)
            rewrite := head == "defstruct" || head == "defstruct-" || head == "defenum" || head == "defenum-" ||
                       head == "defunion" || head == "defunion-" ||
                       ((head == "def" || head == "def-") && len(form.items) == 3 && form.items[2].kind == .Symbol) ||
                       (EXPERIMENTAL_TYPED_MACROS && (head == "defn" || head == "defn-"))
            if rewrite {
                rewritten, issue, valid := rewrite_form_symbols(form, &session_locals, aliases, "")
                if !valid {
                    context.allocator = old_allocator
                    return result, clone_compile_error(issue, result_allocator), false
                }
                form = rewritten
            }
            append(&stage_forms, declaration_source({form = form}, true, retained, repl_session_source, eval_source))
        }
        declarations = stage_forms[:]
    }
    begin_compile_time_scope(&stage, declarations, macros[:])
    defer end_compile_time_scope(&stage)
    previous_macro_anchor := macro_eval_set_anchor(path)
    // Re-expansion can change a generated body without changing its ABI.
    // A resident scalar adapter would still call the previous native body.
    unavailable_adapters: [dynamic]string
    when EXPERIMENTAL_TYPED_MACROS {
        append(&unavailable_adapters, ..repl_stale_proc_names)
        for &top in expanded_forms {
            if !top.deferred_generator { continue }
            proc_form, issue, valid := expand_interactive_form(top.form, macros[:], context_aliases)
            if !valid {
                macro_eval_restore_anchor(previous_macro_anchor)
                context.allocator = old_allocator
                issue.source_path, issue.source_file = top.source_path, top.source_file
                return result, clone_compile_error(issue, result_allocator), false
            }
            // Replace only this submission's header. The nested tree
            // belongs to the shared context cache.
            top.form, top.deferred_generator = proc_form, false
            if name, ok := decl_symbol_name(proc_form); ok {
                append(&unavailable_adapters, map_name(name))
            }
            rewrite_repl_stream_output_form(&top.form)
        }
    }
    expanded_eval_form: CST_Form
    err_eval_expand: Compile_Error
    ok_eval_expand := false
    needs_declarations := has_function_macros(macros[:])
    if !needs_declarations {
        expanded_eval_form, err_eval_expand, ok_eval_expand = expand_interactive_form(eval_form, macros[:], aliases)
    }
    macro_eval_restore_anchor(previous_macro_anchor)
    if !needs_declarations {
        if !ok_eval_expand {
            context.allocator = old_allocator
            return result, clone_compile_error(err_eval_expand, result_allocator), false
        }
    }

    submitted_start := 0
    repl_prior_proc_names: [dynamic]string
    repl_current_proc_names: [dynamic]string
    repl_value_names: [dynamic]string
    repl_current_value_names: [dynamic]string
    repl_var_names: [dynamic]string
    repl_current_var_names: [dynamic]string
    if repl_generation {
        seen_prior := make(map[string]bool)
        for top in repl_retained_forms {
            name, _ := repl_form_decl_name(top.form, repl_destinations)
            head := eval_form_head(top.form)
            when EXPERIMENTAL_TYPED_MACROS {
                if head in repl_destinations { append(&unavailable_adapters, name) }
            }
            if !seen_prior[name] {
                seen_prior[name] = true
                if head == "defn" {
                    append(&repl_prior_proc_names, name)
                } else if head == "def" {
                    append(&repl_value_names, name)
                } else if head == "defvar" {
                    append(&repl_var_names, name)
                }
            }
            if is_defmacro_form(top.form) || head == "import" {
                continue
            }
            // Replaying an older definition must not retroactively capture
            // a helper declared later under the name of a referred macro.
            when CORE_COLLECTIONS {
                if declared, known := decl_symbol_name(top.form); known { prior_locals.declarations[declared] = rewrite_declaration_kind(top.form) }
            }
            prior_aliases := repl_collection_aliases(context_aliases, &prior_locals)
            rewritten, err_rewritten, ok_rewritten := rewrite_form_symbols(top.form, &prior_locals, prior_aliases, "")
            if !ok_rewritten {
                context.allocator = old_allocator
                return result, clone_compile_error(err_rewritten, result_allocator), false
            }
            previous_session_anchor := macro_eval_set_anchor(path)
            expanded_session, err_expanded, ok_expanded :=
                expand_interactive_form(rewritten, macros[:], prior_aliases, expanded_forms[:])
            macro_eval_restore_anchor(previous_session_anchor)
            if !ok_expanded {
                context.allocator = old_allocator
                return result, clone_compile_error(err_expanded, result_allocator), false
            }
            err_session_slash, ok_session_slash :=
                validate_surface_package_slash_access_form(expanded_session, alias_names[:])
            if !ok_session_slash {
                context.allocator = old_allocator
                return result, clone_compile_error(err_session_slash, result_allocator), false
            }
            append(&expanded_forms, CST_Top_Form{form = expanded_session})
        }

        submitted_start = len(expanded_forms)
        seen_current := make(map[string]bool)
        for definition in repl_batch.definitions {
            current_name, _ := repl_form_decl_name(definition, repl_batch.destinations)
            head := eval_form_head(definition)
            if !seen_current[current_name] {
                seen_current[current_name] = true
                if head == "defn" {
                    append(&repl_current_proc_names, current_name)
                } else if head == "def" {
                    append(&repl_current_value_names, current_name)
                } else if head == "defvar" {
                    append(&repl_current_var_names, current_name)
                }
            }
            if is_defmacro_form(definition) || head == "import" {
                continue
            }
            for i := len(repl_prior_proc_names)-1; i >= 0; i -= 1 {
                if repl_prior_proc_names[i] == current_name {
                    unordered_remove(&repl_prior_proc_names, i)
                }
            }
            for i := len(repl_value_names)-1; i >= 0; i -= 1 {
                if repl_value_names[i] == current_name {
                    unordered_remove(&repl_value_names, i)
                }
            }
            for i := len(repl_var_names)-1; i >= 0; i -= 1 {
                if repl_var_names[i] == current_name {
                    unordered_remove(&repl_var_names, i)
                }
            }
            rewritten_definition, err_definition, ok_definition :=
                rewrite_form_symbols(definition, &session_locals, aliases, "")
            if !ok_definition {
                context.allocator = old_allocator
                return result, clone_compile_error(err_definition, result_allocator), false
            }
            previous_definition_anchor := macro_eval_set_anchor(path)
            expanded_definition, err_expanded_definition, ok_expanded_definition :=
                expand_interactive_form(rewritten_definition, macros[:], aliases, expanded_forms[:])
            macro_eval_restore_anchor(previous_definition_anchor)
            if !ok_expanded_definition {
                context.allocator = old_allocator
                return result, clone_compile_error(err_expanded_definition, result_allocator), false
            }
            append(&expanded_forms, CST_Top_Form{form = expanded_definition, source_file = eval_source})
        }
    }

    // A lexical function in an expression can refer to a procedure from
    // this submission or an earlier one. Expand once their signatures
    // are available, just as for the body of an interactive definition.
    if needs_declarations {
        previous_eval_anchor := macro_eval_set_anchor(path)
        expanded_eval_form, err_eval_expand, ok_eval_expand = expand_interactive_form(eval_form, macros[:], aliases, expanded_forms[:])
        macro_eval_restore_anchor(previous_eval_anchor)
        if !ok_eval_expand {
            context.allocator = old_allocator
            return result, clone_compile_error(err_eval_expand, result_allocator), false
        }
    }
    err_eval_slash, ok_eval_slash := validate_surface_package_slash_access_form(expanded_eval_form, alias_names[:])
    if !ok_eval_slash {
        context.allocator = old_allocator
        return result, clone_compile_error(err_eval_slash, result_allocator), false
    }

    if repl_generation {
        when EXPERIMENTAL_DERIVATION {
            // Retain the request as a template. Rebuild it against the most
            // recent type layout instead of keeping an old native proc slot.
            previous := macro_eval_set_anchor(path)
            defer macro_eval_restore_anchor(previous)
            if err, ok := expand_derivation_requests(
                expanded_forms[:], macros[:], aliases = aliases, interactive = true,
                session_source = repl_session_source, eval_source = eval_source, submitted_start = submitted_start,
            ); !ok {
                context.allocator = old_allocator
                return result, clone_compile_error(err, result_allocator), false
            }
        }
        rewrite_repl_stream_output_form(&expanded_eval_form)
        for i := context_form_count; i < len(expanded_forms); i += 1 {
            rewrite_repl_stream_output_form(&expanded_forms[i].form)
        }
    }

    parse_start: time.Tick
    if profile != nil {
        parse_start = time.tick_now()
    }
    program, err_parse, ok_parse := parse_program(expanded_forms[:])
    if profile != nil {
        profile.ast_parse_ns += profile_elapsed_ns(parse_start)
    }
    if !ok_parse {
        context.allocator = old_allocator
        return result, clone_compile_error(err_parse, result_allocator), false
    }
    if repl_generation {
        program = repl_dedupe_session_decls(program)
        // Polymorphic declarations persist as compiler templates and are
        // specialized by Odin in each generation that calls them. Concrete
        // procedures use versioned runtime slots. Keeping the two paths
        // separate avoids taking an address of an unspecialized procedure
        // while preserving old native callers until explicit refresh.
        repl_filter_concrete_proc_names(
            &repl_prior_proc_names,
            program,
        )
        repl_filter_concrete_proc_names(
            &repl_current_proc_names,
            program,
        )
        // Type aliases and overload sets are compile-time declarations. They
        // persist through retained source, but unlike runtime def values they
        // do not need a cross-generation storage slot or lifecycle adapter.
        repl_filter_runtime_value_names(
            &repl_value_names,
            program,
        )
        repl_filter_runtime_value_names(
            &repl_current_value_names,
            program,
        )
    }
    all_repl_value_names: [dynamic]string
    append(&all_repl_value_names, ..repl_value_names[:])
    for name in repl_current_value_names {
        if !name_in_list(all_repl_value_names[:], name) {
            append(&all_repl_value_names, name)
        }
    }
    all_repl_var_names: [dynamic]string
    append(&all_repl_var_names, ..repl_var_names[:])
    for name in repl_current_var_names {
        if !name_in_list(all_repl_var_names[:], name) {
            append(&all_repl_var_names, name)
        }
    }
    stale_proc_names := unavailable_adapters[:] if EXPERIMENTAL_TYPED_MACROS else repl_stale_proc_names
    if repl_execution_plan != nil && repl_generation && len(reads) == 0 &&
       repl_batch.has_runtime && len(repl_batch.definitions) == 0 {
        semantic_plan, planned := repl_build_semantic_execution_plan(
            program,
            expanded_eval_form,
            repl_recent_result_types,
            all_repl_value_names[:],
            all_repl_var_names[:],
            repl_current_proc_names[:],
            stale_proc_names,
            repl_scalar_invokes,
        )
        if planned {
            cloned := Repl_Execution_Plan{
                encoded = strings.clone(
                    semantic_plan.encoded,
                    result_allocator,
                ),
                result_abi = strings.clone(
                    semantic_plan.result_abi,
                    result_allocator,
                ),
                preserves_result_history =
                    semantic_plan.preserves_result_history,
                recent_result_mask = semantic_plan.recent_result_mask,
            }
            repl_execution_plan_delete(&semantic_plan)
            repl_execution_plan^ = cloned
            context.allocator = old_allocator
            return result, Compile_Error{}, true
        }
    }
    context.allocator = old_allocator
    result, err, ok = compile_program_eval_form_with_map(
        program,
        expanded_eval_form,
        no_print,
        profile,
        repl_generation,
        repl_prior_proc_names[:],
        repl_current_proc_names[:],
        repl_batch.has_runtime if repl_generation else true,
        all_repl_value_names[:],
        repl_current_value_names[:],
        all_repl_var_names[:],
        repl_current_var_names[:],
        repl_recent_result_types,
        repl_inspect_only,
        repl_inspection_source_slot,
        repl_inspection_source_type,
        repl_inspection_result_slot,
        repl_inspection_page_offset,
        repl_inspection_page_limit,
        repl_debug_capture_values,
        eval_source,
    )
    if !ok || repl_incremental_program == nil || !repl_generation || len(reads) != 0 ||
       repl_batch.has_runtime || len(repl_batch.definitions) == 0 {
        return
    }
    definitions_are_procs := true
    for definition in repl_batch.definitions {
        if eval_form_head(definition) != "defn" {
            definitions_are_procs = false
            break
        }
    }
    if !definitions_are_procs {
        return
    }
    context.allocator = context.temp_allocator
    incremental, built := repl_build_incremental_program(
        program,
        repl_current_proc_names[:],
        stale_proc_names,
        repl_scalar_invokes,
    )
    if built {
        repl_incremental_program^ = Repl_Incremental_Program{
            encoded = strings.clone(
                incremental.encoded,
                result_allocator,
            ),
        }
        repl_incremental_program_delete(&incremental)
    }
    context.allocator = old_allocator
    return
}
