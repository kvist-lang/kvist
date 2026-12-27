package kvist

import "core:os"
import "core:strings"

// Before expansion, recognize core string operations only in
// unshadowed scopes. Kvist wrappers remain ordinary calls.
Build_String_Op :: enum {
    None, Length, Empty, Slice, Prefix, Suffix, Contains, Index, Last_Index,
    Equal_Fold, Trim_Space, Trim_Left_Space, Trim_Right_Space, Lower, Upper,
}

core_string_operation :: proc(name: string) -> Build_String_Op {
    switch name {
    case "count":  return .Length
    case "empty?": return .Empty
    case "slice":  return .Slice
    }
    return .None
}

// A qualified name is compiler-generated. The declaration must also come
// from the installed core package, regardless of the chosen import alias.
imported_core_string_operation :: proc(top: CST_Top_Form) -> Build_String_Op {
    when EXPERIMENTAL_TYPED_MACROS {
        op := core_string_operation(top.form.items[1].source_text)
        if op == .None || top.source_path == "" { return .None }
        core := installed_source_directory(top.source_path, "kvist:core")
        defer delete(core)
        path, err := os.get_absolute_path(top.source_path, context.allocator)
        if err != nil { return .None }
        defer delete(path)
        dir, _ := os.split_path(path)
        if core != "" && strings.trim_right(dir, "/\\") == core { return op }
    }
    return .None
}

record_core_string_op :: proc(helpers: ^Build_Helpers, m: User_Macro) {
    if m.core_string_op != .None {
        helpers.core_ops[m.name] = m.core_string_op
    } else if m.name in helpers.core_ops {
        delete_key(&helpers.core_ops, m.name)
    }
}

build_string_op :: proc(helpers: ^Build_Helpers, form: CST_Form) -> Build_String_Op {
    name := decl_head_name(form)
    if op, known := helpers.core_ops[name]; known {
        head := form.items[0]
        if head.local_call || name in helpers.procedures { return .None }
        if head.source_text == "" && strings.contains(name, "__") { return .None }
        if len(form.items) == 2 || (op == .Slice && len(form.items) >= 3 && len(form.items) <= 4) { return op }
        return .None
    }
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
    if (len(form.items) != 2 && len(form.items) != 3) || form.items[0].local_call { return .None }
    dot := strings.index_byte(name, '.')
    if dot <= 0 { return .None }
    alias := map_source_name(name[:dot])
    defer delete(alias)
    if !helpers.string_imports[alias] { return .None }
    if len(form.items) == 2 {
        switch name[dot+1:] {
        case "trim_space":       return .Trim_Space
        case "trim_left_space":  return .Trim_Left_Space
        case "trim_right_space": return .Trim_Right_Space
        case "to_lower":         return .Lower
        case "to_upper":         return .Upper
        }
        return .None
    }
    switch name[dot+1:] {
    case "equal_fold": return .Equal_Fold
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
    if op == .Length || op == .Empty || op == .Slice {
        for local in analyzer.locals {
            if local.name == form.items[0].text { return 0, false }
        }
    }
    result: Semantic_Value_Kind
    switch op {
    case .None: return 0, false
    case .Length:
        if len(args) == 2 { args = args[1:] } // skip the literal "len" selector
        result = .Int
    case .Empty:
        result = .Bool
    case .Slice:
        result = .String
    case .Prefix, .Suffix, .Contains, .Index, .Last_Index, .Equal_Fold,
         .Trim_Space, .Trim_Left_Space, .Trim_Right_Space, .Lower, .Upper:
        name := form.items[0].text
        alias := map_source_name(name[:strings.index_byte(name, '.')])
        defer delete(alias)
        for local in analyzer.locals {
            if local.name == alias { return 0, false }
        }
        #partial switch op {
        case .Index, .Last_Index: result = .Int
        case .Trim_Space, .Trim_Left_Space, .Trim_Right_Space, .Lower, .Upper: result = .String
        case: result = .Bool
        }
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

// Borrowed views can outlive a nested call and its reused scratch slots.
// Keep the backing buffers until macro_build_call copies the final result.
BUILD_MAX_CASE_BYTES :: 1 << 20

Build_String_Storage :: struct {
    buffers: [dynamic]string,
    bytes: int,
}

build_string_storage_delete :: proc(storage: ^Build_String_Storage) {
    delete_string_slice(&storage.buffers)
    storage.bytes = 0
}

build_convert_case :: proc(
    storage: ^Build_String_Storage, op: Build_String_Op, s: string,
) -> (Build_Value, string) {
    if len(s) == 0 { return {}, "" }
    limit :: "case conversion exceeds the 1 MiB string budget"
    remaining := BUILD_MAX_CASE_BYTES - storage.bytes
    if len(s) > remaining { return {}, limit }
    convert := strings.to_lower
    if op == .Upper { convert = strings.to_upper }
    output, err := convert(s)
    if err != nil { return {}, "string conversion failed" }
    // Unicode conversion can grow the UTF-8 representation. Charge the
    // larger size so narrowing conversions cannot evade the input bound.
    charge := max(len(s), len(output))
    if charge > remaining {
        delete(output)
        return {}, limit
    }
    append(&storage.buffers, output)
    storage.bytes += charge
    return {text = output}, ""
}

evaluate_build_string :: proc(
    op: Build_String_Op, values: []Build_Value, children: []int, storage: ^Build_String_Storage,
) -> (Build_Value, string) {
    s := values[children[0]].text
    #partial switch op {
    case .Empty:  return {flag = len(s) == 0}, ""
    case .Length: return {number = len(s)}, ""
    case .Lower, .Upper: return build_convert_case(storage, op, s)
    case .Trim_Space:       return {text = strings.trim_space(s)}, ""
    case .Trim_Left_Space:  return {text = strings.trim_left_space(s)}, ""
    case .Trim_Right_Space: return {text = strings.trim_right_space(s)}, ""
    case .Slice:
        start := values[children[1]].number if len(children) >= 2 else 0
        end := values[children[2]].number if len(children) >= 3 else len(s)
        if start < 0 || end < start || end > len(s) { return {}, "string slice out of bounds" }
        return {text = s[start:end]}, ""
    }
    needle := values[children[1]].text
    #partial switch op {
    case .Prefix:     return {flag = strings.has_prefix(s, needle)}, ""
    case .Suffix:     return {flag = strings.has_suffix(s, needle)}, ""
    case .Contains:   return {flag = strings.contains(s, needle)}, ""
    case .Equal_Fold: return {flag = strings.equal_fold(s, needle)}, ""
    case .Index:      return {number = strings.index(s, needle)}, ""
    case .Last_Index: return {number = strings.last_index(s, needle)}, ""
    }
    return {}, "unsupported string operation"
}
