package kvist

import "core:os"
import "core:strings"

// The first constructor chooses the declaration. Data's list patterns
// (kind and as), a wildcard-only match and local functions keep their
// ordinary paths. Inspect only the head, never expand a pattern as a call.
constructor_match :: proc(form: CST_Form) -> bool {
    if form.kind != .List || len(form.items) < 3 || !is_symbol(form.items[0], "match") ||
       form.items[0].local_call || form.items[0].resolved_transform_head { return false }
    p := form.items[2]
    return p.kind == .List && len(p.items) >= 2 && p.items[0].kind == .Symbol &&
           p.items[1].kind == .Keyword && !is_symbol(p.items[0], "kind") && !is_symbol(p.items[0], "as")
}

find_form_macro :: proc(macros: []User_Macro, form: CST_Form) -> (User_Macro, bool) {
    if constructor_match(form) { return {native_match = true}, true }
    return find_call_macro(macros, form.items[0])
}

planning_native_match :: proc() -> bool {
    return active_compile_scope != nil && active_compile_scope.planning_match
}

// Keep the planner with the compiler that implements its inspection
// primitives. Load it lazily into a private macro table. Neither side
// can call or shadow helpers belonging to the other side.
invoke_native_match :: proc(call: CST_Form) -> (Macro_Value, Compile_Error, bool) {
    scope := active_compile_scope
    if scope == nil {
        return {}, {message = "constructor matching needs a visible union declaration", span = call.span}, false
    }
    if len(scope.pattern_macros) == 0 {
        source :: #load("../../kvist/core/internal/native_match.kvist", string)
        forms, err, parsed := read_top_forms(source)
        if !parsed { return {}, err, false }
        defer delete_borrowed_cst_top_form_slice(&forms)
        for top in forms {
            if !is_defmacro_form(top.form) { continue }
            decl, issue, valid := parse_user_macro_decl(top)
            if !valid { return {}, issue, false }
            append(&scope.pattern_macros, decl)
        }
    }
    entry, found := find_user_macro(scope.pattern_macros[:], "native-constructor-match")
    if !found { return {}, {message = "missing constructor pattern planner", span = call.span}, false }
    scope.planning_match = true
    defer scope.planning_match = false
    return invoke_user_macro_value(entry, call, scope.pattern_macros[:])
}

// When compiling an imported package, its own functions can still
// inspect private declarations in that package. A caller in another
// directory cannot, even through a public alias.
native_match_visible :: proc(top: CST_Top_Form) -> bool {
    if top.form.items[1].source_text == "" || !is_private_decl_head(decl_head_name(top.form)) { return true }
    here, _ := os.split_path(active_compile_scope.package_path)
    there, _ := os.split_path(top.source_path)
    return here != "" && here == there
}

// Keep the complete type for the switch. Strip pointer layers only on
// the borrowed syntax used to look up the declaration.
native_match_pointee :: proc(ref: CST_Form) -> (base: CST_Form, indirect: bool) {
    base = ref
    for base.kind == .List && len(base.items) == 2 && is_symbol(base.items[0], "ptr") {
        base = base.items[1]
        indirect = true
    }
    if base.kind == .Symbol && strings.has_prefix(base.text, "^") {
        base.text = strings.trim_left(base.text, "^")
        indirect = true
    }
    return
}

// Scalar spellings such as char and float and slices of builtin values
// need no declaration. Never use normalized Odin text to find a named type.
native_match_builtin_target :: proc(base: CST_Form) -> bool {
    ty, _, parsed := parse_type_text(base)
    if !parsed { return false }
    return ty == "Data" || type_text_is_builtin_odin_scalar(strings.trim_prefix(ty, "[]"))
}

native_match_inspect :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    arg, issue, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, issue, false }
    defer macro_value_delete_backing(&arg)
    value := arg.form
    op := form.items[0].text
    if op == "type.constructor" {
        id, found := typed_macro_resolve_type(value)
        if !found {
            return {}, {message = "constructor matching needs a visible union declaration", span = value.span}, false
        }
        union_type, declared := typed_macro_declaration(id)
        if !declared || (decl_head_name(union_type.form) != "defunion" && decl_head_name(union_type.form) != "defunion-") {
            return {}, {message = "constructor matching expects a defunion declaration", span = value.span}, false
        }
        value.typed_declaration = id
        return macro_owned_form_value(clone_cst_form(value)), {}, true
    }
    owner, declared := typed_macro_origin(value)
    if op == "type.member-type" {
        if !declared || value.member_origin != .Field || len(value.items) < 2 {
            return {}, {message = "expected a declared field or payload", span = macro_generated_span(form.span)}, false
        }
        child := value.items[1]
        if len(value.items) == 2 {
            if id, visible := typed_macro_resolve_type(child, member = true); visible {
                if id == 0 {
                    // type-case needs one symbol, including for (ptr T).
                    ty, issue, parsed := parse_type_text(child)
                    if !parsed { return {}, issue, false }
                    return macro_owned_form_value(runtime_macro_symbol(ty, child.span)), {}, true
                }
                child.member_origin = .None
                child.typed_declaration = id
                return macro_owned_form_value(clone_cst_form(child)), {}, true
            }
        }
        // Slices of builtin values can be bound without inspecting any
        // type declaration. They cannot be used as record constructors.
        if ty, _, _, parsed := parse_type_text_from_forms(value.items[:], 1); parsed &&
           strings.has_prefix(ty, "[]") && type_text_is_builtin_odin_scalar(ty[2:]) {
            return macro_owned_form_value(runtime_macro_symbol(ty, child.span)), {}, true
        }
        return {}, {message = "member type is private or unavailable", span = macro_generated_span(form.span),
                    note = compile_note("member declared here", owner, value.span)}, false
    }
    head := decl_head_name(owner.form)
    if op == "type.record?" { return macro_bool_value(head == "defstruct" || head == "defstruct-"), {}, true }
    if op == "type.variants" && head != "defenum" && head != "defenum-" {
        return macro_forms_value(nil), {}, true
    }
    return macro_inspect_members(op, value, owner)
}

// Only the private planner uses this form. Reuse the normal diagnostic
// machinery to attach a secondary note to the declaration.
native_match_error :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    at, failure, ok := macro_eval_expr(form.items[1], macros, bindings)
    if !ok { return {}, failure, false }
    defer macro_value_delete_backing(&at)
    call := CST_Form{kind = .List, span = form.span}
    defer delete(call.items)
    append(&call.items, CST_Form{kind = .Symbol, text = "error", span = form.items[0].span})
    append(&call.items, ..form.items[2:])
    value, issue, accepted := macro_eval_text_builtin(call, macros, bindings)
    if at.kind == .Form { issue.span = at.form.span }
    return value, issue, accepted
}
