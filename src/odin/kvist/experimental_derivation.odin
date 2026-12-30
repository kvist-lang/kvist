package kvist

import "core:fmt"
import "core:strings"

EXPERIMENTAL_DERIVATION :: #config(KVIST_EXPERIMENTAL_DERIVATION, false)

// This view borrows the ordinary expansion. A macro gets independent syntax
// for its target, never the table, the declaration or a writable parser node.
Derivation_Target :: struct {
    declaration: CST_Top_Form,
    receiver: CST_Form,
    helpers: ^Build_Helpers,
}

@(thread_local)
active_derivation: ^Derivation_Target

derivation_request :: proc(form: CST_Form) -> bool {
    return EXPERIMENTAL_DERIVATION && decl_head_name(form) == "derive"
}

// A source import must go through alias resolution. In particular, a
// guessed canonical spelling cannot expose a private package declaration.
unresolved_package_name :: proc(decl, reference: CST_Form) -> bool {
    return decl.items[1].source_text != "" && reference.source_text == ""
}

derivation_shape :: proc(form: CST_Form) -> bool {
    return len(form.items) >= 4 && form.items[1].kind == .Symbol &&
           form.items[2].kind == .Symbol && form.items[3].kind == .Symbol
}

// Preserve the individual syntax forms of a type, including [] followed
// by a separate element form. Default expressions and :using are not types.
declaration_field_form :: proc(key: CST_Form, name: string, types: []CST_Form) -> CST_Form {
    row := CST_Form{kind = .Vector, span = key.span, member_origin = .Field}
    row.span.end = types[len(types)-1].span.end
    append(&row.items, runtime_macro_symbol(name, key.span))
    for ty in types { append(&row.items, clone_cst_form(ty)) }
    for &item in row.items { item.member_origin = .Field }
    return row
}

macro_declaration_members :: proc(
    form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    target := active_derivation
    op := form.items[0].text
    typed := EXPERIMENTAL_TYPED_MACROS && active_typed_macro
    if len(form.items) != 2 || (target == nil && !typed) {
        expected := "a Type parameter" if typed else "the type passed to derive"
        return {}, {message = fmt.tprintf("%s expects %s", op, expected), span = macro_generated_span(form.span)}, false
    }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if typed && arg.kind == .Form && arg.form.member_origin == .None && arg.form.typed_declaration != 0 {
        declaration, _ := typed_macro_origin(arg.form)
        return macro_inspect_members(op, arg.form, declaration)
    }
    if target == nil {
        return {}, {message = fmt.tprintf("%s expects a Type parameter", op), span = macro_generated_span(form.span)}, false
    }
    if arg.kind != .Form || !is_symbol(arg.form, target.receiver.text) {
        return {}, {message = fmt.tprintf("%s can only inspect the requested type", op), span = target.receiver.span}, false
    }
    return macro_inspect_members(op, target.receiver, target.declaration)
}

// Both legacy derivation and typed macros use the existing declaration parsers.
macro_inspect_members :: proc(
    op: string, receiver: CST_Form, declaration: CST_Top_Form,
) -> (Macro_Value, Compile_Error, bool) {
    decl := declaration.form
    i := 2
    if len(decl.items) > i && decl.items[i].kind == .String { i += 1 }
    head := decl_head_name(decl)
    fields := op == "struct-fields" || op == "type.fields"
    valid_kind := (head == "defstruct" || head == "defstruct-") if fields else
                  (head == "defenum" || head == "defenum-")
    payloads := op == "type.payloads"
    if payloads { valid_kind = head == "defunion" || head == "defunion-" }
    if i >= len(decl.items) || !valid_kind {
        expected := "defstruct" if fields else "defenum"
        if payloads { expected = "defunion" }
        return {}, {message = fmt.tprintf("%s expects a %s declaration", op, expected), span = receiver.span}, false
    }
    members := decl.items[i]
    result := Macro_Value{kind = .Forms, owns_forms = true, owns_form_contents = true}
    if payloads {
        parsed, err, valid := parse_union_variants(members, &result.forms)
        defer delete(parsed)
        if !valid {
            macro_value_delete_backing(&result)
            err.note = compile_note("invalid union declaration", declaration, err.span)
            err.span = macro_generated_span(receiver.span)
            return {}, err, false
        }
    } else if fields {
        parsed, err, valid := parse_defstruct_fields(members, &result.forms)
        defer delete(parsed)
        if !valid {
            macro_value_delete_backing(&result)
            err.note = compile_note("invalid field declaration", declaration, err.span)
            err.span = macro_generated_span(receiver.span)
            return {}, err, false
        }
    } else {
        parsed, err, valid := parse_enum_variants(members)
        defer delete(parsed)
        if !valid {
            err.note = compile_note("invalid enum declaration", declaration, err.span)
            err.span = macro_generated_span(receiver.span)
            return {}, err, false
        }
        stride := 2 if members.kind == .Brace else 1
        for variant, j in parsed {
            symbol := runtime_macro_symbol(variant.source_name, members.items[j*stride].span)
            symbol.member_origin = .Variant
            append(&result.forms, symbol)
        }
    }
    if receiver.typed_declaration != 0 {
        for &member in result.forms {
            member.typed_declaration = receiver.typed_declaration
            for &item in member.items { item.typed_declaration = receiver.typed_declaration }
        }
    }
    return result, {}, true
}

// An explicit destination lets package resolution and REPL replacement see
// the generated binding before macro execution. A generator may delegate to
// another generator, but cannot change its target or depend on its own output.
expand_derivation :: proc(
    request: CST_Form, declaration: CST_Top_Form, macros: []User_Macro, helpers: ^Build_Helpers,
) -> (CST_Form, Compile_Error, bool) {
    target := Derivation_Target{declaration = declaration, receiver = request.items[2], helpers = helpers}
    previous := active_derivation
    active_derivation = &target
    defer active_derivation = previous
    current := request
    chain: [dynamic]string
    defer delete(chain)
    for {
        generator := current.items[1]
        if contains_text(chain[:], generator.text) || len(chain) >= 64 {
            append(&chain, generator.text)
            return {}, {message = fmt.tprintf("cyclic or excessive derivation: %s", strings.join(chain[:], " -> ")), span = request.span}, false
        }
        append(&chain, generator.text)
        macro_decl, found := find_call_macro(macros, generator)
        if !found || (macro_decl.package_qualified && generator.source_text == "") {
            return {}, {message = fmt.tprintf("derive expects a macro, got %s", display_head_name(generator.text)), span = generator.span}, false
        }
        call := CST_Form{kind = .List, span = request.span}
        append(&call.items, ..current.items[1:])
        generated, err, ok := expand_user_macro_call_to_forms(macro_decl, call, macros)
        delete(call.items)
        if !ok {
            // Evaluator errors can originate in another file. The source
            // attached to this top form is always the caller's.
            err.span = request.span
            return {}, err, false
        }
        if len(generated) != 1 {
            return {}, {message = "derive must generate exactly one defn", span = request.span}, false
        }
        current = generated[0]
        if !derivation_request(current) { break }
        if !derivation_shape(current) || !is_symbol(current.items[2], target.receiver.text) ||
           !is_symbol(current.items[3], request.items[3].text) {
            return {}, {message = "a delegated derive must preserve the requested type and function name", span = request.span}, false
        }
    }
    if decl_head_name(current) != "defn" || len(current.items) < 2 || !is_symbol(current.items[1], request.items[3].text) {
        return {}, {message = fmt.tprintf("derive must generate defn %s", display_head_name(request.items[3].text)), span = request.span}, false
    }
    current.span = request.span
    return macroexpand_cst_form_with_macros(current, macros, head_checked = true)
}

// The snapshot contains only declarations produced by ordinary expansion.
// Import snapshots store requests intact, so editing an entry type also
// reruns generators when all of the imported macro code was reused.
expand_derivation_requests :: proc(
    forms: []CST_Top_Form, macros: []User_Macro, generated: ^Generated_Collections = nil,
    aliases: []Alias_Prefix = nil, interactive := false,
    session_source := "", eval_source := "", submitted_start := 0,
) -> (Compile_Error, bool) {
    pending := false
    for top in forms {
        if derivation_request(top.form) { pending = true; break }
    }
    if !pending { return {}, true }
    helpers: Build_Helpers
    defer build_helpers_delete(&helpers)
    types := make(map[string]int)
    defer delete(types)
    for top, i in forms {
        switch decl_head_name(top.form) {
        case "import":
            when EXPERIMENTAL_BUILD_CALL {
                if entry, ok := import_entry_from_form(top.form); ok {
                    // Never infer a library from its alias. A conflicting
                    // import makes the name ineligible regardless of order.
                    previous, seen := helpers.string_imports[entry.alias]
                    helpers.string_imports[entry.alias] = entry.path == "core:strings" && (!seen || previous)
                }
            }
        case "defn", "defn-":
            when EXPERIMENTAL_BUILD_CALL {
                if name, ok := decl_symbol_name(top.form); ok {
                    helpers.procedures[name] = declaration_source(top, interactive, i < submitted_start, session_source, eval_source)
                }
            }
        case "defstruct", "defstruct-", "defenum", "defenum-":
            if name, ok := decl_symbol_name(top.form); ok { types[name] = i }
        }
    }
    for &top, position in forms {
        request := top.form
        if !derivation_request(request) { continue }
        err := Compile_Error{source_path = top.source_path, source_file = top.source_file, span = request.span}
        // Retained requests use offsets into the session buffer, independently
        // of an edited declaration in the current submission.
        if interactive && position < submitted_start && request.span.source == .Eval {
            err.source_path, err.source_file = REPL_SESSION_PATH, session_source
        }
        if !derivation_shape(request) {
            err.message = "expected (derive generator Type function-name ...)"
            return err, false
        }
        receiver := request.items[2]
        index, found := types[receiver.text]
        if !found || unresolved_package_name(forms[index].form, receiver) {
            err.span = receiver.span
            err.message = fmt.tprintf("derive requires a visible defstruct or defenum, got %s", display_head_name(receiver.text))
            return err, false
        }
        declaration := declaration_source(forms[index], interactive, index < submitted_start, session_source, eval_source)
        helpers.needs_wide_int = false
        output, failure, ok := expand_derivation(request, declaration, macros, &helpers)
        if ok && CORE_COLLECTIONS {
            failure, ok = resolve_generated_collections(generated, top.source_path, &output, macros)
        }
        if ok && interactive {
            if len(aliases) > 0 {
                resolved, rewrite_err, valid := rewrite_top_form({form = output}, nil, nil, aliases, "")
                output, failure, ok = resolved.form, rewrite_err, valid
            }
            if ok && CORE_COLLECTIONS && len(aliases) > 0 && aliases[len(aliases)-1].alias == CORE_COLLECTION_ALIAS {
                state: Generated_Collections
                record_collection_scope(&state, []CST_Top_Form{{form = request}}, nil, aliases)
                failure, ok = resolve_generated_collections(&state, "", &output, macros)
            }
            if ok && request.span.source == .File { rewrite_repl_stream_output_form(&output) }
        }
        if !ok {
            failure.source_path, failure.source_file = err.source_path, err.source_file
            return failure, false
        }
        top.build_needs_wide_int = helpers.needs_wide_int
        top.form = output
    }
    return {}, true
}

declaration_source :: proc(top: CST_Top_Form, interactive, retained: bool, session_source, eval_source: string) -> CST_Top_Form {
    decl := top
    if interactive && decl.form.span.source == .Eval {
        if retained {
            decl.source_path, decl.source_file = REPL_SESSION_PATH, session_source
        } else {
            decl.source_file = eval_source
        }
    }
    return decl
}
