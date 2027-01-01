package kvist

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "core:time"
import "base:runtime"

source_member_prefix :: proc(alias: Alias_Prefix, member: string, aliases: []Alias_Prefix) -> string {
    when CORE_COLLECTIONS {
        if alias.core_import && contains_text(core_collection_names, member) {
            for library in aliases {
                if library.alias == CORE_COLLECTION_ALIAS && contains_text(library.exports[:], member) {
                    return library.prefix
                }
            }
        }
    }
    return alias.prefix
}

bare_source_import_symbol_text :: proc(body: string, aliases: []Alias_Prefix, span: Span) -> (text: string, matched: bool, err: Compile_Error, ok: bool) {
    // Rewrite only explicitly referred exports. Unmatched call heads
    // remain available to the automatically loaded core macros.
    matched_alias := ""
    matched_prefix := ""
    for alias_map in aliases {
        if !alias_map.allow_unqualified_exports {
            continue
        }
        if !contains_text(alias_map.refer_names[:], body) {
            continue
        }
        if !contains_text(alias_map.exports[:], body) && !defer_member_lookup(alias_map, body, span) {
            continue
        }
        if matched {
            return "", false, Compile_Error{message = fmt.tprintf("ambiguous bare source package member `%s`; use `%s.%s` or `%s.%s`", body, matched_alias, body, alias_map.alias, body), span = span}, false
        }
        matched = true
        matched_alias = alias_map.alias
        matched_prefix = source_member_prefix(alias_map, body, aliases)
    }
    if !matched {
        return "", false, Compile_Error{}, true
    }
    return fmt.tprintf("%s__%s", matched_prefix, body), true, Compile_Error{}, true
}

Rewrite_Declaration :: enum {Ordinary, Binding, Transform}

rewrite_declaration_kind :: proc(form: CST_Form) -> Rewrite_Declaration {
    switch decl_head_name(form) {
    case "def", "def-", "defvar", "defvar-": return .Binding
    case "deftransform", "deftransform-": return .Transform
    }
    return .Ordinary
}

// Index declarations once for the whole package. Each procedure and
// macro borrows the same index, masking its parameters and local bindings.
Rewrite_Locals :: struct {
    declarations: map[string]Rewrite_Declaration,
    forms: []CST_Top_Form, // Borrowed package signatures for ambiguous scalar names.
    shadowed: []string,
    evaluator_helpers: []string,
    outer: ^Rewrite_Locals,
}

index_rewrite_locals :: proc(names: []string, forms: []CST_Top_Form = nil) -> (locals: Rewrite_Locals) {
    locals.forms = forms
    if len(names) > 0 {
        locals.declarations = make(map[string]Rewrite_Declaration, len(names))
        for name in names { locals.declarations[name] = .Ordinary }
        for top in forms {
            kind := rewrite_declaration_kind(top.form)
            if kind == .Ordinary { continue }
            if name, ok := decl_symbol_name(top.form); ok && name in locals.declarations {
                locals.declarations[name] = kind
            }
        }
    }
    return
}

rewrite_has_local :: proc(locals: ^Rewrite_Locals, name: string, template := false) -> bool {
    // In ptr^.field only ptr names the binding.
    // Match the same root against lexical shadows and package declarations.
    root := ""
    if dot := strings.index(name, "."); dot > 0 { root = strings.trim_suffix(name[:dot], "^") }
    for current := locals; current != nil; current = current.outer {
        if current.outer == nil {
            if name in current.declarations { return true }
            // Qualify a package binding at the root of a local field path.
            // Its concrete type may come from a different package.
            return root != "" && current.declarations[root] == .Binding
        }
        // Evaluator primitives are visible in unquotes, never in the
        // runtime code they generate. Lexical shadows apply to both.
        if !template && contains_text(current.evaluator_helpers, name) { return false }
        if contains_text(current.shadowed, name) do return false
        if root != "" && contains_text(current.shadowed, root) { return false }
    }
    return false
}

// A compact array bound can be a Kvist declaration or raw Odin such as
// N-1 or N-M. Map a complete source name only when it resolves. Otherwise
// leave the bound, including generic dimensions and arithmetic, untouched.
rewrite_array_bound :: proc(
    bound: string, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, span: Span,
) -> (string, Compile_Error, bool) {
    if bound == "" || bound == "dynamic" || !type_identifier_start(bound[0]) {
        return bound, {}, true
    }
    if rewrite_has_local(locals, bound) {
        name := fmt.tprintf("%s__%s", prefix, bound) if prefix != "" else bound
        return map_name(name), {}, true
    }
    if dot := strings.index(bound, "."); dot > 0 {
        for alias in aliases {
            if alias.alias != bound[:dot] { continue }
            member := bound[dot+1:]
            if !contains_text(alias.exports[:], member) && !is_plain_identifier_text(member) {
                return bound, {}, true
            }
            name, issue, ok := rewrite_symbol_text(bound, locals, aliases, prefix, span)
            if !ok { return "", issue, false }
            return map_name(name), {}, true
        }
    }
    return bound, {}, true
}

rewrite_symbol_text :: proc(text: string, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, span: Span = {}, allow_bare_import: bool = false, generated: ^Refer_Scope = nil, pending_member: ^bool = nil, template := false) -> (string, Compile_Error, bool) {
    quote_prefix := ""
    body := text
    if len(body) > 0 && body[0] == '\'' {
        quote_prefix = "'"
        body = body[1:]
    }
    operator_prefix := ""
    for len(body) > 0 && (body[0] == '^' || body[0] == '&') {
        operator_prefix = fmt.tprintf("%s%c", operator_prefix, body[0])
        body = body[1:]
    }
    if quote_prefix == "" && operator_prefix == "" {
        switch body {
        case "*1":
            return "kvist_repl_star_1", Compile_Error{}, true
        case "*2":
            return "kvist_repl_star_2", Compile_Error{}, true
        case "*3":
            return "kvist_repl_star_3", Compile_Error{}, true
        }
    }
    for alias_map in aliases {
        // Compare the alias and separator in place: building "alias." and
        // "alias/" for every symbol allocates even when neither can match.
        alias_len := len(alias_map.alias)
        if len(body) <= alias_len+1 || body[:alias_len] != alias_map.alias {
            continue
        }
        if body[alias_len] == '.' {
            if alias_map.alias == CORE_COLLECTION_ALIAS {
                return "", Compile_Error{message = "use an explicit kvist:core alias for qualified collection calls", span = span}, false
            }
            member := body[alias_len+1:]
            if alias_map.preserve_qualified_calls {
                return text, Compile_Error{}, true
            }
            member_prefix := source_member_prefix(alias_map, member, aliases)
            if member_prefix != alias_map.prefix {
                return fmt.tprintf("%s%s%s__%s", quote_prefix, operator_prefix, member_prefix, member), {}, true
            }
            raw_member := map_source_name(member)
            defer delete(raw_member)
            is_raw_export := contains_text(alias_map.raw_exports[:], raw_member)
            // A resolved source package may contain only private
            // declarations. An empty export list grants no access.
            if (alias_map.raw_prefix != "" || len(alias_map.exports) > 0) &&
               !contains_text(alias_map.exports[:], member) && !is_raw_export {
                when EXPERIMENTAL_HYGIENE {
                    if pending_member != nil {
                        pending_member^ = true
                        return text, {}, true
                    }
                }
                if defer_member_lookup(alias_map, member, span) {
                    return fmt.tprintf("%s%s%s__%s", quote_prefix, operator_prefix, alias_map.prefix, member), {}, true
                }
                return "", Compile_Error{message = fmt.tprintf("source package member is private or undefined: %s.%s", alias_map.alias, member), span = span}, false
            }
            if is_raw_export {
                raw_prefix := alias_map.raw_prefix
                if raw_prefix == "" {
                    raw_prefix = alias_map.prefix
                }
                return fmt.tprintf("%s%s%s.%s", quote_prefix, operator_prefix, raw_prefix, raw_member), Compile_Error{}, true
            }
            return fmt.tprintf("%s%s%s__%s", quote_prefix, operator_prefix, alias_map.prefix, member), Compile_Error{}, true
        }
        if body[alias_len] == '/' {
            member := body[alias_len+1:]
            return "", Compile_Error{message = fmt.tprintf("use `%s.%s` for package access", alias_map.alias, member), span = span}, false
        }
    }
    // Only already-qualified symbols can carry the mapped self prefix.
    // Most symbols are bare. Avoid mapping and allocating the package
    // name for every occurrence in the body.
    if prefix != "" && strings.contains(body, "__") {
        for alias_map in aliases {
            if alias_map.prefix != prefix || alias_map.alias == "" {
                continue
            }
            package_name := map_source_name(alias_map.alias)
            split := len(package_name)
            if len(body) > split+2 && body[:split] == package_name && body[split:split+2] == "__" {
                member := body[split+2:]
                delete(package_name)
                return fmt.tprintf("%s%s%s__%s", quote_prefix, operator_prefix, prefix, member), Compile_Error{}, true
            }
            delete(package_name)
        }
    }
    if prefix != "" && rewrite_has_local(locals, body, template) {
        if template && scope_contains_name(generated, body) { return text, {}, true }
        return fmt.tprintf("%s%s%s__%s", quote_prefix, operator_prefix, prefix, body), Compile_Error{}, true
    }
    if allow_bare_import && quote_prefix == "" && operator_prefix == "" && !strings.contains_any(body, "./") {
        // Entry package declarations have no qualification prefix. Give
        // them the same precedence as declarations in a library package.
        when STATIC_PROTOCOLS {
            if prefix == "" && rewrite_has_local(locals, body, template) { return text, {}, true }
        }
        bare_text, matched_bare, err_bare, ok_bare := bare_source_import_symbol_text(body, aliases, span)
        if !ok_bare {
            return "", err_bare, false
        }
        if matched_bare {
            return bare_text, Compile_Error{}, true
        }
        // Resolve an imported package's native calls in its own scope.
        // A root append must not capture a library body or macro template.
        if prefix != "" && body == "append" {
            return strings.clone("kvist.append"), {}, true
        }
    }
    // A compact map is one symbol. Resolve both component types as in
    // (map K V), including package aliases and nested array spellings.
    if key, value, ok := map_type_parts(body); ok && key != "" && value != "" && value[0] != '.' {
        k, key_err, key_ok := rewrite_type_form_symbols(make_symbol_form(key, span), locals, aliases, prefix)
        if !key_ok { return "", key_err, false }
        v, value_err, value_ok := rewrite_type_form_symbols(make_symbol_form(value, span), locals, aliases, prefix)
        if !value_ok { return "", value_err, false }
        if k.text != key || v.text != value {
            return fmt.tprintf("%s%smap[%s]%s", quote_prefix, operator_prefix, k.text, v.text), {}, true
        }
    }
    if len(body) > 0 && body[0] == '[' {
        close := -1
        for ch, i in body {
            if ch == ']' {
                close = i
                break
            }
        }
        if close >= 0 && close+1 < len(body) {
            length := body[1:close]
            bound, issue, ok := rewrite_array_bound(length, locals, aliases, prefix, span)
            if !ok { return "", issue, false }
            suffix := body[close+1:]
            rewritten_suffix, err_suffix, ok_suffix := rewrite_symbol_text(suffix, locals, aliases, prefix, span)
            if !ok_suffix {
                return "", err_suffix, false
            }
            if bound != length || rewritten_suffix != suffix {
                return fmt.tprintf("%s%s[%s]%s", quote_prefix, operator_prefix, bound, rewritten_suffix), {}, true
            }
        }
    }
    return text, Compile_Error{}, true
}

rewrite_symbol_form_text :: proc(form: CST_Form, text: string) -> CST_Form {
    rewritten := form
    rewritten.text = text
    if form.source_text != "" {
        rewritten.source_text = strings.clone(form.source_text)
    } else if text != form.text {
        rewritten.source_text = strings.clone(form.text)
    }
    return rewritten
}

append_pattern_shadow_names :: proc(form: CST_Form, names: ^[dynamic]string, spellings: ^[dynamic]string = nil) {
    sites: [dynamic]CST_Form
    defer delete(sites)
    append_binding_sites(&sites, form)
    for site in sites {
        name := strings.trim_suffix(site.text, ":")
        binding_names_append_unique(names, map_name(name))
        if spellings != nil { append(spellings, name) }
    }
}

// Value/index binders precede the source, with an optional :transform
// and expression after it. The source itself still sees outer bindings.
for_source_index :: proc(binding: CST_Form) -> int {
    n := len(binding.items)
    if n >= 4 && binding.items[n-2].text == ":transform" { return n-3 }
    return max(0, n-1)
}

append_for_shadow_names :: proc(binding: CST_Form, names: ^[dynamic]string, spellings: ^[dynamic]string = nil) {
    if binding.kind != .Vector {
        return
    }
    for target in binding.items[:for_source_index(binding)] {
        append_pattern_shadow_names(target, names, spellings)
    }
}

// Protocols can occur as arguments of declaration macros and as type
// constructors. Keep ordinary :refer resolution limited to call heads.
referred_protocol :: proc(form: CST_Form, aliases: []Alias_Prefix) -> bool {
    if form.kind != .Symbol { return false }
    for alias in aliases {
        if alias.allow_unqualified_exports && contains_text(alias.referred_protocols[:], form.text) { return true }
    }
    return false
}

// A top-level call may register a referred protocol, including when a
// macro template produces that call. Ordinary value arguments stay local.
protocol_argument :: proc(top_level: bool, head: string, idx: int, item: CST_Form, aliases: []Alias_Prefix) -> bool {
    return CORE_COLLECTIONS && top_level && idx > 0 && !eval_head_is_decl(head) && referred_protocol(item, aliases)
}

// A let, loop or callback parameter can shadow one referred name without
// hiding the package's other exports. Scopes borrow the enclosing rewrite's
// binding lists. Let and for bindings use the names mapped for Odin.
Refer_Scope :: struct {
    parent: ^Refer_Scope,
    names: []string,
    mapped: bool,
    macro_definition: ^Macro_Definition,
}

// Macro definitions borrow the package's declarations and imports. The
// evaluator additionally has parameters, helper names and lexical bindings.
Macro_Definition :: struct {
    locals: ^Rewrite_Locals,
    aliases: []Alias_Prefix,
    private_macros: []string,
}

// Each quasiquote saves one evaluator. Each unquote or splice resumes
// one level, including when a macro produces another macro.
Macro_Rewrite_Context :: struct {
    locals: ^Rewrite_Locals,
    aliases: []Alias_Prefix,
    scope: ^Refer_Scope,
    definition: ^Macro_Definition,
    outer: ^Macro_Rewrite_Context,
    interpolated_scope: bool,
}

macro_definition_context :: proc(scope: ^Refer_Scope) -> ^Macro_Definition {
    for current := scope; current != nil; current = current.parent {
        if current.macro_definition != nil { return current.macro_definition }
    }
    return nil
}

scope_contains_name :: proc(scope: ^Refer_Scope, name: string) -> bool {
    if scope == nil { return false }
    mapped := map_name(name)
    defer delete(mapped)
    for current := scope; current != nil; current = current.parent {
        if contains_text(current.names, mapped if current.mapped else name) { return true }
    }
    return false
}

local_shadows_refer :: proc(scope: ^Refer_Scope, aliases: []Alias_Prefix, name: string) -> bool {
    if scope == nil { return false }
    for alias in aliases {
        if alias.alias != "__kvist_core_bare" &&
           (!alias.allow_unqualified_exports || !contains_text(alias.refer_names[:], name)) { continue }
        if !contains_text(alias.exports[:], name) { continue }
        return scope_contains_name(scope, name)
    }
    return false
}

// A procedure or callback named loop retains ordinary argument semantics,
// even when its first argument happens to be a vector.
rewrite_loop_binder :: proc(form: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, scope: ^Refer_Scope) -> bool {
    if form.items[0].local_call || scope_contains_name(scope, "loop") || rewrite_has_local(locals, "loop") { return false }
    for alias in aliases {
        if alias.allow_unqualified_exports && contains_text(alias.refer_names[:], "loop") &&
           contains_text(alias.exports[:], "loop") { return false }
    }
    return true
}

// A bare initializer can alias a named transform or an ordinary function.
referred_initializer :: proc(item: CST_Form, aliases: []Alias_Prefix) -> bool {
    if item.kind != .Symbol { return false }
    for alias in aliases {
        if alias.allow_unqualified_exports &&
           (alias.alias != CORE_COLLECTION_ALIAS || core_callback_name(item.text)) &&
           contains_text(alias.refer_names[:], item.text) { return true }
    }
    return false
}

// Bind each name only after its initializer. Templates, lets and loops
// share the same order, while unquotes keep their evaluator scope.
rewrite_let_symbols :: proc(
    form: CST_Form, bindings: []Binding, ends: []int, locals: ^Rewrite_Locals, aliases: []Alias_Prefix,
    prefix: string, scope: ^Refer_Scope, template := false, evaluator: ^Macro_Rewrite_Context = nil,
) -> (CST_Form, Compile_Error, bool) {
    rewritten := form
    rewritten.items = nil
    append(&rewritten.items, form.items[0])
    binding_form := form.items[1]
    binding_form.items = nil
    shadowed: [dynamic]string
    defer delete(shadowed)
    inner := Refer_Scope{parent = scope, mapped = true}
    binding_index := 0
    filtered: [dynamic]Alias_Prefix
    defer delete(filtered)
    active := aliases
    // A macro can give every item the same span. Use the parser's item
    // boundaries to distinguish a declaration from its initializer.
    loop_binder := decl_head_name(form) == "loop"
    inner_locals := Rewrite_Locals{outer = locals}
    spellings: [dynamic]string
    defer delete(spellings)
    runtime_locals := locals
    mask_target := false
    for item, i in form.items[1].items {
        binding := bindings[binding_index]
        target := i == 0 || (binding_index > 0 && i == ends[binding_index-1])
        value_at := ends[binding_index]-1
        if binding.deferred_delete || binding.err_deferred_delete { value_at -= 1 }
        if binding.defer_with_cleanup { value_at -= 2 }
        if binding.is_result_binding { value_at -= 1 }
        in_type := binding.is_typed && i < value_at && item.kind == .List
        referred := i == value_at && referred_initializer(item, active)
        child: CST_Form
        err_child: Compile_Error
        ok_child: bool
        // Qualifying a local like a package declaration makes it look
        // like an import when a specialization moves to another package.
        // Keep source spellings here, before Odin name mapping.
        if target {
            mask_target = item.kind == .Symbol && (loop_binder ||
                (prefix != "" && rewrite_has_local(locals, strings.trim_suffix(item.text, ":"))))
            if prefix != "" && item.kind == .Vector && !binding.is_data_destructure {
                for part in item.items {
                    if rewrite_has_local(locals, part.text) { mask_target = true; break }
                }
            }
        }
        if target && ((EXPERIMENTAL_HYGIENE && template) || mask_target) {
            // Targets declare new names. Only the initializer can refer
            // to a declaration of the same name in the outer scope.
            child, ok_child = clone_cst_form(item), true
        } else if template && in_type {
            child, err_child, ok_child = rewrite_quasiquote_type_form_symbols(item, locals, active, prefix, evaluator)
        } else if template {
            child, err_child, ok_child = rewrite_quasiquote_form_symbols(item, runtime_locals, active, prefix, evaluator, referred, &inner)
        } else if in_type {
            child, err_child, ok_child = rewrite_type_form_symbols(item, locals, active, prefix)
        } else {
            child, err_child, ok_child = rewrite_form_symbols(item, runtime_locals, active, prefix, referred, scope = &inner)
        }
        if !ok_child {
            return CST_Form{}, err_child, false
        }
        append(&binding_form.items, child)
        if i == value_at {
            binding_declared_names_append(binding, &shadowed)
            if mask_target && prefix != "" {
                if binding.target.kind == .Vector {
                    for part in binding.target.items { append(&spellings, part.text) }
                } else {
                    append(&spellings, strings.trim_suffix(binding.target.text, ":"))
                }
                inner_locals.shadowed = spellings[:]
                runtime_locals = &inner_locals
            }
            inner.names = shadowed[:]
            delete(filtered)
            filtered = aliases_without_shadowed_names(aliases, shadowed[:], mapped = true)
            active = filtered[:]
        }
        if i+1 == ends[binding_index] { binding_index += 1 }
    }
    append(&rewritten.items, binding_form)

    for item in form.items[2:] {
        child: CST_Form
        err_child: Compile_Error
        ok_child: bool
        if template {
            child, err_child, ok_child = rewrite_quasiquote_form_symbols(item, runtime_locals, active, prefix, evaluator, generated = &inner)
        } else {
            child, err_child, ok_child = rewrite_form_symbols(item, runtime_locals, active, prefix, scope = &inner)
        }
        if !ok_child {
            return CST_Form{}, err_child, false
        }
        append(&rewritten.items, child)
    }
    return rewritten, Compile_Error{}, true
}

core_function_call :: proc(head: string) -> bool {
    if dot := strings.last_index(head, "."); dot >= 0 { return explicit_core_function(head[dot+1:]) }
    return explicit_core_function(extension_display_name(head))
}

rewrite_eval_symbols :: proc(form: CST_Form, forms: []CST_Top_Form, aliases: []Alias_Prefix) -> (CST_Form, Compile_Error, bool) {
    names := collect_local_decl_names(forms)
    defer delete(names)
    locals := index_rewrite_locals(names[:], forms)
    defer delete(locals.declarations)
    return rewrite_form_symbols(form, &locals, aliases, "")
}

// A named transform is referenced as a symbol, never as a call head.
// Resolve explicit :refer imports before expansion, including in templates.
transform_reference_position :: proc(form: CST_Form, head: string, i: int, aliases: []Alias_Prefix) -> bool {
    if i == 0 || form.items[i].kind != .Symbol { return false }
    if form.kind == .Vector { return form.items[i-1].text == ":transform" }
    if EXPERIMENTAL_EXTENSIONS || core_function_call(head) || (CORE_COLLECTIONS && core_callback_name(form.items[i].text)) {
        // Resolve the winning referral in callback positions, including
        // explicit imports that replace the weak core binding.
        if form.kind == .List && head != "" && !eval_head_is_decl(head) &&
           head != "quote" && head != "quasiquote" && head != "var" &&
           referred_initializer(form.items[i], aliases) { return true }
    }
    switch head {
    case "comp": return true
    case "def", "def-": return i >= 2 && i == len(form.items)-1 && referred_initializer(form.items[i], aliases)
    case "deftransform", "deftransform-": return i >= 2
    }
    consumer := "transform-into!" if head == "into!" || strings.has_suffix(head, ".into!") else head
    return i == transform_consumer_layout(consumer, len(form.items)).transform
}

rewrite_form_symbols :: proc(form: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, allow_bare_import: bool = false, top_level := false, scope: ^Refer_Scope = nil, threaded := false) -> (CST_Form, Compile_Error, bool) {
    rewritten := form
    #partial switch form.kind {
    case .Symbol:
        if form.resolved_transform_head { return form, {}, true }
        // A call in a compile-time argument must never reach a global helper
        // through a runtime parameter or let binding of the same name.
        if allow_bare_import && (local_shadows_refer(scope, aliases, form.text) ||
           ((EXPERIMENTAL_TYPED_MACROS || form.text == "loop" || form.text == "recur") &&
            scope_contains_name(scope, form.text))) {
            rewritten.local_call = true
            return rewritten, {}, true
        }
        text, err_text, ok_text := rewrite_symbol_text(form.text, locals, aliases, prefix, form.span, allow_bare_import)
        if !ok_text {
            return CST_Form{}, err_text, false
        }
        return rewrite_symbol_form_text(form, text), Compile_Error{}, true
    case .List, .Vector, .Brace, .Set:
        if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
            head := form.items[0].text
            // Runtime data keeps its spelling. Imported macros may quote
            // their own declarations to construct qualified symbols.
            if head == "quote" && macro_definition_context(scope) == nil {
                return clone_cst_form(form), {}, true
            }
            // As in defn, a package member named map is a value in the
            // body but must not replace the type constructor in a signature.
            if head == "fn" && len(form.items) >= 3 && form.items[1].kind == .Vector {
                literal, err, ok := rewrite_proc_like_form({form = form}, locals, aliases, prefix, scope)
                return literal.form, err, ok
            }
            if head == "quasiquote" {
                rewritten.items = nil
                append(&rewritten.items, form.items[0])
                evaluator := Macro_Rewrite_Context{locals = locals, aliases = aliases, scope = scope}
                template_locals, template_aliases := locals, aliases
                when EXPERIMENTAL_HYGIENE {
                    if definition := macro_definition_context(scope); definition != nil {
                        evaluator.definition = definition
                        template_locals, template_aliases = definition.locals, definition.aliases
                    }
                }
                for item in form.items[1:] {
                    child, err_child, ok_child := rewrite_quasiquote_form_symbols(item, template_locals, template_aliases, prefix, &evaluator, top_level = true)
                    if !ok_child {
                        return CST_Form{}, err_child, false
                    }
                    append(&rewritten.items, child)
                }
                return rewritten, Compile_Error{}, true
            }
            if (head == "let" || (head == "loop" && rewrite_loop_binder(form, locals, aliases, scope))) &&
               len(form.items) >= 3 && form.items[1].kind == .Vector {
                ends: [dynamic]int
                defer delete(ends)
                bindings, err_bindings, ok_bindings := parse_let_bindings(form.items[1], &ends)
                defer delete(bindings)
                if !ok_bindings {
                    return CST_Form{}, err_bindings, false
                }

                return rewrite_let_symbols(form, bindings[:], ends[:], locals, aliases, prefix, scope)
            }
            if head == "for" && len(form.items) >= 3 && form.items[1].kind == .Vector {
                rewritten.items = nil
                append(&rewritten.items, form.items[0])
                shadowed, spellings: [dynamic]string
                defer delete(shadowed)
                defer delete(spellings)
                vector := form.items[1]
                append_for_shadow_names(vector, &shadowed, &spellings)
                inner := Refer_Scope{parent = scope, names = shadowed[:], mapped = true}
                body_locals := Rewrite_Locals{outer = locals, shadowed = spellings[:]}
                body_aliases := aliases_without_shadowed_names(aliases, shadowed[:], mapped = true)
                defer delete(body_aliases)
                // Targets are declarations. The source and optional transform
                // still resolve against the surrounding package and scope.
                binding_form := vector
                binding_form.items = nil
                for part, i in vector.items {
                    if i < for_source_index(vector) {
                        append(&binding_form.items, clone_cst_form(part))
                        continue
                    }
                    bare := transform_reference_position(vector, "", i, aliases)
                    child, err, ok := rewrite_form_symbols(part, locals, aliases, prefix, bare, scope = scope)
                    if !ok { return {}, err, false }
                    append(&binding_form.items, child)
                }
                append(&rewritten.items, binding_form)
                for item in form.items[2:] {
                    child, err_child, ok_child := rewrite_form_symbols(item, &body_locals, body_aliases[:], prefix, scope = &inner)
                    if !ok_child {
                        return CST_Form{}, err_child, false
                    }
                    append(&rewritten.items, child)
                }
                return rewritten, Compile_Error{}, true
            }
            if head == "make" || head == "alloc" || head == "zero" || head == "transmute" || head == "type-assert" {
                rewritten.items = nil
                append(&rewritten.items, form.items[0])
                type_start := 1
                if head == "type-assert" {
                    if len(form.items) > 1 {
                        value, err_value, ok_value := rewrite_form_symbols(form.items[1], locals, aliases, prefix, scope = scope)
                        if !ok_value {
                            return CST_Form{}, err_value, false
                        }
                        append(&rewritten.items, value)
                    }
                    type_start = 2
                }
                if type_start < len(form.items) {
                    _, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
                    if !ok_type {
                        return CST_Form{}, err_type, false
                    }
                    for type_item in form.items[type_start:next_i] {
                        rewritten_type_item, err_type_item, ok_type_item := rewrite_type_form_symbols(type_item, locals, aliases, prefix)
                        if !ok_type_item {
                            return CST_Form{}, err_type_item, false
                        }
                        append(&rewritten.items, rewritten_type_item)
                    }
                    for item in form.items[next_i:] {
                        child, err_child, ok_child := rewrite_form_symbols(item, locals, aliases, prefix, scope = scope)
                        if !ok_child {
                            return CST_Form{}, err_child, false
                        }
                        append(&rewritten.items, child)
                    }
                }
                return rewritten, Compile_Error{}, true
            }
        }
        rewritten.items = make([dynamic]CST_Form, len(form.items), len(form.items))
        head := decl_head_name(form)
        for item, idx in form.items {
            if prefix != "" && rewrite_scalar_type_argument(locals, form, idx, scope) {
                rewritten.items[idx] = item
                continue
            }
            // The reader represents xs[i].field as (__kvist_field xs[i] field).
            // Qualify the receiver, but keep its selector in the struct's scope.
            if idx == 2 && head == "__kvist_field" && item.kind == .Symbol {
                rewritten.items[idx] = clone_cst_form(item)
                continue
            }
            operation := CORE_COLLECTIONS && idx > 0 &&
                (head == "experimental-protocol" ||
                 (idx == 1 && head == "experimental-result"))
            protocol := protocol_argument(top_level, head, idx, item, aliases)
            generator := EXPERIMENTAL_DERIVATION && head == "derive" && (idx == 1 || idx == 2)
            active, thread_step := collection_child_context(form, idx, aliases, threaded)
            bare := (form.kind == .List && (idx == 0 || operation || protocol || thread_step || generator)) ||
                transform_reference_position(form, head, idx, active)
            child, err_child, ok_child := rewrite_form_symbols(item, locals, active, prefix, bare, scope = scope, threaded = thread_step)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            if EXPERIMENTAL_EXTENSIONS || core_function_call(head) {
                // Keep the rewritten spelling used by the binding target
                // (including tuple targets in imported packages). The mark
                // is for macro queries that must not see a global function.
                if idx > 0 && form.kind == .List && item.kind == .Symbol &&
                   scope_contains_name(scope, item.text) {
                    child.local_call = true
                }
            }
            rewritten.items[idx] = child
        }
        when CORE_COLLECTIONS {
            if head == "->>" { rewrite_threaded_transforms(&rewritten, form, locals, aliases, scope) }
        }
    }
    return rewritten, Compile_Error{}, true
}

// Both expression and type unquotes resume evaluation exactly where the
// template started, before any of its generated bindings existed.
rewrite_interpolation :: proc(item: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, evaluator: ^Macro_Rewrite_Context) -> (CST_Form, Compile_Error, bool) {
    when EXPERIMENTAL_HYGIENE {
        if evaluator.outer != nil {
            return rewrite_quasiquote_form_symbols(item, evaluator.locals, evaluator.aliases, prefix, evaluator.outer, generated = evaluator.scope)
        }
        return rewrite_form_symbols(item, evaluator.locals, evaluator.aliases, prefix, scope = evaluator.scope)
    } else {
        return rewrite_form_symbols(item, locals, aliases, prefix, scope = evaluator.scope)
    }
}

rewrite_quasiquote_form_symbols :: proc(form: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, evaluator: ^Macro_Rewrite_Context, allow_bare_import: bool = false, generated: ^Refer_Scope = nil, top_level := false, threaded := false) -> (CST_Form, Compile_Error, bool) {
    rewritten := form
    #partial switch form.kind {
    case .Symbol:
        if allow_bare_import && (local_shadows_refer(generated, aliases, form.text) ||
           ((form.text == "loop" || form.text == "recur") && scope_contains_name(generated, form.text))) {
            rewritten.local_call = true
            return rewritten, {}, true
        }
        pending: ^bool
        pending_member := bool(rewritten.pending_template_member)
        when EXPERIMENTAL_HYGIENE {
            if evaluator.interpolated_scope { pending = &pending_member }
        }
        text, err_text, ok_text := rewrite_symbol_text(form.text, locals, aliases, prefix, form.span, allow_bare_import, generated, pending, template = true)
        if !ok_text {
            return CST_Form{}, err_text, false
        }
        when EXPERIMENTAL_HYGIENE { rewritten.pending_template_member = pending_member }
        return rewrite_symbol_form_text(rewritten, text), Compile_Error{}, true
    case .List, .Vector, .Brace, .Set:
        if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
            head := form.items[0].text
            if head == "quote" { return clone_cst_form(form), {}, true }
            if head == "unquote" || head == "splice" {
                rewritten.items = nil
                append(&rewritten.items, form.items[0])
                if EXPERIMENTAL_HYGIENE || evaluator.outer == nil {
                    for item in form.items[1:] {
                        child, err_child, ok_child := rewrite_interpolation(item, locals, aliases, prefix, evaluator)
                        if !ok_child {
                            return CST_Form{}, err_child, false
                        }
                        append(&rewritten.items, child)
                    }
                    return rewritten, Compile_Error{}, true
                }
                for item in form.items[1:] {
                    child, err_child, ok_child := rewrite_quasiquote_form_symbols(item, locals, aliases, prefix, evaluator.outer, generated = generated)
                    if !ok_child {
                        return CST_Form{}, err_child, false
                    }
                    append(&rewritten.items, child)
                }
                return rewritten, Compile_Error{}, true
            }
            if head == "quasiquote" {
                rewritten.items = nil
                append(&rewritten.items, form.items[0])
                nested := Macro_Rewrite_Context{locals = locals, aliases = aliases, scope = generated, outer = evaluator, definition = evaluator.definition}
                nested_aliases, nested_scope := aliases, generated
                when EXPERIMENTAL_HYGIENE {
                    if evaluator.definition != nil {
                        nested_aliases, nested_scope = evaluator.definition.aliases, nil
                    }
                } else {
                    nested.scope = evaluator.scope
                }
                for item in form.items[1:] {
                    child, err_child, ok_child := rewrite_quasiquote_form_symbols(item, locals, nested_aliases, prefix, &nested, generated = nested_scope, top_level = true)
                    if !ok_child {
                        return CST_Form{}, err_child, false
                    }
                    append(&rewritten.items, child)
                }
                return rewritten, Compile_Error{}, true
            }
            if (EXPERIMENTAL_HYGIENE || evaluator.outer == nil) && (head == "make" || head == "alloc" || head == "zero" || head == "transmute" || head == "type-assert") {
                rewritten.items = nil
                append(&rewritten.items, form.items[0])
                type_start := 1
                if head == "type-assert" {
                    if len(form.items) > 1 {
                        value, err_value, ok_value := rewrite_quasiquote_form_symbols(form.items[1], locals, aliases, prefix, evaluator, generated = generated)
                        if !ok_value {
                            return CST_Form{}, err_value, false
                        }
                        append(&rewritten.items, value)
                    }
                    type_start = 2
                }
                if type_start < len(form.items) {
                    next_i := type_start + 1
                    if _, parsed_next_i, _, ok_type := parse_type_text_from_forms(form.items[:], type_start); ok_type {
                        next_i = parsed_next_i
                    }
                    for type_item in form.items[type_start:next_i] {
                        child, err_child, ok_child := rewrite_quasiquote_type_form_symbols(type_item, locals, aliases, prefix, evaluator)
                        if !ok_child {
                            return CST_Form{}, err_child, false
                        }
                        append(&rewritten.items, child)
                    }
                    for item in form.items[next_i:] {
                        child, err_child, ok_child := rewrite_quasiquote_form_symbols(item, locals, aliases, prefix, evaluator, generated = generated)
                        if !ok_child {
                            return CST_Form{}, err_child, false
                        }
                        append(&rewritten.items, child)
                    }
                }
                return rewritten, Compile_Error{}, true
            }
        }
        // A field on an interpolated binding can have the same spelling
        // as a missing or private member of an imported package. Keep the
        // visibility check pending until the actual names are known.
        enter_scope := EXPERIMENTAL_HYGIENE && !evaluator.interpolated_scope && macro_interpolated_binding_index(form) != 0
        if enter_scope { evaluator.interpolated_scope = true }
        defer if enter_scope { evaluator.interpolated_scope = false }
        // A statically spelled binding in a macro template shadows a
        // library operation only inside the generated scope. Unquoted
        // expressions continue to use the macro evaluator's bindings.
        names: [dynamic]string
        defer delete(names)
        inner := Refer_Scope{parent = generated}
        bindings_at := 1
        head := decl_head_name(form)
        if head == "defn" || head == "defn-" { bindings_at = 2 }
        generated_macro := EXPERIMENTAL_HYGIENE && (head == "defmacro" || head == "defmacro-")
        if generated_macro {
            bindings_at = 2
            if len(form.items) > 2 && form.items[2].kind == .String { bindings_at += 1 }
        }
        if (EXPERIMENTAL_HYGIENE || evaluator.outer == nil) && len(form.items) > bindings_at && form.items[bindings_at].kind == .Vector {
            vector := form.items[bindings_at]
            switch head {
            case "let", "loop":
                if head == "loop" && !rewrite_loop_binder(form, locals, aliases, generated) { break }
                ends: [dynamic]int
                defer delete(ends)
                bindings, _, parsed := parse_let_bindings(vector, &ends)
                defer delete(bindings)
                // Spliced bindings cannot be parsed until macro expansion.
                if parsed {
                    return rewrite_let_symbols(form, bindings[:], ends[:], locals, aliases, prefix, generated, true, evaluator)
                }
            case "fn", "defn", "defn-":
                names, _, _ = param_names_from_signature_vector(vector)
            case "defmacro", "defmacro-":
                if generated_macro {
                    if params, _, ok := macro_param_names_from_vector(vector); ok {
                        names = params
                    } else {
                        delete(params)
                    }
                }
            case "for":
                append_for_shadow_names(vector, &names)
                inner.mapped = true
            }
        }
        filtered_aliases: [dynamic]Alias_Prefix
        defer delete(filtered_aliases)
        body_aliases := aliases
        if len(names) > 0 {
            filtered_aliases = aliases_without_shadowed_names(aliases, names[:], mapped = inner.mapped)
            body_aliases = filtered_aliases[:]
        }
        if generated_macro && evaluator.definition != nil {
            append_macro_time_helper_names(&names, evaluator.definition.private_macros)
        }
        inner.names = names[:]
        rewritten.items = nil
        for item, idx in form.items {
            if idx == 2 && head == "__kvist_field" && item.kind == .Symbol {
                append(&rewritten.items, clone_cst_form(item))
                continue
            }
            if form.kind == .List && idx == 0 && quasiquote_type_form_candidate(item) {
                child, err_child, ok_child := rewrite_quasiquote_type_form_symbols(item, locals, aliases, prefix, evaluator)
                if !ok_child {
                    return CST_Form{}, err_child, false
                }
                append(&rewritten.items, child)
                continue
            }
            if EXPERIMENTAL_HYGIENE && head == "for" && idx == bindings_at && len(names) > 0 {
                // Only the targets declare names. The collection and
                // optional transform still see the surrounding scope.
                vector := item
                vector.items = nil
                for part, i in item.items {
                    target_scope := &inner if i < for_source_index(item) else generated
                    bare := transform_reference_position(item, "", i, aliases)
                    child, err, ok := rewrite_quasiquote_form_symbols(part, locals, aliases, prefix, evaluator, bare, target_scope)
                    if !ok { return {}, err, false }
                    append(&vector.items, child)
                }
                append(&rewritten.items, vector)
                continue
            }
            runtime_scope, runtime_aliases := generated, aliases
            if (idx > bindings_at || (generated_macro && idx == bindings_at)) && len(names) > 0 {
                runtime_scope, runtime_aliases = &inner, body_aliases
            }
            active, thread_step := collection_child_context(form, idx, runtime_aliases, threaded)
            protocol := protocol_argument(top_level, head, idx, item, runtime_aliases)
            bare := (form.kind == .List && (idx == 0 || protocol || thread_step)) || transform_reference_position(form, head, idx, active)
            child, err_child, ok_child := rewrite_quasiquote_form_symbols(item, locals, active, prefix, evaluator, bare, runtime_scope, threaded = thread_step)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&rewritten.items, child)
        }
    }
    return rewritten, Compile_Error{}, true
}

quasiquote_type_form_candidate :: proc(form: CST_Form) -> bool {
    if form.kind == .List && len(form.items) > 0 && form.items[0].kind == .Symbol {
        return type_constructor_symbol(form.items[0].text)
    }
    if form.kind == .Vector && len(form.items) > 0 {
        head := form.items[0]
        if head.kind == .Keyword || head.kind == .Symbol {
            text := head.text
            if head.kind == .Keyword && len(text) > 0 {
                text = text[1:]
            }
            return type_constructor_symbol(text)
        }
    }
    return false
}

rewrite_quasiquote_type_form_symbols :: proc(form: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, evaluator: ^Macro_Rewrite_Context) -> (CST_Form, Compile_Error, bool) {
    rewritten := form
    #partial switch form.kind {
    case .Symbol:
        if type_constructor_symbol(form.text) {
            return rewritten, Compile_Error{}, true
        }
        text, err_text, ok_text := rewrite_symbol_text(form.text, locals, aliases, prefix, form.span)
        if !ok_text {
            return CST_Form{}, err_text, false
        }
        return rewrite_symbol_form_text(form, text), Compile_Error{}, true
    case .List:
        if len(form.items) > 0 && form.items[0].kind == .Symbol && form.items[0].text == "unquote" {
            rewritten.items = nil
            append(&rewritten.items, form.items[0])
            for item in form.items[1:] {
                child, err_child, ok_child := rewrite_interpolation(item, locals, aliases, prefix, evaluator)
                if !ok_child {
                    return CST_Form{}, err_child, false
                }
                append(&rewritten.items, child)
            }
            return rewritten, Compile_Error{}, true
        }
        rewritten.items = nil
        for item, idx in form.items {
            if idx == 0 && item.kind == .Symbol && type_constructor_symbol(item.text) {
                append(&rewritten.items, item)
                continue
            }
            child, err_child, ok_child := rewrite_quasiquote_type_form_symbols(item, locals, aliases, prefix, evaluator)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&rewritten.items, child)
        }
    case .Vector:
        rewritten.items = nil
        for item, idx in form.items {
            if idx == 0 && (item.kind == .Keyword || item.kind == .Symbol) {
                head := item.text
                if item.kind == .Keyword && len(head) > 0 {
                    head = head[1:]
                }
                if type_constructor_symbol(head) {
                    append(&rewritten.items, item)
                    continue
                }
            }
            child, err_child, ok_child := rewrite_quasiquote_type_form_symbols(item, locals, aliases, prefix, evaluator)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&rewritten.items, child)
        }
    }
    return rewritten, Compile_Error{}, true
}

rewrite_decl_name :: proc(form: ^CST_Form, prefix: string) {
    if prefix == "" || form^.kind != .List || len(form^.items) < 2 || form^.items[1].kind != .Symbol {
        return
    }
    switch decl_head_name(form^) {
    case "def", "def-", "defvar", "defvar-", "defstruct", "defstruct-", "defenum", "defenum-", "defunion", "defunion-", "defn", "defn-", "defmacro", "defmacro-", "deftransform", "deftransform-", "defiter", "defiter-":
        form^.items[1] = rewrite_symbol_form_text(form^.items[1], fmt.tprintf("%s__%s", prefix, form^.items[1].text))
    }
}

type_constructor_symbol :: proc(text: string) -> bool {
    switch text {
    case "slice", "dynamic", "array", "map", "matrix", "ptr", "distinct", "fn", "type":
        return true
    }
    return false
}

rewrite_type_form_symbols :: proc(form: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string) -> (CST_Form, Compile_Error, bool) {
    rewritten := form
    #partial switch form.kind {
    case .Symbol:
        // A nested fn type can be parenthesized or split across several
        // forms. Its arrow is syntax even in a package that defines ->.
        if form.text == "->" || type_constructor_symbol(form.text) ||
           type_text_is_builtin_odin_scalar(form.text) ||
           form.text == "float" || form.text == "char" ||
           form.text == "Data" || form.text == "Data-Kind" || form.text == "Data-Entry" {
            return rewritten, Compile_Error{}, true
        }
        protocol := CORE_COLLECTIONS && referred_protocol(form, aliases)
        text, err_text, ok_text := rewrite_symbol_text(form.text, locals, aliases, prefix, form.span, protocol)
        if !ok_text {
            return CST_Form{}, err_text, false
        }
        return rewrite_symbol_form_text(form, text), Compile_Error{}, true
    case .List:
        rewritten.items = nil
        for item, idx in form.items {
            if idx == 0 && item.kind == .Symbol && type_constructor_symbol(item.text) {
                append(&rewritten.items, item)
                continue
            }
            child, err_child, ok_child := rewrite_type_form_symbols(item, locals, aliases, prefix)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&rewritten.items, child)
        }
    case .Vector:
        rewritten.items = nil
        for item, idx in form.items {
            if idx == 0 && (item.kind == .Keyword || item.kind == .Symbol) {
                head := item.text
                if item.kind == .Keyword && len(head) > 0 {
                    head = head[1:]
                }
                if type_constructor_symbol(head) {
                    append(&rewritten.items, item)
                    continue
                }
            }
            if item.kind == .Symbol && len(item.text) > 0 && item.text[len(item.text)-1] == ':' {
                append(&rewritten.items, item)
                continue
            }
            child, err_child, ok_child := rewrite_type_form_symbols(item, locals, aliases, prefix)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&rewritten.items, child)
        }
    }
    return rewritten, Compile_Error{}, true
}

rewrite_param_vector_signature :: proc(form: CST_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string) -> (CST_Form, Compile_Error, bool) {
    if form.kind != .Vector {
        return form, Compile_Error{}, true
    }
    rewritten := form
    rewritten.items = nil
    i := 0
    for i < len(form.items) {
        target := form.items[i]
        type_start := -1
        #partial switch target.kind {
        case .Symbol:
            append(&rewritten.items, target)
            _, _, parsed_type_start, has_annotation := typed_name_parts(form.items[:], i)
            if !has_annotation {
                i += 1
                continue
            }
            type_start = parsed_type_start
            if type_start == i+2 {
                append(&rewritten.items, form.items[i+1])
            }
        case .Brace:
            append(&rewritten.items, target)
            if i+1 < len(form.items) {
                append(&rewritten.items, form.items[i+1])
            }
            type_start = i + 2
        case:
            child, err_child, ok_child := rewrite_form_symbols(target, locals, aliases, prefix)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&rewritten.items, child)
            i += 1
            continue
        }

        if type_start >= len(form.items) {
            i += 1
            continue
        }
        _, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return CST_Form{}, err_type, false
        }
        for item in form.items[type_start:next_i] {
            type_item, err_type_item, ok_type_item := rewrite_type_form_symbols(item, locals, aliases, prefix)
            if !ok_type_item {
                return CST_Form{}, err_type_item, false
            }
            append(&rewritten.items, type_item)
        }
        i = next_i
        if i < len(form.items) && form.items[i].kind == .Keyword && form.items[i].text == ":default" {
            append(&rewritten.items, form.items[i])
            if i+1 >= len(form.items) {
                return CST_Form{}, Compile_Error{message = "missing default parameter value", span = form.items[i].span}, false
            }
            value, err_value, ok_value := rewrite_form_symbols(form.items[i+1], locals, aliases, prefix)
            if !ok_value {
                return CST_Form{}, err_value, false
            }
            append(&rewritten.items, value)
            i += 2
        }
    }
    return rewritten, Compile_Error{}, true
}

param_names_from_signature_vector :: proc(form: CST_Form) -> (names: [dynamic]string, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return names, Compile_Error{}, true
    }
    i := 0
    for i < len(form.items) {
        _, source_name, type_start, has_annotation := typed_name_parts(form.items[:], i)
        if !has_annotation {
            i += 1
            continue
        }
        append(&names, strings.trim_prefix(source_name, "$"))
        _, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return names, err_type, false
        }
        i = next_i
        if i < len(form.items) && form.items[i].kind == .Keyword && form.items[i].text == ":default" {
            i += 2
        }
    }
    return names, Compile_Error{}, true
}

aliases_without_shadowed_names :: proc(aliases: []Alias_Prefix, shadowed: []string, mapped := false) -> (out: [dynamic]Alias_Prefix) {
    for alias in aliases {
        name := alias.alias
        normalized: string
        defer delete(normalized)
        if mapped && len(shadowed) > 0 {
            if escaped := escaped_odin_keyword(name); escaped != "" {
                name = escaped
            } else if strings.contains_any(name, "-?!") {
                normalized = map_source_name(name)
                name = normalized
            }
        }
        if contains_text(shadowed, name) {
            continue
        }
        append(&out, alias)
    }
    return out
}

append_macro_time_helper_names :: proc(names: ^[dynamic]string, private_macros: []string) {
    helpers := [?]string{
        "not", "and", "or", "cond",
        "list", "vector", "brace", "forms",
        "first", "rest", "nth", "count", "slice", "concat",
        "str", "symbol", "keyword", "gensym",
        "contains?", "map", "filter", "some?", "every?", "reduce-right", "partition",
        "form?", "vector?", "brace?", "list?", "symbol?", "keyword?", "string?", "number?",
        "name", "source", "text",
    }
    for helper in helpers {
        if contains_text(private_macros, helper) {
            continue
        }
        if !contains_text(names[:], helper) {
            append(names, helper)
        }
    }
}

macro_param_names_from_vector :: proc(form: CST_Form) -> (names: [dynamic]string, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return names, Compile_Error{}, true
    }
    params, failure, parsed := parse_macro_param_vector(form)
    if !parsed { return nil, failure, false }
    defer delete(params.kinds)
    names = params.names
    if params.has_rest { append(&names, params.rest_name) }
    return names, Compile_Error{}, true
}

rewrite_macro_top_form :: proc(top: CST_Top_Form, locals: ^Rewrite_Locals, private_macros: []string, aliases: []Alias_Prefix, prefix: string) -> (CST_Top_Form, Compile_Error, bool) {
    form := top.form
    rewritten := top
    rewritten.form = form
    rewritten.form.items = nil

    params_index := 2
    if params_index < len(form.items) && form.items[params_index].kind == .String {
        params_index += 1
    }

    body_locals := Rewrite_Locals{outer = locals}
    body_aliases := aliases
    shadowed_names: [dynamic]string
    filtered_aliases: [dynamic]Alias_Prefix
    defer delete(shadowed_names)
    defer delete(filtered_aliases)
    if params_index < len(form.items) && form.items[params_index].kind == .Vector {
        param_names, err_param_names, ok_param_names := macro_param_names_from_vector(form.items[params_index])
        if !ok_param_names {
            return CST_Top_Form{}, err_param_names, false
        }
        // Parameters can shadow an alias. A bare evaluator helper like
        // map must still allow qualified names such as map.entry.
        filtered_aliases = aliases_without_shadowed_names(aliases, param_names[:])
        body_aliases = filtered_aliases[:]
        shadowed_names = param_names
        parameter_count := len(shadowed_names)
        append_macro_time_helper_names(&shadowed_names, private_macros)
        body_locals.shadowed = shadowed_names[:parameter_count]
        body_locals.evaluator_helpers = shadowed_names[parameter_count:]
    }

    definition := Macro_Definition{locals = locals, aliases = aliases, private_macros = private_macros}
    inner := Refer_Scope{names = shadowed_names[:], macro_definition = &definition}
    for item, idx in form.items {
        if prefix != "" && idx == 1 && item.kind == .Symbol {
            renamed := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
            append(&rewritten.form.items, renamed)
            continue
        }
        if idx <= params_index {
            append(&rewritten.form.items, clone_cst_form(item))
            continue
        }
        child, err_child, ok_child := rewrite_form_symbols(item, &body_locals, body_aliases, prefix, scope = &inner)
        if !ok_child {
            return CST_Top_Form{}, err_child, false
        }
        append(&rewritten.form.items, child)
    }
    return rewritten, Compile_Error{}, true
}

rewrite_params_index :: proc(form: CST_Form) -> int {
    params_index := 2
    if decl_head_name(form) == "fn" { params_index = 1 }
    if params_index+1 < len(form.items) &&
       form.items[params_index].kind == .Keyword &&
       form.items[params_index].text == ":abi" &&
       form.items[params_index+1].kind == .String {
        params_index += 2
    }
    if params_index < len(form.items) && form.items[params_index].kind == .String {
        params_index += 1
    }

    return params_index
}

// A package can export a procedure called int. In (apply int n) it is
// still callable, while (convert int n) may explicitly require a type.
// Consult a signature only for this collision, before qualifying names.
rewrite_scalar_type_argument :: proc(locals: ^Rewrite_Locals, form: CST_Form, index: int, scope: ^Refer_Scope) -> bool {
    if form.kind != .List || index < 1 || form.items[index].kind != .Symbol { return false }
    name := form.items[index].text
    if !type_text_is_builtin_odin_scalar(name) || !rewrite_has_local(locals, name) { return false }
    head := decl_head_name(form)
    if head == "" || scope_contains_name(scope, head) { return false }
    if !rewrite_has_local(locals, head) {
        return index == 1 && (head == "size-of" || head == "align-of") && !scope_contains_name(scope, name)
    }
    root := locals
    for root.outer != nil { root = root.outer }
    for top in root.forms {
        decl := top.form
        kind := decl_head_name(decl)
        if (kind != "defn" && kind != "defn-") || len(decl.items) < 3 || !is_symbol(decl.items[1], head) { continue }
        params_index := rewrite_params_index(decl)
        if params_index >= len(decl.items) { return false }
        params, _, valid := parse_param_vector(decl.items[params_index])
        defer delete(params)
        if !valid { return false }
        args := form.items[1:]
        fn := Proc_Decl{params = params}
        slot, found := call_parameter_index(selected_arguments(&fn, args), index-1)
        return found && params[slot].ty == "typeid" && strings.has_prefix(params[slot].name, "$")
    }
    return false
}

rewrite_proc_like_form :: proc(top: CST_Top_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string, scope: ^Refer_Scope = nil) -> (CST_Top_Form, Compile_Error, bool) {
    form := top.form
    rewritten := top
    rewritten.form = form
    rewritten.form.items = nil

    params_index := rewrite_params_index(form)
    body_locals := Rewrite_Locals{outer = locals}
    body_aliases := aliases
    shadowed_params: [dynamic]string
    defer delete(shadowed_params)
    filtered_aliases: [dynamic]Alias_Prefix
    defer delete(filtered_aliases)
    if params_index < len(form.items) && form.items[params_index].kind == .Vector {
        param_names, err_param_names, ok_param_names := param_names_from_signature_vector(form.items[params_index])
        if !ok_param_names {
            return CST_Top_Form{}, err_param_names, false
        }
        shadowed_params = param_names
        body_locals.shadowed = shadowed_params[:]
        filtered_aliases = aliases_without_shadowed_names(aliases, shadowed_params[:])
        body_aliases = filtered_aliases[:]
    }

    inner := Refer_Scope{parent = scope, names = shadowed_params[:]}
    i := 0
    for i < len(form.items) {
        item := form.items[i]
        if prefix != "" && i == 1 && item.kind == .Symbol {
            renamed := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
            append(&rewritten.form.items, renamed)
            i += 1
            continue
        }
        if i == params_index {
            params, err_params, ok_params := rewrite_param_vector_signature(item, locals, aliases, prefix)
            if !ok_params {
                return CST_Top_Form{}, err_params, false
            }
            append(&rewritten.form.items, params)
            i += 1
            continue
        }
        if i == params_index+1 && is_symbol(item, "->") {
            append(&rewritten.form.items, item)
            if i+1 >= len(form.items) {
                return CST_Top_Form{}, Compile_Error{message = "missing return spec after '->'", span = item.span}, false
            }
            if form.items[i+1].kind == .Vector && vector_is_named_returns(form.items[i+1]) {
                named, err_named, ok_named := rewrite_type_form_symbols(form.items[i+1], locals, aliases, prefix)
                if !ok_named {
                    return CST_Top_Form{}, err_named, false
                }
                append(&rewritten.form.items, named)
                i += 2
                continue
            }
            _, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], i+1)
            if !ok_type {
                return CST_Top_Form{}, err_type, false
            }
            for type_item in form.items[i+1:next_i] {
                rewritten_type_item, err_type_item, ok_type_item := rewrite_type_form_symbols(type_item, locals, aliases, prefix)
                if !ok_type_item {
                    return CST_Top_Form{}, err_type_item, false
                }
                append(&rewritten.form.items, rewritten_type_item)
            }
            if (decl_head_name(form) == "defiter" || decl_head_name(form) == "defiter-") &&
               next_i < len(form.items) &&
               form.items[next_i].kind == .Keyword &&
               form.items[next_i].text == ":yield" {
                append(&rewritten.form.items, form.items[next_i])
                if next_i+1 >= len(form.items) {
                    return CST_Top_Form{}, Compile_Error{message = "missing item type after ':yield'", span = form.items[next_i].span}, false
                }
                _, next_item_i, err_item_type, ok_item_type := parse_type_text_from_forms(form.items[:], next_i+1)
                if !ok_item_type {
                    return CST_Top_Form{}, err_item_type, false
                }
                for type_item in form.items[next_i+1:next_item_i] {
                    rewritten_type_item, err_type_item, ok_type_item := rewrite_type_form_symbols(type_item, locals, aliases, prefix)
                    if !ok_type_item {
                        return CST_Top_Form{}, err_type_item, false
                    }
                    append(&rewritten.form.items, rewritten_type_item)
                }
                i = next_item_i
                continue
            }
            i = next_i
            continue
        }

        child, err_child, ok_child := rewrite_form_symbols(item, &body_locals, body_aliases, prefix, scope = &inner)
        if !ok_child {
            return CST_Top_Form{}, err_child, false
        }
        append(&rewritten.form.items, child)
        i += 1
    }
    return rewritten, Compile_Error{}, true
}

rewrite_struct_top_form :: proc(top: CST_Top_Form, locals: ^Rewrite_Locals, aliases: []Alias_Prefix, prefix: string) -> (CST_Top_Form, Compile_Error, bool) {
    rewritten := top
    rewritten.form = top.form
    rewritten.form.items = nil
    rewrote_fields := false
    for item, idx in top.form.items {
        if idx == 1 {
            renamed := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
            append(&rewritten.form.items, renamed)
            continue
        }
        if item.kind != .Vector || rewrote_fields {
            append(&rewritten.form.items, clone_cst_form(item))
            continue
        }
        rewrote_fields = true
        fields := item
        fields.items = nil
        field_idx := 0
        for field_idx < len(item.items) {
            append(&fields.items, clone_cst_form(item.items[field_idx]))
            _, _, type_start, has_annotation := typed_name_parts(item.items[:], field_idx)
            if !has_annotation || type_start >= len(item.items) {
                field_idx += 1
                continue
            }
            if type_start == field_idx+2 {
                append(&fields.items, clone_cst_form(item.items[field_idx+1]))
            }
            _, next_idx, err_type, ok_type := parse_type_text_from_forms(item.items[:], type_start)
            if !ok_type {
                return CST_Top_Form{}, err_type, false
            }
            for type_item in item.items[type_start:next_idx] {
                field_type, err_field_type, ok_field_type := rewrite_type_form_symbols(type_item, locals, aliases, prefix)
                if !ok_field_type {
                    return CST_Top_Form{}, err_field_type, false
                }
                append(&fields.items, field_type)
            }
            field_idx = next_idx
            parsing_modifiers := true
            for parsing_modifiers &&
                field_idx < len(item.items) &&
                item.items[field_idx].kind == .Keyword {
                marker := item.items[field_idx]
                switch marker.text {
                case ":using":
                    append(&fields.items, clone_cst_form(marker))
                    field_idx += 1
                case ":default":
                    append(&fields.items, clone_cst_form(marker))
                    if field_idx+1 >= len(item.items) {
                        field_idx += 1
                        continue
                    }
                    default_value, err_default, ok_default := rewrite_form_symbols(
                        item.items[field_idx+1],
                        locals,
                        aliases,
                        prefix,
                    )
                    if !ok_default {
                        return CST_Top_Form{}, err_default, false
                    }
                    append(&fields.items, default_value)
                    field_idx += 2
                case:
                    parsing_modifiers = false
                }
            }
        }
        append(&rewritten.form.items, fields)
    }
    return rewritten, Compile_Error{}, true
}

rewrite_top_form :: proc(top: CST_Top_Form, locals: []string, private_macros: []string, aliases: []Alias_Prefix, prefix: string) -> (CST_Top_Form, Compile_Error, bool) {
    // Root declarations keep their unqualified names.
    index: Rewrite_Locals
    if prefix != "" { index = index_rewrite_locals(locals) }
    defer delete(index.declarations)
    return rewrite_package_top_form(top, &index, private_macros, aliases, prefix)
}

rewrite_package_top_form :: proc(top: CST_Top_Form, locals: ^Rewrite_Locals, private_macros: []string, aliases: []Alias_Prefix, prefix: string) -> (CST_Top_Form, Compile_Error, bool) {
    if discovering_members != nil { discovering_members.current_path = top.source_path }
    rewritten := top
    if prefix != "" &&
       top.form.kind == .List &&
       len(top.form.items) == 2 &&
       is_symbol(top.form.items[0], "odin") &&
       top.form.items[1].kind == .String {
        for alias_map in aliases {
            if alias_map.prefix != prefix || alias_map.alias == "" {
                continue
            }
            package_prefix := map_source_name(alias_map.alias)
            old_prefix := fmt.tprintf("%s__", package_prefix)
            new_prefix := fmt.tprintf("%s__", prefix)
            replacement, allocated := strings.replace_all(top.form.items[1].text, old_prefix, new_prefix, context.allocator)
            rewritten = clone_cst_top_form(top)
            delete(rewritten.form.items[1].text)
            if allocated {
                rewritten.form.items[1].text = replacement
            } else {
                rewritten.form.items[1].text = strings.clone(replacement)
            }
            delete(package_prefix)
            delete(old_prefix)
            delete(new_prefix)
            return rewritten, Compile_Error{}, true
        }
    }
    // Both resolution passes must respect lexical bindings, including
    // when the post-expansion pass has only qualified package aliases.
    scoped := prefix != "" || len(aliases) > 0 || EXPERIMENTAL_TYPED_MACROS
    if scoped &&
       top.form.kind == .List &&
       len(top.form.items) >= 2 &&
       top.form.items[1].kind == .Symbol {
        head := decl_head_name(top.form)
        if head == "defn" || head == "defn-" || head == "defiter" || head == "defiter-" {
            return rewrite_proc_like_form(top, locals, aliases, prefix)
        }
        if is_macro_decl_head(head) {
            return rewrite_macro_top_form(top, locals, private_macros, aliases, prefix)
        }
        if prefix != "" && is_top_level_decl_head(head) {
            if head == "defstruct" || head == "defstruct-" {
                return rewrite_struct_top_form(top, locals, aliases, prefix)
            }
            if head == "defenum" || head == "defenum-" {
                renamed := top
                renamed.form = top.form
                renamed.form.items = nil
                for item, idx in top.form.items {
                    if idx == 1 {
                        name := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
                        append(&renamed.form.items, name)
                    } else {
                        append(&renamed.form.items, clone_cst_form(item))
                    }
                }
                return renamed, Compile_Error{}, true
            }
            if head == "def" || head == "def-" {
                value_index := 2
                if len(top.form.items) > 3 && top.form.items[2].kind == .String {
                    value_index = 3
                }
                if value_index < len(top.form.items) &&
                   top.form.items[value_index].kind == .List &&
                   len(top.form.items[value_index].items) > 0 &&
                   is_symbol(top.form.items[value_index].items[0], "overload") {
                    rewritten.form = top.form
                    rewritten.form.items = nil
                    for item, idx in top.form.items {
                        if idx == 1 {
                            renamed := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
                            append(&rewritten.form.items, renamed)
                            continue
                        }
                        if idx == value_index {
                            overload_form := item
                            overload_form.items = nil
                            append(&overload_form.items, item.items[0])
                            for member in item.items[1:] {
                                child, err_child, ok_child := rewrite_form_symbols(member, locals, aliases, prefix)
                                if !ok_child {
                                    return CST_Top_Form{}, err_child, false
                                }
                                append(&overload_form.items, child)
                            }
                            append(&rewritten.form.items, overload_form)
                            continue
                        }
                        append(&rewritten.form.items, item)
                    }
                    return rewritten, Compile_Error{}, true
                }
                if type_alias_candidate_from_forms(top.form.items[:], value_index) &&
                   !(value_index+1 == len(top.form.items) && referred_initializer(top.form.items[value_index], aliases)) {
                    _, next_type, _, ok_type := parse_type_text_from_forms(top.form.items[:], value_index)
                    if ok_type && next_type == len(top.form.items) {
                        rewritten.form = top.form
                        rewritten.form.items = nil
                        for item, idx in top.form.items {
                            if idx == 1 {
                                renamed := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
                                append(&rewritten.form.items, renamed)
                                continue
                            }
                            if idx >= value_index {
                                child, err_child, ok_child := rewrite_type_form_symbols(item, locals, aliases, prefix)
                                if !ok_child {
                                    return CST_Top_Form{}, err_child, false
                                }
                                append(&rewritten.form.items, child)
                                continue
                            }
                            append(&rewritten.form.items, item)
                        }
                        return rewritten, Compile_Error{}, true
                    }
                }
            }
            rewritten.form = top.form
            rewritten.form.items = nil
            for item, idx in top.form.items {
                if idx == 1 {
                    renamed := rewrite_symbol_form_text(item, fmt.tprintf("%s__%s", prefix, item.text))
                    append(&rewritten.form.items, renamed)
                } else {
                    bare := transform_reference_position(top.form, head, idx, aliases)
                    child, err_child, ok_child := rewrite_form_symbols(item, locals, aliases, prefix, bare)
                    if !ok_child {
                        return CST_Top_Form{}, err_child, false
                    }
                    append(&rewritten.form.items, child)
                }
            }
            return rewritten, Compile_Error{}, true
        }
    }
    form, err_form, ok_form := rewrite_form_symbols(top.form, locals, aliases, prefix, top_level = true)
    if !ok_form {
        return CST_Top_Form{}, err_form, false
    }
    rewritten.form = form
    rewrite_decl_name(&rewritten.form, prefix)
    return rewritten, Compile_Error{}, true
}
