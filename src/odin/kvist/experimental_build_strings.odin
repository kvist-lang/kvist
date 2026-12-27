package kvist

import "core:strings"

// Only the expanded length and slice forms and explicitly resolved Odin
// imports have intrinsic semantics. Kvist wrappers remain ordinary calls.
Build_String_Op :: enum {
    None, Length, Slice, Prefix, Suffix, Contains, Index, Last_Index,
}

build_string_op :: proc(helpers: ^Build_Helpers, form: CST_Form) -> Build_String_Op {
    name := decl_head_name(form)
    switch name {
    case "odin-call":
        if len(form.items) == 3 && form.items[1].kind == .String && form.items[1].text == `"len"` {
            return .Length
        }
        return .None
    case "odin-slice":
        if len(form.items) >= 2 && len(form.items) <= 4 { return .Slice }
        return .None
    }
    if len(form.items) != 3 || form.items[0].local_call { return .None }
    dot := strings.index_byte(name, '.')
    if dot <= 0 { return .None }
    alias := map_source_name(name[:dot])
    defer delete(alias)
    if !helpers.string_imports[alias] { return .None }
    switch name[dot+1:] {
    case "has_prefix": return .Prefix
    case "has_suffix": return .Suffix
    case "contains":   return .Contains
    case "index":      return .Index
    case "last_index": return .Last_Index
    }
    return .None
}

analyze_build_string :: proc(
    analyzer: ^Repl_Semantic_Analyzer, form: CST_Form, op: Build_String_Op,
) -> (int, bool) {
    args := form.items[1:]
    result: Semantic_Value_Kind
    switch op {
    case .None: return 0, false
    case .Length:
        args = args[1:] // skip the literal "len" selector
        result = .Int
    case .Slice:
        result = .String
    case .Prefix, .Suffix, .Contains, .Index, .Last_Index:
        name := form.items[0].text
        alias := map_source_name(name[:strings.index_byte(name, '.')])
        defer delete(alias)
        for local in analyzer.locals {
            if local.name == alias { return 0, false }
        }
        result = .Int if op == .Index || op == .Last_Index else .Bool
    }
    children: [3]int
    for arg, i in args {
        kind := Semantic_Value_Kind.Int if op == .Slice && i > 0 else Semantic_Value_Kind.String
        child, valid := semantic_analyze_expr(analyzer, arg, kind)
        if !valid || analyzer.ir.expressions[child].value.kind != kind { return 0, false }
        children[i] = child
    }
    return semantic_append_expr(analyzer, Semantic_Expr{
        kind = .Build_String, value = {kind = result}, operand = int(op), span = form.span,
    }, children[:len(args)]), true
}

// A view never escapes the plan. macro_build_call copies a final string
// before releasing either the macro arguments or the helper snapshot.
evaluate_build_string :: proc(
    op: Build_String_Op, values: []Build_Value, children: []int,
) -> (Build_Value, bool) {
    s := values[children[0]].text
    if op == .Length { return {number = len(s)}, true }
    if op == .Slice {
        start := values[children[1]].number if len(children) >= 2 else 0
        end := values[children[2]].number if len(children) >= 3 else len(s)
        if start < 0 || end < start || end > len(s) { return {}, false }
        return {text = s[start:end]}, true
    }
    needle := values[children[1]].text
    #partial switch op {
    case .Prefix:     return {flag = strings.has_prefix(s, needle)}, true
    case .Suffix:     return {flag = strings.has_suffix(s, needle)}, true
    case .Contains:   return {flag = strings.contains(s, needle)}, true
    case .Index:      return {number = strings.index(s, needle)}, true
    case .Last_Index: return {number = strings.last_index(s, needle)}, true
    }
    return {}, false
}
