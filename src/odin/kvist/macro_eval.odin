package kvist

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "base:runtime"

builtin_macro_kind :: proc(head: string) -> Builtin_Macro_Kind {
    switch head {
    case "with-allocator":
        return .With_Allocator
    case "with-temp-allocator":
        return .With_Temp_Allocator
    }
    return .None
}

macro_record_source_map :: proc(e: ^Macro_Expander, start_line, end_line: int, span: Span) {
    if e.source_map == nil || end_line < start_line {
        return
    }
    append(e.source_map, Source_Map_Entry{
        generated_start_line = start_line,
        generated_end_line   = end_line,
        source_span          = span,
    })
}

macro_emit_line :: proc(e: ^Macro_Expander, text: string, span: Span) {
    strings.write_string(&e.builder, text)
    strings.write_byte(&e.builder, '\n')
    macro_record_source_map(e, e.line, e.line, span)
    e.line += 1
}

macro_symbol :: proc(text: string, span: Span) -> CST_Form {
    return CST_Form{kind = .Symbol, text = text, span = span}
}

parse_macro_param_vector :: proc(form: CST_Form) -> (params: Macro_Param_Spec, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return params, Compile_Error{message = "defmacro expects a parameter vector", span = form.span}, false
    }
    defer if !ok {
        delete(params.names)
        delete(params.kinds)
        params = {}
    }
    i := 0
    for i < len(form.items) {
        item := form.items[i]
        if item.kind != .Symbol {
            return params, Compile_Error{message = "defmacro parameter must be a symbol", span = item.span}, false
        }
        if item.text == "&" {
            if params.has_rest || i+1 != len(form.items)-1 || form.items[i+1].kind != .Symbol {
                return params, Compile_Error{message = "defmacro rest parameters must be written as '& name' at the end", span = item.span}, false
            }
            rest := form.items[i+1]
            when EXPERIMENTAL_TYPED_MACROS {
                if rest.text == "&" || rest.text == "#form" || strings.has_suffix(rest.text, ":") {
                    return params, {message = "defmacro rest parameters must be written as '& name' at the end", span = rest.span}, false
                }
            }
            params.has_rest = true
            params.rest_name = rest.text
            return params, Compile_Error{}, true
        }
        name := item.text
        kind := Macro_Param_Kind.Untyped
        when EXPERIMENTAL_TYPED_MACROS {
            if item.text == "#form" {
                return params, {message = "#form follows an untyped macro parameter", span = item.span}, false
            }
            mapped, source, type_start, typed := typed_name_parts(form.items[:], i)
            if typed {
                delete(mapped)
                if source == "&" || source == "#form" || strings.has_suffix(source, ":") {
                    return params, {message = "invalid typed macro parameter name", span = item.span}, false
                }
                if type_start >= len(form.items) {
                    return params, {message = "defmacro parameter is missing its type", span = item.span}, false
                }
                ty := form.items[type_start]
                switch ty.text {
                case "Form":   kind = .Form
                case "Symbol": kind = .Symbol
                case "Type":   kind = .Type
                case "int":    kind = .Int
                case "bool":   kind = .Bool
                case "string": kind = .String
                case:
                    return params, {message = "defmacro parameter type must be Form, Symbol, Type, int, bool or string", span = ty.span}, false
                }
                name = source
                i = type_start
            }
        }
        if i+1 < len(form.items) && is_symbol(form.items[i+1], "#form") {
            if kind != .Untyped {
                return params, {message = "defmacro parameter cannot combine a type and #form", span = form.items[i+1].span}, false
            }
            kind = .Raw_Form
            i += 1
        }
        append(&params.names, name)
        append(&params.kinds, kind)
        i += 1
    }
    return params, Compile_Error{}, true
}

parse_user_macro_decl :: proc(top: CST_Top_Form) -> (macro_decl: User_Macro, err: Compile_Error, ok: bool) {
    form := top.form
    if !is_defmacro_form(form) {
        return macro_decl, Compile_Error{message = "expected defmacro form", span = form.span}, false
    }
    if len(form.items) < 4 {
        return macro_decl, Compile_Error{message = "defmacro expects a name, parameter vector, and body", span = form.span}, false
    }
    if form.items[1].kind != .Symbol {
        return macro_decl, Compile_Error{message = "defmacro expects a symbol name", span = form.items[1].span}, false
    }

    params_index := 2
    doc_lines := top.doc_lines
    doc_lines_owned := false
    if len(form.items) > 4 && form.items[2].kind == .String {
        doc_text := unquote_string(form.items[2].text)
        extra_doc_lines := doc_lines_from_string(doc_text)
        doc_lines = append_doc_lines(doc_lines[:], extra_doc_lines[:])
        doc_lines_owned = true
        delete(doc_text)
        delete(extra_doc_lines)
        params_index = 3
    }
    defer if doc_lines_owned {
        delete(doc_lines)
    }
    if params_index >= len(form.items) || form.items[params_index].kind != .Vector {
        return macro_decl, Compile_Error{message = "defmacro expects a parameter vector", span = form.span}, false
    }
    params, err_params, ok_params := parse_macro_param_vector(form.items[params_index])
    if !ok_params {
        return macro_decl, err_params, false
    }
    defer delete(params.names)
    defer delete(params.kinds)
    if params_index+1 >= len(form.items) {
        return macro_decl, Compile_Error{message = "defmacro body is empty", span = form.span}, false
    }
    body: [dynamic]CST_Form
    defer delete(body)
    for item in form.items[params_index+1:] {
        append(&body, item)
    }
    return User_Macro{
        protocol_adapter = standard_protocol_adapter_macro(top),
        core_function = installed_core_function(top),
        package_qualified = form.items[1].source_text != "",
        core_string_op = imported_core_string_operation(top),
        name      = strings.clone(form.items[1].text),
        doc_lines = clone_string_slice(doc_lines[:]),
        params    = Macro_Param_Spec{
            names       = clone_string_slice(params.names[:]),
            kinds       = clone_macro_param_kinds(params.kinds[:]),
            has_rest    = params.has_rest,
            rest_name   = strings.clone(params.rest_name),
        },
        body      = clone_cst_form_slice(body[:]),
        span      = form.span,
    }, Compile_Error{}, true
}

// Borrowed, expansion-scoped index. Never retain macro names or definitions
// across compilations/REPL generations. A nested expansion restores its parent.
Macro_Lookup_Index :: struct {
    declarations: []CST_Top_Form,
    expanded: []CST_Top_Form,
    initializer: Span,
    local_initializer: Span,
    has_functions: bool,
    in_core_function: bool,
    used_signature: bool,
    used_capture: bool,
    macros: []User_Macro,
    positions: map[string]int,
}

@(thread_local)
active_macro_lookup_index: ^Macro_Lookup_Index

@(thread_local)
active_macro_call_span: Span

@(thread_local)
active_macro_call_span_set: bool

@(thread_local)
active_macro_expr_depth: int

MACRO_EVAL_SAFE_NESTING_LIMIT :: 160

macro_generated_span :: proc(template_span: Span) -> Span {
    // Quasiquote-authored forms belong to the invocation, not the macro
    // definition. Unquoted and spliced forms bypass this helper and retain
    // their original caller spans.
    if active_macro_call_span_set {
        return active_macro_call_span
    }
    return template_span
}

find_user_macro :: proc(macros: []User_Macro, name: string) -> (User_Macro, bool) {
    index := active_macro_lookup_index
    if index != nil && len(index.macros) == len(macros) &&
       raw_data(index.macros) == raw_data(macros) {
        if position, found := index.positions[name]; found {
            return macros[position], true
        }
        return User_Macro{}, false
    }
    for i := len(macros) - 1; i >= 0; i -= 1 {
        if macros[i].name == name {
            return macros[i], true
        }
    }
    return User_Macro{}, false
}

macro_error_with_expansion_context :: proc(macro_decl: User_Macro, err: Compile_Error) -> Compile_Error {
    // Installed composition helpers are private implementation details.
    // Keep the diagnostic at the source operand, without a macro stack.
    if macro_decl.core_function || planning_native_match() { return err }
    name := macro_decl.name
    if macro_decl.package_qualified && ((EXPERIMENTAL_DERIVATION && active_derivation != nil) ||
       (EXPERIMENTAL_TYPED_MACROS && (active_typed_macro || macro_has_typed_params(macro_decl.params)))) {
        name = display_head_name(name)
    }
    return Compile_Error{
        message = fmt.tprintf("while expanding macro %s: %s", name, err.message),
        span    = err.span,
        note    = err.note,
    }
}

typed_macro_visible :: proc(decl: User_Macro, head: CST_Form) -> bool {
    if head.source_text != "" || (!active_typed_macro && !macro_has_typed_params(decl.params)) {
        return true
    }
    // A package-qualified reference must have passed the source rewriter.
    // Missing library helpers may not bind to macros in the caller instead.
    return !decl.package_qualified && (active_compile_helpers == nil || !active_compile_helpers.imported_macro)
}

invoke_user_macro_value :: proc(macro_decl: User_Macro, call: CST_Form, macros: []User_Macro) -> (Macro_Value, Compile_Error, bool) {
    if macro_decl.native_match { return invoke_native_match(call) }
    when EXPERIMENTAL_TYPED_MACROS {
        if len(call.items) > 0 && !typed_macro_visible(macro_decl, call.items[0]) {
            return {}, {message = "macro is private or undefined", span = call.items[0].span}, false
        }
    }
    bindings, err_bindings, ok_bindings := macro_collect_call_bindings(macro_decl, call)
    if !ok_bindings {
        return Macro_Value{}, err_bindings, false
    }
    previous_call_span := active_macro_call_span
    previous_call_span_set := active_macro_call_span_set
    active_macro_call_span = call.span
    active_macro_call_span_set = true
    value, err, ok := macro_eval_user_body(macro_decl, macros, bindings[:])
    active_macro_call_span = previous_call_span
    active_macro_call_span_set = previous_call_span_set
    if !ok {
        macro_binding_slice_delete_backing(&bindings)
        return Macro_Value{}, macro_error_with_expansion_context(macro_decl, err), false
    }
    // Binding lookup already returns an independent value for owned
    // arguments. The evaluator's result can move out of this scope.
    macro_binding_slice_delete_backing(&bindings)
    return value, Compile_Error{}, true
}

macro_collect_call_bindings :: proc(macro_decl: User_Macro, call: CST_Form) -> ([]Macro_Binding, Compile_Error, bool) {
    if call.kind != .List || len(call.items) == 0 {
        return nil, Compile_Error{message = "macro call must be a list", span = call.span}, false
    }
    args := call.items[1:]
    macro_name := display_head_name(macro_decl.name)
    if !macro_decl.params.has_rest && len(args) != len(macro_decl.params.names) {
        return nil, Compile_Error{message = fmt.tprintf("%s expects %d arguments", macro_name, len(macro_decl.params.names)), span = call.span}, false
    }
    if macro_decl.params.has_rest && len(args) < len(macro_decl.params.names) {
        return nil, Compile_Error{message = fmt.tprintf("%s expects at least %d arguments", macro_name, len(macro_decl.params.names)), span = call.span}, false
    }

    bindings: [dynamic]Macro_Binding
    for name, idx in macro_decl.params.names {
        value := macro_form_value(args[idx])
        when EXPERIMENTAL_TYPED_MACROS {
            err: Compile_Error
            valid: bool
            value, err, valid = macro_typed_argument(macro_decl.params.kinds[idx], value, args[idx].span)
            if !valid {
                partial := bindings[:]
                macro_binding_slice_delete_backing(&partial)
                err.message = fmt.tprintf("%s argument %s: %s", macro_name, name, err.message)
                return nil, err, false
            }
        }
        append(&bindings, Macro_Binding{name = name, value = value})
    }
    if macro_decl.params.has_rest {
        rest_args := args[len(macro_decl.params.names):]
        append(&bindings, Macro_Binding{name = macro_decl.params.rest_name, value = macro_forms_value(rest_args)})
    }
    return bindings[:], Compile_Error{}, true
}

macro_collect_eval_call_bindings :: proc(macro_decl: User_Macro, call: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (result: []Macro_Binding, err: Compile_Error, ok: bool) {
    if call.kind != .List || len(call.items) == 0 {
        return nil, Compile_Error{message = "macro call must be a list", span = call.span}, false
    }
    args := call.items[1:]
    macro_name := display_head_name(macro_decl.name)
    if !macro_decl.params.has_rest && len(args) != len(macro_decl.params.names) {
        return nil, Compile_Error{message = fmt.tprintf("%s expects %d arguments", macro_name, len(macro_decl.params.names)), span = call.span}, false
    }
    if macro_decl.params.has_rest && len(args) < len(macro_decl.params.names) {
        return nil, Compile_Error{message = fmt.tprintf("%s expects at least %d arguments", macro_name, len(macro_decl.params.names)), span = call.span}, false
    }

    out: [dynamic]Macro_Binding
    defer if !ok {
        partial := out[:]
        macro_binding_slice_delete_backing(&partial)
    }
    for name, idx in macro_decl.params.names {
        kind := macro_decl.params.kinds[idx]
        value, err_value, ok_value := macro_nested_argument(kind, args[idx], macros, bindings)
        if !ok_value {
            if kind != .Untyped && kind != .Raw_Form {
                if active_compile_helpers != nil && active_compile_helpers.imported_macro {
                    err_value.span = macro_generated_span(err_value.span)
                }
                err_value.message = fmt.tprintf("%s argument %s: %s", macro_name, name, err_value.message)
            }
            return nil, err_value, false
        }
        append(&out, Macro_Binding{name = name, value = value})
    }
    if macro_decl.params.has_rest {
        rest_out: [dynamic]CST_Form
        defer if !ok { delete_cst_form_slice(&rest_out) }
        for arg in args[len(macro_decl.params.names):] {
            value, err_value, ok_value := macro_eval_expr(arg, macros, bindings)
            if !ok_value {
                return nil, err_value, false
            }
            forms, err_forms, ok_forms := macro_take_forms(&value, arg.span)
            if !ok_forms {
                macro_value_delete_backing(&value)
                return nil, err_forms, false
            }
            for item in forms {
                append(&rest_out, item)
            }
            delete(forms)
            macro_value_delete_backing(&value)
        }
        append(&out, Macro_Binding{name = macro_decl.params.rest_name, value = macro_owned_forms_value(rest_out[:])})
        delete(rest_out)
    }
    return out[:], Compile_Error{}, true
}

macro_eval_user_body :: proc(
    decl: User_Macro, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    lookup := active_macro_lookup_index
    previous_core := lookup != nil && lookup.in_core_function
    if lookup != nil { lookup.in_core_function = decl.core_function }
    defer if lookup != nil { lookup.in_core_function = previous_core }
    when EXPERIMENTAL_TYPED_MACROS {
        typed := active_typed_macro || macro_has_typed_params(decl.params)
        // Track the defining package even across untyped forwarding macros.
        // Only a typed expansion enables the new operations.
        helpers := active_compile_helpers
        if typed || (helpers != nil && active_derivation == nil) {
            previous := active_typed_macro
            active_typed_macro = typed
            defer active_typed_macro = previous
            if typed {
                if issue, valid := bind_typed_macro_types(decl, bindings); !valid {
                    return {}, issue, false
                }
            }
            if helpers != nil {
                was_imported := helpers.imported_macro
                helpers.imported_macro = decl.package_qualified
                defer helpers.imported_macro = was_imported
                return macro_eval_sequence(decl.body[:], macros, bindings)
            }
            return macro_eval_sequence(decl.body[:], macros, bindings)
        }
    }
    when EXPERIMENTAL_BUILD_CALL {
        if active_derivation != nil {
            helpers := active_derivation.helpers
            previous := helpers.imported_macro
            helpers.imported_macro = decl.package_qualified
            defer helpers.imported_macro = previous
            return macro_eval_sequence(decl.body[:], macros, bindings)
        }
    }
    return macro_eval_sequence(decl.body[:], macros, bindings)
}

macro_eval_sequence :: proc(forms: []CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    if len(forms) == 0 {
        return macro_nil_value(), Compile_Error{}, true
    }
    value := macro_nil_value()
    for form in forms {
        next_value, err_next, ok_next := macro_eval_expr(form, macros, bindings)
        if !ok_next {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_next, false
        }
        macro_value_delete_backing(&value)
        value = next_value
    }
    return value, Compile_Error{}, true
}

macro_eval_list_builder :: proc(kind: CST_Form_Kind, form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    out := CST_Form{kind = kind, span = macro_generated_span(form.span)}
    for arg in form.items[1:] {
        value, err_value, ok_value := macro_eval_expr(arg, macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        forms, err_forms, ok_forms := macro_take_forms(&value, arg.span)
        if !ok_forms {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_forms, false
        }
        for item in forms {
            append(&out.items, item)
        }
        delete(forms)
        macro_value_delete_backing(&value)
    }
    return macro_owned_form_value(out), Compile_Error{}, true
}

macro_list_from_value :: proc(value: Macro_Value, span: Span) -> ([]CST_Form, Compile_Error, bool) {
    #partial switch value.kind {
    case .Forms:
        return value.forms[:], Compile_Error{}, true
    case .Form:
        if value.form.kind == .List || value.form.kind == .Vector || value.form.kind == .Brace {
            return value.form.items[:], Compile_Error{}, true
        }
        return nil, Compile_Error{message = "expected macro sequence value", span = span}, false
    case .Nil:
        return nil, Compile_Error{}, true
    case:
        return nil, Compile_Error{message = "expected macro sequence value", span = span}, false
    }
}

macro_slice_forms :: proc(forms: []CST_Form, start: int, end := -1) -> []CST_Form {
    from := start
    to := end
    if from < 0 {
        from = 0
    }
    if from > len(forms) {
        from = len(forms)
    }
    if to < 0 || to > len(forms) {
        to = len(forms)
    }
    if to < from {
        to = from
    }
    out: [dynamic]CST_Form
    for form in forms[from:to] {
        append(&out, form)
    }
    return out[:]
}

macro_slice_string :: proc(text: string, start: int, end := -1) -> string {
    from := start
    to := end
    if from < 0 {
        from = 0
    }
    if from > len(text) {
        from = len(text)
    }
    if to < 0 || to > len(text) {
        to = len(text)
    }
    if to < from {
        to = from
    }
    return strings.clone(text[from:to])
}

macro_name_value :: proc(value: Macro_Value, span: Span) -> (Macro_Value, Compile_Error, bool) {
    single, err_single, ok_single := macro_value_to_form(value, span)
    if !ok_single {
        return Macro_Value{}, err_single, false
    }
    #partial switch single.kind {
    case .Symbol:
        if len(single.text) > 1 && single.text[0] == '.' {
            return macro_owned_string_value(strings.clone(single.text[1:])), Compile_Error{}, true
        }
        if len(single.text) > 1 && single.text[len(single.text)-1] == ':' {
            return macro_owned_string_value(strings.clone(single.text[:len(single.text)-1])), Compile_Error{}, true
        }
        return macro_owned_string_value(strings.clone(single.text)), Compile_Error{}, true
    case .Keyword:
        if len(single.text) > 0 && single.text[0] == ':' {
            return macro_owned_string_value(strings.clone(single.text[1:])), Compile_Error{}, true
        }
        return macro_owned_string_value(strings.clone(single.text)), Compile_Error{}, true
    case:
        return Macro_Value{}, Compile_Error{message = "name expects one symbol or keyword", span = span}, false
    }
}

macro_is_symbol_call :: proc(form: CST_Form, name: string) -> bool {
    return form.kind == .List && len(form.items) > 0 && is_symbol(form.items[0], name)
}

macro_quasiquote_walk :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding, depth: int, names: ^Macro_Template_Marks) -> (CST_Form, Compile_Error, bool) {
    if macro_is_symbol_call(form, "unquote") {
        if len(form.items) != 2 {
            return CST_Form{}, Compile_Error{message = "unquote expects one form", span = form.span}, false
        }
        if depth == 0 {
            value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
            if !ok_value {
                return CST_Form{}, err_value, false
            }
            result, err_form, ok_form := macro_take_form(&value, form.items[1].span)
            macro_value_delete_backing(&value)
            return result, err_form, ok_form
        }
        inner, err_inner, ok_inner := macro_quasiquote_walk(form.items[1], macros, bindings, depth-1, names)
        if !ok_inner {
            return CST_Form{}, err_inner, false
        }
        out := CST_Form{kind = .List, span = macro_generated_span(form.span)}
        append(&out.items, clone_cst_form(form.items[0]))
        append(&out.items, inner)
        return out, Compile_Error{}, true
    }

    if macro_is_symbol_call(form, "splice") {
        if len(form.items) != 2 {
            return CST_Form{}, Compile_Error{message = "splice expects one form", span = form.span}, false
        }
        if depth == 0 {
            return CST_Form{}, Compile_Error{message = "splice is only valid inside quasiquoted list, vector, or brace items", span = form.span}, false
        }
        inner, err_inner, ok_inner := macro_quasiquote_walk(form.items[1], macros, bindings, depth-1, names)
        if !ok_inner {
            return CST_Form{}, err_inner, false
        }
        out := CST_Form{kind = .List, span = macro_generated_span(form.span)}
        append(&out.items, clone_cst_form(form.items[0]))
        append(&out.items, inner)
        return out, Compile_Error{}, true
    }

    #partial switch form.kind {
    case .List, .Vector, .Brace, .Set:
        if macro_is_symbol_call(form, "quasiquote") {
            if len(form.items) != 2 {
                return CST_Form{}, Compile_Error{message = "quasiquote expects one form", span = form.span}, false
            }
            inner, err_inner, ok_inner := macro_quasiquote_walk(form.items[1], macros, bindings, depth+1, names)
            if !ok_inner {
                return CST_Form{}, err_inner, false
            }
            out := CST_Form{kind = .List, span = macro_generated_span(form.span)}
            append(&out.items, clone_cst_form(form.items[0]))
            append(&out.items, inner)
            return out, Compile_Error{}, true
        }

        out := CST_Form{kind = form.kind, span = macro_generated_span(form.span)}
        // Literal data is opaque to automatic names. Keep walking to
        // preserve the usual unquote and splice behavior under quote.
        child_names := names
        when EXPERIMENTAL_HYGIENE {
            if macro_is_symbol_call(form, "quote") { child_names = nil }
        }
        binding_index := 0
        when EXPERIMENTAL_HYGIENE {
            if depth == 0 && child_names != nil {
                binding_index = macro_interpolated_binding_index(form)
                if binding_index != 0 { names.interpolated_scopes += 1 }
            }
        }
        reserve(&out.items, len(form.items))
        for item in form.items {
            if macro_is_symbol_call(item, "splice") && depth == 0 {
                if len(item.items) != 2 {
                    return CST_Form{}, Compile_Error{message = "splice expects one form", span = item.span}, false
                }
                value, err_value, ok_value := macro_eval_expr(item.items[1], macros, bindings)
                if !ok_value {
                    return CST_Form{}, err_value, false
                }
                forms, err_forms, ok_forms := macro_take_forms(&value, item.items[1].span)
                if !ok_forms {
                    macro_value_delete_backing(&value)
                    return CST_Form{}, err_forms, false
                }
                for expanded in forms {
                    append(&out.items, expanded)
                }
                delete(forms)
                macro_value_delete_backing(&value)
                continue
            }
            child, err_child, ok_child := macro_quasiquote_walk(item, macros, bindings, depth, child_names)
            if !ok_child {
                return CST_Form{}, err_child, false
            }
            append(&out.items, child)
        }
        when EXPERIMENTAL_HYGIENE {
            if binding_index != 0 {
                names.interpolated_scopes -= 1
                macro_bind_interpolated_scope(&out, binding_index, &names.local_candidates)
            }
        }
        return out, Compile_Error{}, true
    case:
        out := clone_cst_form(form)
        when EXPERIMENTAL_HYGIENE {
            if depth == 0 && names != nil && form.kind == .Symbol {
                if stem := macro_auto_stem(form.text); stem != "" {
                    names.automatic[raw_data(out.text)] = stem
                } else if names.interpolated_scopes > 0 || form.pending_template_member {
                    names.local_candidates[raw_data(out.text)] = true
                    names.pending_member = names.pending_member || form.pending_template_member
                }
            }
        }
        out.span = macro_generated_span(form.span)
        return out, Compile_Error{}, true
    }
}

macro_eval_contains_expr :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 3 {
        return Macro_Value{}, Compile_Error{message = "contains? expects collection and value", span = form.span}, false
    }
    collection, err_collection, ok_collection := macro_eval_expr(form.items[1], macros, bindings)
    if !ok_collection {
        return Macro_Value{}, err_collection, false
    }
    needle, err_needle, ok_needle := macro_eval_expr(form.items[2], macros, bindings)
    if !ok_needle {
        macro_value_delete_backing(&collection)
        return Macro_Value{}, err_needle, false
    }
    defer macro_value_delete_backing(&collection)
    defer macro_value_delete_backing(&needle)
    if collection.kind == .String {
        if needle.kind != .String {
            return Macro_Value{}, Compile_Error{message = "contains? on strings expects a string needle", span = form.items[2].span}, false
        }
        return macro_bool_value(strings.contains(collection.string_value, needle.string_value)), Compile_Error{}, true
    }
    forms, err_forms, ok_forms := macro_list_from_value(collection, form.items[1].span)
    if !ok_forms {
        return Macro_Value{}, err_forms, false
    }
    for candidate_form in forms {
        candidate, _, ok_candidate := macro_eval_expr(candidate_form, macros, bindings)
        if !ok_candidate {
            candidate = macro_form_value(candidate_form)
        }
        if macro_value_equal(candidate, needle) {
            macro_value_delete_backing(&candidate)
            return macro_bool_value(true), Compile_Error{}, true
        }
        macro_value_delete_backing(&candidate)
    }
    return macro_bool_value(false), Compile_Error{}, true
}

macro_eval_unary_sequence_call :: proc(operator, item: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    call := CST_Form{kind = .List, span = item.span}
    append(&call.items,
        clone_cst_form(operator),
        CST_Form{kind = .Symbol, text = strings.clone("__kvist_macro_sequence_item"), span = item.span},
    )
    defer delete_cst_form(&call)
    local: [dynamic]Macro_Binding
    defer delete(local)
    append(&local, ..bindings)
    append(&local, Macro_Binding{name = "__kvist_macro_sequence_item", value = macro_form_value(item)})
    return macro_eval_expr(call, macros, local[:])
}

macro_eval_binary_sequence_call :: proc(
    operator, item: CST_Form,
    accumulator: Macro_Value,
    sequence_owns_items: bool,
    macros: []User_Macro,
    bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    call := CST_Form{kind = .List, span = item.span}
    append(&call.items,
        clone_cst_form(operator),
        CST_Form{
            kind = .Symbol,
            text = strings.clone("__kvist_macro_sequence_item"),
            span = item.span,
        },
        CST_Form{
            kind = .Symbol,
            text = strings.clone("__kvist_macro_sequence_accumulator"),
            span = item.span,
        },
    )
    defer delete_cst_form(&call)
    local: [dynamic]Macro_Binding
    defer delete(local)
    append(&local, ..bindings)
    // The local array borrows both bindings. Preserve ownership flags so
    // macro_lookup_binding clones data that dies with this step or sequence.
    item_value := macro_form_value(item)
    item_value.owns_form = sequence_owns_items
    append(&local,
        Macro_Binding{name = "__kvist_macro_sequence_item", value = item_value},
        Macro_Binding{
            name = "__kvist_macro_sequence_accumulator",
            value = accumulator,
        },
    )
    return macro_eval_expr(call, macros, local[:])
}

macro_eval_reduce_right :: proc(
    form: CST_Form,
    macros: []User_Macro,
    bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 4 {
        return Macro_Value{}, Compile_Error{message = "reduce-right expects an operation, initial value, and sequence", span = form.span}, false
    }
    accumulator, err_accumulator, ok_accumulator := macro_eval_expr(form.items[2], macros, bindings)
    if !ok_accumulator {
        return Macro_Value{}, err_accumulator, false
    }
    sequence, err_sequence, ok_sequence := macro_eval_expr(form.items[3], macros, bindings)
    if !ok_sequence {
        macro_value_delete_backing(&accumulator)
        return Macro_Value{}, err_sequence, false
    }
    defer macro_value_delete_backing(&sequence)
    items, err_items, ok_items := macro_list_from_value(sequence, form.items[3].span)
    if !ok_items {
        macro_value_delete_backing(&accumulator)
        return Macro_Value{}, err_items, false
    }
    for index := len(items)-1; index >= 0; index -= 1 {
        next, err_next, ok_next := macro_eval_binary_sequence_call(
            form.items[1],
            items[index],
            accumulator,
            sequence.owns_form || sequence.owns_form_contents,
            macros,
            bindings,
        )
        if !ok_next {
            macro_value_delete_backing(&accumulator)
            return Macro_Value{}, err_next, false
        }
        macro_value_delete_backing(&accumulator)
        accumulator = next
    }
    return accumulator, Compile_Error{}, true
}

macro_eval_partition :: proc(
    form: CST_Form,
    macros: []User_Macro,
    bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 3 {
        return Macro_Value{}, Compile_Error{message = "partition expects a positive size and a sequence", span = form.span}, false
    }
    size_value, err_size, ok_size := macro_eval_expr(form.items[1], macros, bindings)
    if !ok_size {
        return Macro_Value{}, err_size, false
    }
    if size_value.kind != .Int || size_value.int_value <= 0 {
        macro_value_delete_backing(&size_value)
        return Macro_Value{}, Compile_Error{message = "partition size must be a positive integer", span = form.items[1].span}, false
    }
    size := size_value.int_value
    macro_value_delete_backing(&size_value)
    sequence, err_sequence, ok_sequence := macro_eval_expr(form.items[2], macros, bindings)
    if !ok_sequence {
        return Macro_Value{}, err_sequence, false
    }
    defer macro_value_delete_backing(&sequence)
    items, err_items, ok_items := macro_list_from_value(sequence, form.items[2].span)
    if !ok_items {
        return Macro_Value{}, err_items, false
    }
    out: [dynamic]CST_Form
    for start := 0; start < len(items); start += size {
        end := min(start+size, len(items))
        chunk := CST_Form{kind = .Vector, span = form.span}
        for item in items[start:end] {
            append(&chunk.items, clone_cst_form(item))
        }
        append(&out, chunk)
    }
    result := macro_owned_forms_value(out[:])
    delete(out)
    return result, Compile_Error{}, true
}

macro_eval_sequence_helper :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 3 {
        return Macro_Value{}, Compile_Error{message = fmt.tprintf("%s expects a unary operation and a sequence", form.items[0].text), span = form.span}, false
    }
    sequence, err_sequence, ok_sequence := macro_eval_expr(form.items[2], macros, bindings)
    if !ok_sequence {
        return Macro_Value{}, err_sequence, false
    }
    defer macro_value_delete_backing(&sequence)
    items, err_items, ok_items := macro_list_from_value(sequence, form.items[2].span)
    if !ok_items {
        return Macro_Value{}, err_items, false
    }

    switch form.items[0].text {
    case "map":
        out: [dynamic]CST_Form
        for item in items {
            value, err_value, ok_value := macro_eval_unary_sequence_call(form.items[1], item, macros, bindings)
            if !ok_value {
                delete_cst_form_slice(&out)
                return Macro_Value{}, err_value, false
            }
            forms, err_forms, ok_forms := macro_take_forms(&value, item.span)
            if !ok_forms {
                macro_value_delete_backing(&value)
                delete_cst_form_slice(&out)
                return Macro_Value{}, err_forms, false
            }
            append(&out, ..forms)
            delete(forms)
            macro_value_delete_backing(&value)
        }
        result := macro_owned_forms_value(out[:])
        delete(out)
        return result, Compile_Error{}, true
    case "filter":
        out: [dynamic]CST_Form
        for item in items {
            value, err_value, ok_value := macro_eval_unary_sequence_call(form.items[1], item, macros, bindings)
            if !ok_value {
                delete_cst_form_slice(&out)
                return Macro_Value{}, err_value, false
            }
            keep := macro_truthy(value)
            macro_value_delete_backing(&value)
            if keep {
                append(&out, clone_cst_form(item))
            }
        }
        result := macro_owned_forms_value(out[:])
        delete(out)
        return result, Compile_Error{}, true
    case "some?", "every?":
        every := form.items[0].text == "every?"
        for item in items {
            value, err_value, ok_value := macro_eval_unary_sequence_call(form.items[1], item, macros, bindings)
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            truthy := macro_truthy(value)
            macro_value_delete_backing(&value)
            if (!every && truthy) || (every && !truthy) {
                return macro_bool_value(!every), Compile_Error{}, true
            }
        }
        return macro_bool_value(every), Compile_Error{}, true
    }
    return Macro_Value{}, Compile_Error{message = "unknown macro sequence helper", span = form.span}, false
}

macro_eval_expr :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    active_macro_expr_depth += 1
    defer active_macro_expr_depth -= 1
    if active_macro_expr_depth > MACRO_EVAL_SAFE_NESTING_LIMIT {
        return Macro_Value{}, Compile_Error{
            message = "macro evaluation exceeded the safe nesting limit; use reduce-right or another iterative sequence helper instead of deep recursion",
            span = form.span,
        }, false
    }
    #partial switch form.kind {
    case .Nil:
        return macro_nil_value(), Compile_Error{}, true
    case .Bool:
        return macro_bool_value(form.text == "true"), Compile_Error{}, true
    case .Number:
        if EXPERIMENTAL_TYPED_MACROS && active_typed_macro {
            return evaluate_compile_time_expression(active_compile_helpers, form, .Int)
        }
        value: int
        parsed, ok_parsed := strconv.parse_int(form.text)
        if ok_parsed {
            value = parsed
            return macro_int_value(value), Compile_Error{}, true
        }
        float_value, ok_float := strconv.parse_f64(form.text)
        if !ok_float {
            return Macro_Value{}, Compile_Error{message = "macro evaluator could not parse numeric literal", span = form.span}, false
        }
        return macro_float_value(float_value), Compile_Error{}, true
    case .String:
        return macro_owned_string_value(unquote_string(form.text)), Compile_Error{}, true
    case .Regex:
        return macro_owned_string_value(unquote_regex_literal(form.text)), Compile_Error{}, true
    case .Keyword:
        return macro_form_value(form), Compile_Error{}, true
    case .Symbol:
        if value, ok_lookup := macro_lookup_binding(bindings, form.text); ok_lookup {
            return value, Compile_Error{}, true
        }
        if form.text == "nil" {
            return macro_nil_value(), Compile_Error{}, true
        }
        if form.text == "true" {
            return macro_bool_value(true), Compile_Error{}, true
        }
        if form.text == "false" {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return Macro_Value{}, Compile_Error{message = fmt.tprintf("unknown macro symbol: %s", form.text), span = form.span}, false
    case .Vector:
        return macro_form_value(form), Compile_Error{}, true
    case .Brace:
        return macro_form_value(form), Compile_Error{}, true
    case .Set:
        return macro_form_value(form), Compile_Error{}, true
    case .List:
        if len(form.items) == 0 {
            return macro_form_value(form), Compile_Error{}, true
        }
        head := form.items[0]
        if head.kind == .Symbol {
            if planning_native_match() {
                switch head.text {
                case "type.constructor", "type.member-type", "type.record?", "type.fields", "type.variants", "type.payloads":
                    return native_match_inspect(form, macros, bindings)
                case "error-at":
                    return native_match_error(form, macros, bindings)
                }
            }
            when EXHAUSTIVE_CASE {
                if head.text == "kvist-intrinsic-enum-case?" {
                    return macro_enum_case_candidate(form, macros, bindings)
                }
            }
            when EXPERIMENTAL_DERIVATION {
                if head.text == "build-call" && (EXPERIMENTAL_BUILD_CALL || active_derivation != nil) {
                    when EXPERIMENTAL_BUILD_CALL {
                        return macro_build_call(form, macros, bindings)
                    } else {
                        return {}, {message = "build-call requires -define:KVIST_EXPERIMENTAL_BUILD_CALL=true", span = macro_generated_span(form.span)}, false
                    }
                }
                if head.text == "struct-fields" || head.text == "enum-variants" {
                    return macro_declaration_members(form, macros, bindings)
                }
            }
            when EXPERIMENTAL_TYPED_MACROS {
                if active_typed_macro && (head.text == "struct-fields" || head.text == "enum-variants" ||
                                          head.text == "type.fields" || head.text == "type.variants") {
                    return macro_declaration_members(form, macros, bindings)
                }
            }
            if EXPERIMENTAL_EXTENSIONS || (active_macro_lookup_index != nil && active_macro_lookup_index.in_core_function) {
                if head.text == "kvist-intrinsic-transform-head" {
                    return macro_transform_head(form)
                }
                if head.text == "kvist-intrinsic-declared-proc?" {
                    return macro_declared_proc(form, macros, bindings)
                }
                if head.text == "kvist-intrinsic-unary-signature" {
                    return macro_function_signature(form, macros, bindings)
                }
            }
            when EXPERIMENTAL_EXTENSIONS {
                if head.text == "kvist-intrinsic-unary-collection-result" {
                    return macro_unary_collection_result(form, macros, bindings)
                }
                if head.text == "kvist-intrinsic-scalar-signature" {
                    return macro_function_signature(form, macros, bindings, scalar = true)
                }
                if head.text == "kvist-intrinsic-scalar-literal-type" {
                    return macro_scalar_literal_type(form, macros, bindings)
                }
                if head.text == "iterator-signature" {
                    return macro_iterator_signature(form, macros, bindings)
                }
            }
            if EXPERIMENTAL_TYPED_MACROS && active_typed_macro {
                switch head.text {
                case "+", "-", "*", "/", "%":
                    return typed_macro_arithmetic(form, macros, bindings)
                }
            }
            // Keep recursive evaluator frames small even in unoptimized
            // builds: builtin locals belong to their operation handlers.
            switch head.text {
            case "quote", "quasiquote", "do", "not", "and", "or", "if", "cond", "let":
                return macro_eval_control_builtin(form, macros, bindings)
            case "list", "vector", "brace", "concat", "forms":
                return macro_eval_construct_builtin(form, macros, bindings)
            case "first", "rest", "nth", "count", "slice", "form?", "vector?", "brace?", "list?", "symbol?", "keyword?", "string?", "number?":
                return macro_eval_access_builtin(form, macros, bindings)
            case "str", "read-file", "symbol", "gensym", "keyword", "name", "source", "macro-doc", "text", "error":
                return macro_eval_text_builtin(form, macros, bindings)
            case "+", "-", "=", "<", "<=", ">", ">=", "contains?", "map", "filter", "some?", "every?", "reduce-right", "partition":
                return macro_eval_operators_builtin(form, macros, bindings)
            }
            if value, ok_binding := macro_lookup_binding(bindings, head.text); ok_binding {
                defer macro_value_delete_backing(&value)
                if value.kind == .Form && value.form.kind == .Symbol && value.form.text != head.text {
                    resolved := clone_cst_form(form)
                    delete_cst_form(&resolved.items[0])
                    resolved.items[0] = clone_cst_form(value.form)
                    result, err_result, ok_result := macro_eval_expr(resolved, macros, bindings)
                    delete_cst_form(&resolved)
                    return result, err_result, ok_result
                }
            }
        }
        if head.kind == .Symbol {
            if user_macro, ok_user := find_user_macro(macros, head.text); ok_user {
                when EXPERIMENTAL_TYPED_MACROS {
                    if !typed_macro_visible(user_macro, head) {
                        return {}, {message = "macro is private or undefined", span = macro_generated_span(head.span)}, false
                    }
                }
                local_bindings, err_bindings, ok_bindings := macro_collect_eval_call_bindings(user_macro, form, macros, bindings)
                if !ok_bindings {
                    return Macro_Value{}, err_bindings, false
                }
                value, err, ok := macro_eval_user_body(user_macro, macros, local_bindings[:])
                if !ok {
                    macro_binding_slice_delete_backing(&local_bindings)
                    return Macro_Value{}, macro_error_with_expansion_context(user_macro, err), false
                }
                macro_binding_slice_delete_backing(&local_bindings)
                return value, Compile_Error{}, true
            }
        }
        if EXPERIMENTAL_TYPED_MACROS && active_typed_macro && head.kind == .Symbol {
            // Macro builtins and macros above retain their lookup priority.
            // Only a statically identified procedure may be called directly.
            for binding in bindings {
                if binding.name == head.text {
                    return {}, {message = "cannot call a macro value as an ordinary procedure", span = macro_generated_span(head.span)}, false
                }
            }
            if active_compile_helpers != nil {
                return macro_call_helper(active_compile_helpers, form, macros, bindings)
            }
            return {}, {message = "no ordinary procedure is visible during this expansion", span = macro_generated_span(head.span)}, false
        }
        return macro_form_value(form), Compile_Error{}, true
    }
    return Macro_Value{}, Compile_Error{message = "unsupported macro form", span = form.span}, false
}
