package kvist

import "base:runtime"
import "core:fmt"
import "core:strings"

// Public core surface backed by kvist:coll. The protocol declarations and
// adapter helpers stay qualified. count and empty? already have core macros.
CORE_COLLECTION_ALIAS :: "__kvist_core_collections"
core_collection_names := []string{
    "map", "filter", "remove", "keep", "keep-indexed", "map-indexed", "reduce", "reductions", "run!", "into", "nth", "distinct", "dedupe",
    "first", "second", "last", "take", "drop", "take-while", "drop-while", "take-nth", "interpose",
    "frequencies", "group-by", "count-if", "every?", "not-every?", "not-any?", "find", "find-index", "some",
    "identity",
}

// Ordinary functions can appear in a callback slot without an eager
// collection call. Discovery, rewriting and macro expansion use this same
// subset. Eager operations keep their arity and transform-specific rules.
core_callback_name :: proc(name: string) -> bool {
    return name == "identity"
}

// A map type, a distinct type and a transform can all look like a call.
// Check the surrounding syntax before giving a call head a core binding.
core_collection_syntax :: proc(form: CST_Form, i: int, threaded: bool) -> bool {
    head := decl_head_name(form)
    if i == 0 { return form.kind == .List }
    switch head {
    case "quote", "defmacro", "defmacro-":
        return true
    case "def", "def-":
        // A map type needs two arguments. A saved (map f) is a step
        // whose callback can itself be an automatic core referral.
        if decl_head_name(form.items[i]) == "map" && len(form.items[i].items) == 2 { return false }
        if i == len(form.items)-1 && type_alias_candidate_from_forms(form.items[:], i) { return true }
    case "into":
        // Eager into takes two values. Only the transform form can take
        // a type instead of a seed expression. Count a pending thread
        // argument before deciding whether a map here can be a type.
        if i == 1 {
            layout := transform_consumer_layout(head, len(form.items) + int(threaded))
            return layout.kind == .Collect && type_alias_candidate_form(form.items[i])
        }
    case "make", "alloc", "zero", "transmute":
        if i == 1 { return true }
    case "type-assert":
        if i == 2 { return true }
    }
    previous := form.items[i-1]
    return previous.kind == .Symbol && (strings.has_suffix(previous.text, ":") ||
        (previous.text == "->" && i > 1))
}

// A conditional thread alternates tests and steps. Only a step acquires
// the threaded argument. doto requires a list even for a unary call.
collection_thread_step :: proc(head: string, i: int) -> bool {
    if i < 2 { return false }
    return head == "->>" || head == "->" || head == "doto" || (head == "cond->" && i%2 == 1)
}

qualified_collection_name :: proc(head: string, aliases: []string, eval: bool, callback_only := false) -> bool {
    dot := strings.index(head, ".")
    if dot <= 0 || (!eval && !contains_text(aliases, head[:dot])) { return false }
    member := head[dot+1:]
    if callback_only { return core_callback_name(member) }
    return contains_text(core_collection_names, member)
}

// Both ordinary code and quasiquoted templates have the same type slots
// and threading shorthand. Keep the implicit alias out of type contexts.
collection_child_context :: proc(form: CST_Form, i: int, aliases: []Alias_Prefix, threaded: bool) -> ([]Alias_Prefix, bool) {
    when CORE_COLLECTIONS {
        if len(aliases) > 0 && aliases[len(aliases)-1].alias == CORE_COLLECTION_ALIAS {
            child := form.items[i]
            if len(child.items) > 0 {
                // A transform declaration hides eager operations such as
                // distinct. Keep ordinary callbacks and the real prefix
                // needed by explicit :refer imports.
                head := decl_head_name(form)
                if head == "deftransform" || head == "deftransform-" {
                    if !aliases[len(aliases)-1].allow_unqualified_exports { return aliases, false }
                    scoped := make([]Alias_Prefix, len(aliases), context.temp_allocator)
                    copy(scoped, aliases)
                    core := &scoped[len(scoped)-1]
                    names := make([dynamic]string, context.temp_allocator)
                    for name in core.refer_names {
                        if core_callback_name(name) { append(&names, name) }
                    }
                    core.refer_names = names
                    core.allow_unqualified_exports = len(names) > 0
                    return scoped, false
                }
                if core_collection_syntax(form, i, threaded) { return aliases[:len(aliases)-1], false }
            }
            if collection_thread_step(decl_head_name(form), i) {
                return aliases, true
            }
        }
    }
    return aliases, false
}

// Ordinary transform steps do not need the eager library. A thread step
// receives one more argument when its enclosing macro expands.
core_collection_call :: proc(
    form: CST_Form, threaded := false, available: []string = core_collection_names,
    core_aliases: []string = nil, eval := true, macro_time := false, operands := true,
) -> bool {
    head := decl_head_name(form)
    // Calls in a macro body use the macro evaluator's own helpers.
    // Quasiquoted templates run at the expansion site. Unquotes switch
    // back to the evaluator and may themselves construct new templates.
    if head == "quote" { return false }
    if macro_time || is_macro_decl_head(head) || head == "unquote" || head == "splice" {
        for item in form.items {
            if len(item.items) > 0 &&
               core_collection_call(item, false, available, core_aliases, eval, head != "quasiquote", operands) {
                return true
            }
        }
        return false
    }
    n := len(form.items) - 1
    if threaded { n += 1 }
    if qualified_collection_name(head, core_aliases, eval) { return true }
    if contains_text(available, head) {
        switch head {
        case "map", "filter", "remove", "keep", "keep-indexed", "map-indexed", "into",
             "take", "drop", "take-while", "drop-while", "take-nth", "interpose":
            if n == 2 { return true }
        case "distinct", "dedupe":
            if n == 1 { return true }
        case:
            return true
        }
    }
    for item, i in form.items {
        // A callback can be the only reference, even in a saved
        // transform that never calls an eager operation.
        if i > 0 && item.kind == .Symbol && head != "" && !eval_head_is_decl(head) {
            if operands && core_callback_name(item.text) && contains_text(available, item.text) { return true }
            if qualified_collection_name(item.text, core_aliases, eval, callback_only = true) { return true }
        }
        step := collection_thread_step(head, i)
        if step && item.kind == .Symbol &&
           (contains_text(available, item.text) || qualified_collection_name(item.text, core_aliases, eval)) { return true }
        if len(item.items) > 0 && !core_collection_syntax(form, i, threaded) && core_collection_call(item, step, available, core_aliases, eval, operands = operands) {
            return true
        }
    }
    return false
}

uses_core_collections :: proc(
    forms: []CST_Top_Form, available: []string = core_collection_names,
    core_aliases: []string = nil, eval := true, operands := true,
) -> bool {
    for top in forms {
        if core_collection_call(top.form, false, available, core_aliases, eval, operands = operands) { return true }
    }
    return false
}

core_collection_bootstrap_package :: proc(anchor, dir: string) -> bool {
    base := strings.trim_suffix(dir, "coll")
    if strings.has_prefix(anchor, base) {
        folder := anchor[len(base):]
        if end := strings.index_any(folder, "/\\"); end >= 0 { folder = folder[:end] }
        switch folder {
        case "core", "arr", "data", "coll", "protocols": return true
        }
    }
    return false
}

// The static cache probe runs before expansion, just like append_core_collections.
// Look for a possible spelling first, then apply the same call, thread and
// template rules to the original forms. Keep ambiguous sources conservative.
source_may_use_core_collections :: proc(source: string, multiple_files: bool) -> bool {
    // Even a macro that assembles the name from fragments can add
    // a library dependency. Only actual calls load it during compilation.
    candidate := strings.contains(source, "defmacro")
    for name in core_collection_names {
        if strings.contains(source, name) {
            candidate = true
            break
        }
    }
    if !candidate { return false }

    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, ok := read_kvist_top_forms(source)
    if !ok || has_macro_definition(forms[:]) { return true }
    // Imports are shared across package files. When a sibling can define
    // an alias, treat every qualified collection call as a possible match.
    aliases: [dynamic]string
    if !multiple_files {
        for top in forms {
            if entry, imported := import_entry_from_form(top.form); imported && entry.path == "kvist:core" {
                append(&aliases, entry.alias)
            }
        }
    }
    return uses_core_collections(forms[:], core_aliases = aliases[:], eval = multiple_files)
}

core_collection_referrals :: proc(
    forms: []CST_Top_Form, locals: []string, aliases: []Alias_Prefix, eval_uses_collections := false,
) -> (names: [dynamic]string, needed: bool) {
    candidates, core_aliases: [dynamic]string
    defer delete(core_aliases)
    defer delete(candidates)
    for alias in aliases {
        if alias.core_import {
            append(&core_aliases, alias.alias)
            for name in alias.refer_names {
                if contains_text(core_collection_names, name) { append(&candidates, name) }
            }
        }
    }
    for name in core_collection_names {
        if contains_text(locals, name) { continue }
        explicit := false
        for alias in aliases {
            if alias.allow_unqualified_exports && contains_text(alias.refer_names[:], name) &&
               (alias.core_import || contains_text(alias.exports[:], name)) {
                explicit = true
                break
            }
        }
        if !explicit { append(&names, name) }
    }
    append(&candidates, ..names[:])
    // Only lexical rewriting can tell an ordinary callback reference
    // from a shadowing value. Let generated-call discovery request a
    // second pass for a bare operand that actually resolves to core.
    needed = eval_uses_collections || uses_core_collections(forms, candidates[:], core_aliases[:], false, operands = false)
    return
}


// Load at the package boundary after explicit imports. Reuse the canonical
// prefix even when an earlier transitive import chose it. This is a weak
// referral only, never a request to enable transitive adapters.
append_core_collections :: proc(
    anchor: string, forms: []CST_Top_Form, locals: []string,
    aliases: ^[dynamic]Alias_Prefix, packages: ^[dynamic]Loaded_Source_Package,
    visiting, import_keys: ^[dynamic]string, cache: ^Core_Exports_Cache,
    result: ^Loaded_Forms, eval_uses_collections := false,
) -> (Compile_Error, bool) {
    names, needed := core_collection_referrals(forms, locals, aliases[:], eval_uses_collections)
    defer delete(names)
    if cache != nil && cache.generated != nil {
        for top in forms {
            if cache.generated.missing[top.source_path] { needed = true; break }
        }
    }
    if !needed { return {}, true }
    dir, err, ok := resolve_kvist_source_import_path(anchor, "kvist:coll")
    if !ok { return err, false }
    defer delete(dir)
    // Core macros and the array/Data implementations bootstrap coll itself.
    if contains_text(visiting[:], dir) { return {}, true }
    if core_collection_bootstrap_package(anchor, dir) { return {}, true }

    keys: [dynamic]string
    defer delete_string_slice(&keys)
    prefix := "kvist_core_coll"
    for pkg, i in packages^ {
        if pkg.prefix == prefix { prefix = fmt.tprintf("kvist_core_coll_%d", i) }
    }
    library, load_err, loaded := load_source_forms(dir, prefix, packages, &keys, visiting, cache)
    if !loaded { return load_err, false }
    defer loaded_forms_delete(&library)
    for &alias in aliases^ {
        if !alias.core_import { continue }
        for name in alias.refer_names {
            if contains_text(core_collection_names, name) && contains_text(library.exports[:], name) {
                append_unique_string_clone(&alias.exports, name)
            }
        }
    }
    append(aliases, Alias_Prefix{
        alias = strings.clone(CORE_COLLECTION_ALIAS),
        prefix = strings.clone(library.canonical_prefix),
        exports = clone_string_slice(library.exports[:]),
        refer_names = clone_string_slice(names[:]),
        allow_unqualified_exports = true,
    })
    for form in library.imports {
        append_import_form_unique(&result.imports, import_keys, clone_cst_top_form(form))
    }
    append_loaded_declarations(result, &library)
    return {}, true
}

// A bare step can name a declared transform. Use its source spelling for
// lookup and keep the resolved (possibly package-qualified) reference.
thread_transform_declared :: proc(locals: ^Rewrite_Locals, name: string) -> bool {
    if !rewrite_has_local(locals, name) { return false }
    root := locals
    for root.outer != nil { root = root.outer }
    return root.declarations[name] == .Transform
}

// Resolve only the actual core alias. A qualified call with a familiar
// last component can be an unrelated user function.
thread_operation :: proc(step: CST_Form, prefix: string, locals: ^Rewrite_Locals, scope: ^Refer_Scope) -> string {
    symbol := step
    if step.kind == .List && len(step.items) > 0 { symbol = step.items[0] }
    if symbol.kind != .Symbol || symbol.local_call { return "" }
    name := symbol.text
    if prefix != "" && strings.has_prefix(name, prefix) { return name[len(prefix):] }
    if scope_contains_name(scope, name) || rewrite_has_local(locals, name) { return "" }
    return name
}

// Keep the original form for an unqualified step. In particular, a
// library descriptor keeps the provenance established by its own macro.
// Only normalize a resolved core name in the candidate transform spec.
thread_step_spec :: proc(step: CST_Form, name: string) -> (CST_Form, bool) {
    if _, recognized := transform_step_kind(name); !recognized { return {}, false }
    spec := step
    if step.kind == .Symbol || step.items[0].text != name {
        symbol := step if step.kind == .Symbol else step.items[0]
        symbol.text = name
        symbol.resolved_transform_head = true
        spec = CST_Form{kind = .List, span = step.span}
        append(&spec.items, symbol)
        if step.kind == .List { append(&spec.items, ..step.items[1:]) }
    }
    _, valid := validate_transform_spec_shape(spec)
    return spec, valid
}

// A consumer with an empty transform slot can accept the immediately
// preceding run of steps. Keep ordinary eager threads intact when every
// operation (including the consumer) already has a collection arity.
rewrite_threaded_transforms :: proc(
    form: ^CST_Form, source: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, scope: ^Refer_Scope,
) {
    if len(form.items) < 4 || form.items[0].local_call || scope_contains_name(scope, "->>") || rewrite_has_local(locals, "->>") { return }
    prefix := ""
    if len(aliases) > 0 && aliases[len(aliases)-1].alias == CORE_COLLECTION_ALIAS {
        prefix = fmt.tprintf("%s__", aliases[len(aliases)-1].prefix)
    }
    steps := make([dynamic]CST_Form, context.temp_allocator)
    required := false
    out := 2
    for i in 2 ..< len(form.items) {
        step := form.items[i]
        name := thread_operation(step, prefix, locals, scope)
        original := source.items[i]
        if step.kind == .Symbol && !step.local_call && !scope_contains_name(scope, original.text) &&
           thread_transform_declared(locals, original.text) {
            append(&steps, step)
            required = true
        } else if spec, valid := thread_step_spec(step, name); valid {
            append(&steps, spec)
            required = required || !contains_text(core_collection_names, name)
        } else {
            // ->> supplies the source last. If that alone fills a valid
            // transform call, the caller already provided a spec.
            count := len(step.items)+1
            layout := transform_consumer_layout(name, count+1)
            if len(steps) > 0 && step.kind == .List && layout.source == count &&
               transform_consumer_layout(name, count).kind == .None &&
               (required || !contains_text(core_collection_names, name)) {
                spec := steps[0]
                if len(steps) > 1 {
                    spec = transform_comp_spec_from_forms(steps[:], spec.span)
                    spec.items[0].resolved_transform_head = true
                }
                inject_at(&step.items, layout.transform, spec)
                out -= len(steps)
            }
            clear(&steps)
            required = false
        }
        form.items[out] = step
        out += 1
    }
    resize(&form.items, out)
}
