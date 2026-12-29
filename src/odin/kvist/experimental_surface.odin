package kvist

import "core:fmt"
import "core:strings"

// The loader must see both the protocol and its methods before it resolves
// imports and :refer. Lower to the existing declarations at that boundary,
// retaining the source spans and the original signature forms.
normalize_protocol_forms :: proc(forms: ^[dynamic]CST_Top_Form) -> (Compile_Error, bool) {
    extra := 0
    for top in forms^ {
        if decl_head_name(top.form) != "defprotocol" { continue }
        items := top.form.items[:]
        if len(items) < 3 || items[1].kind != .Symbol {
            return extension_error(top, "defprotocol expects a name and at least one method signature"), false
        }
        for method, i in items[2:] {
            parts := method.items[:]
            if method.kind != .List || (len(parts) != 4 && len(parts) != 5) ||
               parts[0].kind != .Symbol || parts[1].kind != .Vector || !is_symbol(parts[2], "->") ||
               (len(parts) == 5 && !form_is_overload_rhs(parts[4])) {
                err := extension_error(top, "defprotocol expects (method [parameters] -> result) with an optional overload")
                err.span = method.span
                return err, false
            }
            name := parts[0].text
            duplicate := name == items[1].text
            for earlier in items[2:2+i] {
                if earlier.items[0].text == name { duplicate = true }
            }
            if duplicate {
                err := extension_error(top, fmt.tprintf("duplicate name %s in defprotocol %s", name, items[1].text))
                err.span = parts[0].span
                return err, false
            }
        }
        extra += len(items)-2
    }
    if extra == 0 { return {}, true }

    out := make([dynamic]CST_Top_Form, 0, len(forms^)+extra)
    for top in forms^ {
        if decl_head_name(top.form) != "defprotocol" {
            append(&out, top)
            continue
        }
        items := top.form.items
        protocol := directive_list_form("experimental-protocol", top.form.span)
        append(&protocol.items, CST_Form{kind = .Keyword, text = ":explicit", span = items[1].span})
        for method in items[2:] {
            name := method.items[0]
            operation := directive_list_form("experimental-operation", method.span, method.items[1:])
            member := top
            // For a single-method protocol the declaration documents
            // both the protocol and its one callable operation.
            member.doc_lines = nil
            if len(items) == 3 { member.doc_lines = clone_string_slice(top.doc_lines[:]) }
            member.form = directive_list_form("def", method.span, []CST_Form{name, operation})
            append(&out, member)
            append(&protocol.items, name)
            delete(method.items)
        }
        group := top
        group.form = directive_list_form("def", top.form.span, []CST_Form{items[1], protocol})
        append(&out, group)
        delete(items)
    }
    delete(forms^)
    forms^ = out
    return {}, true
}

// normalize_protocol_forms gives generated def heads the entire source
// span. A handwritten def around the internal forms has its own head token.
source_protocol_kind :: proc(form: CST_Form) -> string {
    if len(form.items) == 3 && is_symbol(form.items[0], "def") && form.items[0].span == form.span {
        switch decl_head_name(form.items[2]) {
        case "experimental-operation": return "method"
        case "experimental-protocol":  return "protocol"
        }
    }
    return ""
}

// Expose just the input and yield types of an existing unary iterator.
// The expansion-scoped forms already have canonical package names. Looking
// up the declaration here also permits forward references without retaining
// state between builds or REPL generations.
macro_iterator_signature :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "iterator-signature expects a named defiter", span = form.span}
    if len(form.items) != 2 || active_macro_lookup_index == nil { return {}, err, false }
    arg, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&arg)
    if arg.kind != .Form || arg.form.kind != .Symbol { return {}, err, false }
    err.span = arg.form.span
    for top in active_macro_lookup_index.declarations {
        head := decl_head_name(top.form)
        if head != "defiter" && head != "defiter-" { continue }
        if len(top.form.items) < 2 || !is_symbol(top.form.items[1], arg.form.text) { continue }
        source, _, parsed := parse_source_decl(top.form)
        if !parsed || len(source.params) != 1 || source.params[0].has_default {
            err.message = "iterator-signature requires a defiter with one required parameter"
            return {}, err, false
        }
        result := CST_Form{kind = .Vector, span = arg.form.span}
        for ty in ([]string{source.params[0].ty, source.item_ty}) {
            append(&result.items, CST_Form{kind = .Symbol, text = strings.clone(ty), span = arg.form.span})
        }
        return macro_owned_form_value(result), {}, true
    }
    return {}, err, false
}
