package kvist

import "core:fmt"
import "core:os"
import "core:strings"

// Preserve the caller's spelling in diagnostics, including :refer imports.
function_operand_name :: proc(form: CST_Form) -> string {
    if form.source_text != "" { return form.source_text }
    return display_head_name(form.text)
}

core_function_file :: proc(path: string) -> bool {
    _, file := os.split_path(path)
    return file == "functions.kvist"
}

explicit_core_function :: proc(name: string) -> bool {
    return name == "comp" || name == "complement" || name == "every-pred" || name == "some-fn"
}

installed_core_function :: proc(top: CST_Top_Form) -> bool {
    if !core_function_file(top.source_path) { return false }
    core := installed_source_directory(top.source_path, "kvist:core")
    defer delete(core)
    dir, _, found := source_package_dir(top.source_path)
    defer delete(dir)
    return found && core != "" && dir == core
}

has_function_macros :: proc(macros: []User_Macro) -> bool {
    when EXPERIMENTAL_EXTENSIONS { return true }
    for m in macros { if m.core_function { return true } }
    return false
}

// An unannotated def can become a named procedure after expansion.
function_initializer_span :: proc(form: CST_Form) -> Span {
    head := decl_head_name(form)
    if head != "def" && head != "def-" { return {} }
    n := len(form.items)
    if n != 3 && !(n == 4 && form.items[2].kind == .String) { return {} }
    if strings.has_suffix(form.items[1].text, ":") { return {} }
    return form.items[n-1].span
}

// Earlier expansions include composed functions. Original declarations also
// allow forward references to defn. Never run a macro to discover its type.
unary_function_declaration :: proc(index: ^Macro_Lookup_Index, name: string) -> (CST_Top_Form, bool) {
    for forms in ([][]CST_Top_Form{index.expanded, index.declarations}) {
        for top in forms {
            if len(top.form.items) < 2 || !is_symbol(top.form.items[1], name) { continue }
            switch decl_head_name(top.form) {
            case "defn", "defn-", "def", "def-": return top, true
            }
        }
    }
    return {}, false
}

// An optional query lets a library defer to the existing transform
// grammar. A declaration alone never authorizes a local signature lookup.
macro_declared_proc :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    if len(form.items) != 2 {
        return {}, {message = "expected one function name", span = form.span}, false
    }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if active_macro_lookup_index == nil || arg.kind != .Form || arg.form.kind != .Symbol || arg.form.local_call {
        return macro_bool_value(false), {}, true
    }
    top, known := unary_function_declaration(active_macro_lookup_index, arg.form.text)
    if !known { return macro_bool_value(false), {}, true }
    head := decl_head_name(top.form)
    items := top.form.items[:]
    literal := function_initializer_span(top.form) != {} && decl_head_name(items[len(items)-1]) == "fn"
    return macro_bool_value(head == "defn" || head == "defn-" || literal), {}, true
}

// Only the outer initializer may ask for declaration signatures. The
// expansion records which local fn values need static procedure identity.
function_signature_initializer_allowed :: proc() -> bool {
    index := active_macro_lookup_index
    if index == nil || !active_macro_call_span_set { return false }
    if index.local_initializer != {} && index.local_initializer == active_macro_call_span {
        index.used_signature = true
        return true
    }
    return index.initializer != {} && active_macro_call_span == index.initializer
}

// Both library queries return [parameter types ..., result type]. The
// scalar mode permits multiple parameters and excludes any result that
// could transfer storage between a projection and its caller.
macro_function_signature :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding, scalar := false) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "expected a named unary function with an explicit concrete result", span = form.span}
    if scalar { err.message = "expected a named function with explicit parameters and a single scalar result" }
    if len(form.items) != 2 || active_macro_lookup_index == nil { return {}, err, false }
    if !function_signature_initializer_allowed() {
        return {}, {message = "function composition requires a top-level def initializer or simple let binding", span = active_macro_call_span}, false
    }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if arg.kind != .Form { return {}, err, false }
    err.span = arg.form.span
    if active_macro_lookup_index.in_core_function && arg.form.kind == .Symbol {
        err.message = fmt.tprintf("expected a named unary function with an explicit concrete result, got %s", function_operand_name(arg.form))
    }
    if arg.form.kind != .Symbol || arg.form.local_call { return {}, err, false }
    top, found := unary_function_declaration(active_macro_lookup_index, arg.form.text)
    if !found { return {}, err, false }
    decl, issue, parsed := parse_decl(top)
    if !parsed { return {}, issue, false }
    fn := &decl.proc_decl
    if decl.kind != .Proc || !callback_signature_available(fn) || strings.contains(fn.returns.single_ty, "$") {
        return {}, err, false
    }
    if scalar {
        if !type_text_is_plain_value_scalar(fn.returns.single_ty) { return {}, err, false }
    } else if len(fn.params) != 1 { return {}, err, false }
    for param in fn.params {
        if strings.contains(param.ty, "$") { return {}, err, false }
    }
    if active_macro_lookup_index.in_core_function &&
       (!type_text_is_plain_value_scalar(fn.params[0].ty) || !type_text_is_plain_value_scalar(fn.returns.single_ty)) {
        err.message = fmt.tprintf("composition requires a scalar input and result, got %s with %s -> %s",
                                  function_operand_name(arg.form), fn.params[0].ty, fn.returns.single_ty)
        return {}, err, false
    }
    result := CST_Form{kind = .Vector, span = arg.form.span}
    for param in fn.params {
        append(&result.items, CST_Form{kind = .Symbol, text = strings.clone(param.ty), span = arg.form.span})
    }
    append(&result.items, CST_Form{kind = .Symbol, text = strings.clone(fn.returns.single_ty), span = arg.form.span})
    return macro_owned_form_value(result), {}, true
}

// Resolve only the head. Operands are still expanded, bound and type
// checked where the library macro was called.
macro_transform_head :: proc(form: CST_Form) -> (Macro_Value, Compile_Error, bool) {
    issue := Compile_Error{message = "expected a built-in transform name", span = macro_generated_span(form.span)}
    if len(form.items) != 2 || form.items[1].kind != .String { return {}, issue, false }
    name := unquote_string(form.items[1].text)
    if kind, step := transform_step_kind(name); name != "comp" && (!step || kind == .Library) {
        return {}, issue, false
    }
    return macro_owned_form_value({kind = .Symbol, text = strings.clone(name), span = issue.span, resolved_transform_head = true}), {}, true
}

// Use the binding parser's boundaries. A type, tuple, cleanup marker or
// result pattern must never turn a neighbouring expression into a rule.
macroexpand_rule_bindings :: proc(vector: CST_Form, macros: []User_Macro) -> (CST_Form, Compile_Error, bool) {
    ends: [dynamic]int
    defer delete(ends)
    bindings, _, valid := parse_let_bindings(vector, &ends)
    defer delete(bindings)
    if !valid { return macroexpand_cst_form_with_macros(vector, macros) }
    index := active_macro_lookup_index
    previous, used, captured := index.local_initializer, index.used_signature, index.used_capture
    defer { index.local_initializer, index.used_signature, index.used_capture = previous, used, captured }
    expanded := macroexpand_container(vector)
    start := 0
    for binding, i in bindings {
        end := ends[i]
        for j := start; j < end; j += 1 {
            item := vector.items[j]
            index.local_initializer, index.used_signature, index.used_capture = {}, false, false
            if j == start+1 && end-start == 2 && binding.target.kind == .Symbol &&
               !binding.is_typed && item.kind == .List {
                index.local_initializer = item.span
            }
            child, issue, ok := macroexpand_cst_form_with_macros(item, macros)
            if !ok { delete_cst_form(&expanded); return {}, issue, false }
            // A runtime binding evaluates the captured expressions before
            // constructing the function. Mark only the complete initializer.
            if index.used_capture {
                child.local_rule = decl_head_name(child) == "let" && len(child.items) == 3 &&
                                   child.items[1].kind == .Vector && decl_head_name(child.items[2]) == "fn"
            } else {
                child.local_rule = index.used_signature && decl_head_name(child) == "fn"
            }
            append(&expanded.items, child)
        }
        start = end
    }
    return expanded, {}, true
}

// An untyped literal has a value at construction with no evaluation or
// lifetime to move into the generated callback. Preserve the source form.
macro_scalar_literal_type :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "expected a numeric or boolean literal. Bind a computed value once and capture it in a typed fn", span = macro_generated_span(form.span)}
    if len(form.items) != 2 { return {}, err, false }
    if !function_signature_initializer_allowed() {
        return {}, {message = "function generation requires a top-level def initializer or simple let binding", span = active_macro_call_span}, false
    }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if arg.kind != .Form { return {}, err, false }
    err.span = arg.form.span
    ty := ""
    #partial switch arg.form.kind {
    case .Bool: ty = "bool"
    case .Number: ty = number_literal_type(arg.form.text)
    case .List, .Symbol:
        // No scalar type is known at expansion time. Only a lexical
        // initializer can introduce a temporary for a runtime value.
        index := active_macro_lookup_index
        if index.local_initializer == {} || index.local_initializer != active_macro_call_span {
            return {}, err, false
        }
        index.used_capture = true
        return macro_nil_value(), {}, true
    case: return {}, err, false
    }
    return macro_owned_form_value({kind = .Symbol, text = strings.clone(ty), span = arg.form.span}), {}, true
}
