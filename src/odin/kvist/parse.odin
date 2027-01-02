package kvist

import "core:fmt"
import "core:strings"

is_symbol :: proc(form: CST_Form, name: string) -> bool {
    return form.kind == .Symbol && form.text == name
}

is_proc_directive_symbol :: proc(form: CST_Form) -> bool {
    return form.kind == .Symbol && len(form.text) > 1 && form.text[0] == '#'
}

validate_transform_spec_shape :: proc(spec: CST_Form) -> (Compile_Error, bool) {
    if spec.kind == .Symbol {
        return {}, true
    }
    if spec.kind != .List || len(spec.items) == 0 || spec.items[0].kind != .Symbol {
        return Compile_Error{message = "transform expects a named transform, (comp ...), or a transform step", span = spec.span}, false
    }
    head := spec.items[0].text
    if head == "comp" {
        for step in spec.items[1:] {
            err, ok := validate_transform_spec_shape(step)
            if !ok {
                return err, false
            }
        }
        return {}, true
    }
    return validate_transform_step_arity(spec, head == "distinct")
}

validate_transform_step_arity :: proc(spec: CST_Form, distinct_step: bool) -> (Compile_Error, bool) {
    if distinct_step {
        if len(spec.items) == 1 { return {}, true }
        return {message = "distinct transform step expects no arguments", span = spec.span}, false
    }
    if len(spec.items) == 2 { return {}, true }
    // The reader preserves # and the list as separate forms. Diagnose
    // this common shorthand only in an already invalid step.
    if len(spec.items) == 3 && is_symbol(spec.items[1], "#") && spec.items[2].kind == .List &&
       spec.items[1].span.end == spec.items[2].span.start {
        return {
            message = "Kvist does not support #(...) shorthand. Use a typed function such as (fn [x: int] -> bool (> x 0))",
            span = spec.items[1].span,
        }, false
    }
    return {message = "transform steps expect one argument", span = spec.span}, false
}

transform_comp_spec_from_forms :: proc(forms: []CST_Form, span: Span) -> CST_Form {
    items: [dynamic]CST_Form
    append(&items, CST_Form{kind = .Symbol, text = "comp", span = span})
    for form in forms {
        append(&items, form)
    }
    return CST_Form{kind = .List, items = items, span = span}
}

parse_transform_spec_forms :: proc(forms: []CST_Form, span: Span) -> (CST_Form, Compile_Error, bool) {
    if len(forms) == 0 {
        return {}, Compile_Error{message = "deftransform expects at least one transform step", span = span}, false
    }
    if len(forms) == 1 {
        err, ok := validate_transform_spec_shape(forms[0])
        if !ok {
            return {}, err, false
        }
        return forms[0], {}, true
    }
    spec := transform_comp_spec_from_forms(forms, span)
    err, ok := validate_transform_spec_shape(spec)
    if !ok {
        return {}, err, false
    }
    return spec, {}, true
}

is_proc_prefix_directive :: proc(text: string) -> bool {
    return text == "#force_inline"
}

is_kvist_proc_directive :: proc(text: string) -> bool {
    return false
}

attr_item_text :: proc(form: CST_Form) -> (string, Compile_Error, bool) {
    #partial switch form.kind {
    case .Symbol:
        return strings.clone(map_name(form.text)), {}, true
    case .String, .Number, .Bool, .Nil:
        return strings.clone(form.text), {}, true
    case .List:
        if len(form.items) == 0 || form.items[0].kind != .Symbol {
            return "", Compile_Error{message = "attr list items expect a symbol head", span = form.span}, false
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        strings.write_string(&builder, map_name(form.items[0].text))
        strings.write_byte(&builder, '(')
        for item, idx in form.items[1:] {
            if idx > 0 {
                strings.write_string(&builder, ", ")
            }
            text, err, ok := attr_item_text(item)
            if !ok {
                return "", err, false
            }
            defer delete(text)
            strings.write_string(&builder, text)
        }
        strings.write_byte(&builder, ')')
        return strings.clone(strings.to_string(builder)), {}, true
    case:
        return "", Compile_Error{message = "attr expects symbols, literals, or list attribute calls", span = form.span}, false
    }
    return "", Compile_Error{message = "attr expects symbols, literals, or list attribute calls", span = form.span}, false
}

attr_raw_text :: proc(form: CST_Form) -> (string, Compile_Error, bool) {
    if len(form.items) < 2 {
        return "", Compile_Error{message = "attr expects at least one attribute item", span = form.span}, false
    }
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "@(")
    for item, idx in form.items[1:] {
        if idx > 0 {
            strings.write_string(&builder, ", ")
        }
        text, err, ok := attr_item_text(item)
        if !ok {
            return "", err, false
        }
        defer delete(text)
        strings.write_string(&builder, text)
    }
    strings.write_byte(&builder, ')')
    return strings.clone(strings.to_string(builder)), {}, true
}

normalize_scalar_type_name :: proc(text: string) -> string {
    switch text {
    case "bool":
        return "bool"
    case "int":
        return "int"
    case "float":
        return "f64"
    case "string":
        return "string"
    case "keyword":
        return "keyword"
    case "char":
        return "rune"
    case:
        return map_name(text)
    }
}

normalize_matrix_dims_text :: proc(text: string) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    part_start := -1
    part_count := 0
    for i := 0; i <= len(text); i += 1 {
        is_sep := i == len(text) || text[i] == ',' || is_whitespace(text[i])
        if is_sep {
            if part_start >= 0 {
                if part_count > 0 {
                    strings.write_string(&builder, ", ")
                }
                strings.write_string(&builder, text[part_start:i])
                part_count += 1
                part_start = -1
            }
            continue
        }
        if part_start < 0 {
            part_start = i
        }
    }
    return strings.clone(strings.to_string(builder))
}

normalize_bit_set_text :: proc(text: string) -> string {
    semi := strings.index(text, ";")
    if semi < 0 {
        elem_text := strings.trim_space(text)
        return fmt.tprintf("bit_set[%s]", normalize_surface_type_symbol(elem_text))
    }
    elem_text := strings.trim_space(text[:semi])
    underlying_text := strings.trim_space(text[semi+1:])
    return fmt.tprintf(
        "bit_set[%s; %s]",
        normalize_surface_type_symbol(elem_text),
        normalize_surface_type_symbol(underlying_text),
    )
}

normalize_surface_type_symbol :: proc(text: string) -> string {
    if len(text) == 0 {
        return text
    }
    if text[0] == '^' {
        return fmt.tprintf("^%s", normalize_surface_type_symbol(text[1:]))
    }
    if strings.has_prefix(text, "#soa[") {
        closing := strings.index(text, "]")
        if closing > len("#soa[") {
            length := text[len("#soa["):closing]
            elem_text := text[closing+1:]
            return fmt.tprintf("#soa[%s]%s", length, normalize_surface_type_symbol(elem_text))
        }
    }
    if strings.has_prefix(text, "#simd[") {
        closing := strings.index(text, "]")
        if closing > len("#simd[") {
            length := text[len("#simd["):closing]
            elem_text := text[closing+1:]
            return fmt.tprintf("#simd[%s]%s", length, normalize_surface_type_symbol(elem_text))
        }
    }
    if strings.has_prefix(text, "[]") {
        return fmt.tprintf("[]%s", normalize_surface_type_symbol(text[2:]))
    }
    if strings.has_prefix(text, "[dynamic]") {
        return fmt.tprintf("[dynamic]%s", normalize_surface_type_symbol(text[len("[dynamic]"):]))
    }
    if strings.has_prefix(text, "map[") {
        closing := strings.index(text, "]")
        if closing > 4 {
            key_text := text[4:closing]
            value_text := text[closing+1:]
            return fmt.tprintf("map[%s]%s", normalize_surface_type_symbol(key_text), normalize_surface_type_symbol(value_text))
        }
    }
    if strings.has_prefix(text, "bit_set[") {
        closing := strings.index(text, "]")
        if closing > len("bit_set[") && closing == len(text)-1 {
            return normalize_bit_set_text(text[len("bit_set["):closing])
        }
    }
    if strings.has_prefix(text, "matrix[") {
        closing := strings.index(text, "]")
        if closing > len("matrix[") {
            dims_text := text[len("matrix["):closing]
            dims := normalize_matrix_dims_text(dims_text)
            defer delete(dims)
            elem_text := text[closing+1:]
            return fmt.tprintf("matrix[%s]%s", dims, normalize_surface_type_symbol(elem_text))
        }
    }
    if len(text) > 2 && text[0] == '[' {
        closing := strings.index(text, "]")
        if closing > 1 {
            length := text[1:closing]
            elem_text := text[closing+1:]
            return fmt.tprintf("[%s]%s", length, normalize_surface_type_symbol(elem_text))
        }
    }
    return normalize_scalar_type_name(text)
}

type_constructor_head_text :: proc(text: string) -> bool {
    switch text {
    case "slice", "dynamic", "array", "map", "matrix", "ptr", "distinct", "fn", "type", "typeid":
        return true
    }
    return false
}

type_alias_candidate_form :: proc(form: CST_Form) -> bool {
    #partial switch form.kind {
    case .Symbol:
        if len(form.text) == 0 {
            return false
        }
        if form.text[0] >= 'A' && form.text[0] <= 'Z' {
            return true
        }
        if strings.contains(form.text, "[") || strings.contains(form.text, "]") ||
           strings.contains(form.text, ".") || strings.has_prefix(form.text, "^") ||
           strings.has_prefix(form.text, "#") {
            return true
        }
        normalized := normalize_scalar_type_name(form.text)
        return normalized == form.text
    case .List:
        return len(form.items) > 0 && form.items[0].kind == .Symbol && type_constructor_head_text(form.items[0].text)
    case .Vector:
        return true
    case:
        return false
    }
    return false
}

type_alias_candidate_from_forms :: proc(forms: []CST_Form, start: int) -> bool {
    if start >= len(forms) {
        return false
    }
    if type_alias_candidate_form(forms[start]) {
        return true
    }
    if forms[start].kind == .Symbol {
        switch forms[start].text {
        case "map", "matrix", "bit_set", "#simd", "#soa":
            return true
        }
    }
    return false
}

doc_lines_from_string :: proc(text: string) -> (lines: [dynamic]string) {
    start := 0
    for i := 0; i <= len(text); i += 1 {
        if i == len(text) || text[i] == '\n' {
            line := text[start:i]
            append(&lines, fmt.tprintf("// %s", line))
            start = i + 1
        }
    }
    if len(lines) == 0 {
        append(&lines, "// ")
    }
    return lines
}

append_doc_lines :: proc(base, extra: []string) -> (lines: [dynamic]string) {
    for line in base {
        append(&lines, line)
    }
    for line in extra {
        append(&lines, line)
    }
    return lines
}

struct_field_exists :: proc(fields: []Struct_Field, name: string) -> bool {
    for field in fields {
        if field.name == name {
            return true
        }
    }
    return false
}

parse_owned_struct_field_type :: proc(
    form: CST_Form,
) -> (
    ty: string,
    owns_string, owns_dynamic_array, handled: bool,
    err: Compile_Error,
    ok: bool,
) {
    if form.kind != .List || len(form.items) < 2 || !is_symbol(form.items[0], "owned") {
        return "", false, false, false, {}, true
    }
    return "", false, false, true, Compile_Error{
        message = "owned struct field types have been removed; field lifetimes are inferred from construction and decoding",
        span = form.span,
    }, false
}

parse_defstruct_type_meta :: proc(form: CST_Form) -> (text: string, err: Compile_Error, ok: bool) {
    #partial switch form.kind {
    case .Keyword:
        return "", Compile_Error{message = "keywords are syntax markers, not type names; use a normal type symbol", span = form.span}, false
    case .Symbol:
        return normalize_surface_type_symbol(form.text), {}, true
    case .Vector:
        if len(form.items) == 0 || form.items[0].kind != .Symbol {
            return "", Compile_Error{message = "invalid defstruct field type metadata", span = form.span}, false
        }
        head := form.items[0].text
        switch head {
        case "slice":
            if len(form.items) != 2 {
                return "", Compile_Error{message = "[slice T] expects one element type", span = form.span}, false
            }
            elem_text, err_elem, ok_elem := parse_defstruct_type_meta(form.items[1])
            if !ok_elem {
                return "", err_elem, false
            }
            return fmt.tprintf("[]%s", elem_text), {}, true
        case:
            return "", Compile_Error{message = "invalid defstruct field type metadata", span = form.span}, false
        }
    case .List:
        return parse_type_text(form)
    case:
        return "", Compile_Error{message = "invalid defstruct field type metadata", span = form.span}, false
    }
}

parse_type_text :: proc(form: CST_Form) -> (text: string, err: Compile_Error, ok: bool) {
    #partial switch form.kind {
    case .Keyword:
        return "", Compile_Error{message = "keywords are syntax markers, not type names; use a normal type symbol", span = form.span}, false
    case .Vector:
        return parse_defstruct_type_meta(form)
    case .Symbol:
        return normalize_surface_type_symbol(form.text), {}, true
    case .List:
        if len(form.items) < 2 {
            return "", Compile_Error{message = "unsupported type form", span = form.span}, false
        }

        if is_symbol(form.items[0], "struct") && len(form.items) == 2 && form.items[1].kind == .Vector {
            if len(form.items[1].items) != 0 {
                return "", Compile_Error{message = "anonymous struct type currently supports only (struct [])", span = form.items[0].span}, false
            }
            return "struct{}", {}, true
        }

        if is_symbol(form.items[0], "slice") {
            if len(form.items) != 2 {
                return "", Compile_Error{message = "slice type expects one element type", span = form.span}, false
            }
            elem_text, err_elem, ok_elem := parse_type_text(form.items[1])
            if !ok_elem {
                return "", err_elem, false
            }
            return fmt.tprintf("[]%s", elem_text), {}, true
        }

        if is_symbol(form.items[0], "dynamic") {
            if len(form.items) != 2 {
                return "", Compile_Error{message = "dynamic type expects one element type", span = form.span}, false
            }
            elem_text, err_elem, ok_elem := parse_type_text(form.items[1])
            if !ok_elem {
                return "", err_elem, false
            }
            return fmt.tprintf("[dynamic]%s", elem_text), {}, true
        }

        if is_symbol(form.items[0], "array") {
            if len(form.items) != 3 || !(form.items[1].kind == .Symbol || form.items[1].kind == .Number) {
                return "", Compile_Error{message = "array type expects length symbol and element type", span = form.span}, false
            }
            elem_text, err_elem, ok_elem := parse_type_text(form.items[2])
            if !ok_elem {
                return "", err_elem, false
            }
            return fmt.tprintf("[%s]%s", form.items[1].text, elem_text), {}, true
        }

        if is_symbol(form.items[0], "map") {
            if len(form.items) != 3 {
                return "", Compile_Error{message = "map type expects key and value types", span = form.span}, false
            }
            key_text, err_key, ok_key := parse_type_text(form.items[1])
            if !ok_key {
                return "", err_key, false
            }
            value_text, err_value, ok_value := parse_type_text(form.items[2])
            if !ok_value {
                return "", err_value, false
            }
            return fmt.tprintf("map[%s]%s", key_text, value_text), {}, true
        }

        if is_symbol(form.items[0], "matrix") {
            if len(form.items) != 4 || !(form.items[1].kind == .Symbol || form.items[1].kind == .Number) || !(form.items[2].kind == .Symbol || form.items[2].kind == .Number) {
                return "", Compile_Error{message = "matrix type expects row count, column count, and element type", span = form.span}, false
            }
            elem_text, err_elem, ok_elem := parse_type_text(form.items[3])
            if !ok_elem {
                return "", err_elem, false
            }
            return fmt.tprintf("matrix[%s, %s]%s", form.items[1].text, form.items[2].text, elem_text), {}, true
        }

        if is_symbol(form.items[0], "ptr") {
            if len(form.items) != 2 {
                return "", Compile_Error{message = "ptr type expects one pointee type", span = form.span}, false
            }
            pointee_text, err_pointee, ok_pointee := parse_type_text(form.items[1])
            if !ok_pointee {
                return "", err_pointee, false
            }
            return fmt.tprintf("^%s", pointee_text), {}, true
        }

        if is_symbol(form.items[0], "distinct") {
            if len(form.items) != 2 {
                return "", Compile_Error{message = "distinct type expects one base type", span = form.span}, false
            }
            base_text, err_base, ok_base := parse_type_text(form.items[1])
            if !ok_base {
                return "", err_base, false
            }
            return fmt.tprintf("distinct %s", base_text), {}, true
        }

        if is_symbol(form.items[0], "typeid") {
            if len(form.items) == 2 {
                return parse_type_text(form.items[1])
            }
            if len(form.items) < 3 {
                return "", Compile_Error{message = "typeid form expects a type value or a type constructor and at least one argument", span = form.span}, false
            }
            constructor_text, err_constructor, ok_constructor := parse_type_text(form.items[1])
            if !ok_constructor {
                return "", err_constructor, false
            }

            builder := strings.builder_make()
            defer strings.builder_destroy(&builder)
            strings.write_string(&builder, constructor_text)
            strings.write_byte(&builder, '(')
            for arg, idx in form.items[2:] {
                arg_text, err_arg, ok_arg := parse_type_text(arg)
                if !ok_arg {
                    return "", err_arg, false
                }
                if idx > 0 {
                    strings.write_string(&builder, ", ")
                }
                strings.write_string(&builder, arg_text)
            }
            strings.write_byte(&builder, ')')
            return strings.clone(strings.to_string(builder)), {}, true
        }

        if !is_symbol(form.items[0], "fn") {
            constructor_text, err_constructor, ok_constructor := parse_type_text(form.items[0])
            if !ok_constructor {
                return "", err_constructor, false
            }

            builder := strings.builder_make()
            defer strings.builder_destroy(&builder)
            strings.write_string(&builder, constructor_text)
            strings.write_byte(&builder, '(')
            for arg, idx in form.items[1:] {
                arg_text, err_arg, ok_arg := parse_type_text(arg)
                if !ok_arg {
                    return "", err_arg, false
                }
                if idx > 0 {
                    strings.write_string(&builder, ", ")
                }
                strings.write_string(&builder, arg_text)
            }
            strings.write_byte(&builder, ')')
            return strings.clone(strings.to_string(builder)), {}, true
        }
        proc_text, next_index, err_proc, ok_proc := parse_proc_type_text_from_parts(form.items[:], 0)
        if !ok_proc {
            return "", err_proc, false
        }
        if next_index != len(form.items) {
            return "", Compile_Error{message = "fn type form cannot contain a body", span = form.span}, false
        }
        return proc_text, {}, true
    case:
        return "", Compile_Error{message = "unsupported type form", span = form.span}, false
    }
}

is_type_separator_form :: proc(form: CST_Form) -> bool {
    return form.kind == .Keyword && form.text == ":"
}

typed_name_parts :: proc(forms: []CST_Form, index: int, field := false) -> (name, source_name: string, type_start: int, ok: bool) {
    if index < 0 || index >= len(forms) {
        return "", "", index, false
    }
    target := forms[index]
    if target.kind != .Symbol || len(target.text) == 0 {
        return "", "", index, false
    }
    if len(target.text) > 1 && target.text[len(target.text)-1] == ':' {
        source_name = target.text[:len(target.text)-1]
        return map_name(source_name, field = field), source_name, index+1, true
    }
    if index+1 < len(forms) && is_type_separator_form(forms[index+1]) {
        return map_name(target.text, field = field), target.text, index+2, true
    }
    return "", "", index, false
}

vector_is_named_returns :: proc(form: CST_Form) -> bool {
    if form.kind != .Vector || len(form.items) == 0 {
        return false
    }
    _, _, _, ok := typed_name_parts(form.items[:], 0)
    return ok
}

parse_proc_type_text_from_parts :: proc(forms: []CST_Form, start: int) -> (text: string, next: int, err: Compile_Error, ok: bool) {
    if start+1 >= len(forms) || forms[start+1].kind != .Vector {
        return "", start, Compile_Error{message = "fn type expects a parameter vector", span = forms[start].span}, false
    }

    params, err_params, ok_params := parse_param_vector(forms[start+1])
    if !ok_params {
        return "", start, err_params, false
    }

    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, "proc(")
    for param, idx in params {
        if idx > 0 {
            strings.write_string(&builder, ", ")
        }
        fmt.sbprintf(&builder, "%s: %s", param.name, param.ty)
    }
    strings.write_byte(&builder, ')')

    next = start + 2
    if next < len(forms) && is_symbol(forms[next], "->") {
        if next+1 >= len(forms) {
            return "", start, Compile_Error{message = "missing fn type return spec", span = forms[next].span}, false
        }

        if vector_is_named_returns(forms[next+1]) {
            named, err_named, ok_named := parse_named_returns(forms[next+1])
            if !ok_named {
                return "", start, err_named, false
            }
            strings.write_string(&builder, " -> (")
            for field, idx in named {
                if idx > 0 {
                    strings.write_string(&builder, ", ")
                }
                fmt.sbprintf(&builder, "%s: %s", field.name, field.ty)
            }
            strings.write_byte(&builder, ')')
            next += 2
        } else {
            return_text, next_after_return, err_return, ok_return := parse_type_text_from_forms(forms, next+1)
            if !ok_return {
                return "", start, err_return, false
            }
            fmt.sbprintf(&builder, " -> %s", return_text)
            next = next_after_return
        }
    }

    return strings.clone(strings.to_string(builder)), next, {}, true
}

parse_single_item_type_vector :: proc(form: CST_Form, label: string) -> (text: string, err: Compile_Error, ok: bool) {
    if form.kind != .Vector || len(form.items) != 1 {
        return "", Compile_Error{message = fmt.tprintf("%s type expects one bracket item", label), span = form.span}, false
    }
    return parse_type_text(form.items[0])
}

parse_type_text_from_forms :: proc(forms: []CST_Form, start: int) -> (text: string, next: int, err: Compile_Error, ok: bool) {
    if start >= len(forms) {
        return "", start, Compile_Error{message = "missing type"}, false
    }
    if is_symbol(forms[start], "fn") {
        return parse_proc_type_text_from_parts(forms, start)
    }
    if is_symbol(forms[start], "struct") && start+1 < len(forms) && forms[start+1].kind == .Vector {
        if len(forms[start+1].items) != 0 {
            return "", start, Compile_Error{message = "anonymous struct type currently supports only (struct [])", span = forms[start].span}, false
        }
        return "struct{}", start+2, {}, true
    }
    if forms[start].kind == .Symbol {
        switch forms[start].text {
        case "map":
            if start+1 < len(forms) && forms[start+1].kind == .Symbol && strings.has_prefix(forms[start+1].text, "[") {
                return normalize_surface_type_symbol(fmt.tprintf("map%s", forms[start+1].text)), start+2, {}, true
            }
            if start+2 >= len(forms) || forms[start+1].kind != .Vector {
                return "", start, Compile_Error{message = "map type expects [K]V", span = forms[start].span}, false
            }
            key_text, err_key, ok_key := parse_single_item_type_vector(forms[start+1], "map key")
            if !ok_key {
                return "", start, err_key, false
            }
            value_text, next_value, err_value, ok_value := parse_type_text_from_forms(forms, start+2)
            if !ok_value {
                return "", start, err_value, false
            }
            return fmt.tprintf("map[%s]%s", key_text, value_text), next_value, {}, true
        case "matrix":
            if start+2 >= len(forms) || forms[start+1].kind != .Vector || len(forms[start+1].items) != 2 {
                return "", start, Compile_Error{message = "matrix type expects [rows cols]T", span = forms[start].span}, false
            }
            rows := forms[start+1].items[0]
            cols := forms[start+1].items[1]
            if !(rows.kind == .Symbol || rows.kind == .Number) || !(cols.kind == .Symbol || cols.kind == .Number) {
                return "", start, Compile_Error{message = "matrix dimensions expect symbols or numbers", span = forms[start+1].span}, false
            }
            elem_text, next_elem, err_elem, ok_elem := parse_type_text_from_forms(forms, start+2)
            if !ok_elem {
                return "", start, err_elem, false
            }
            return fmt.tprintf("matrix[%s, %s]%s", rows.text, cols.text, elem_text), next_elem, {}, true
        case "bit_set":
            if start+1 >= len(forms) || forms[start+1].kind != .Vector || len(forms[start+1].items) == 0 || len(forms[start+1].items) > 2 {
                return "", start, Compile_Error{message = "bit_set type expects [T] or [T Underlying]", span = forms[start].span}, false
            }
            elem_text, err_elem, ok_elem := parse_type_text(forms[start+1].items[0])
            if !ok_elem {
                return "", start, err_elem, false
            }
            if len(forms[start+1].items) == 1 {
                return fmt.tprintf("bit_set[%s]", elem_text), start+2, {}, true
            }
            underlying_text, err_underlying, ok_underlying := parse_type_text(forms[start+1].items[1])
            if !ok_underlying {
                return "", start, err_underlying, false
            }
            return fmt.tprintf("bit_set[%s; %s]", elem_text, underlying_text), start+2, {}, true
        case "#simd", "#soa":
            if start+2 >= len(forms) || forms[start+1].kind != .Vector || len(forms[start+1].items) != 1 {
                return "", start, Compile_Error{message = fmt.tprintf("%s type expects [N]T", forms[start].text), span = forms[start].span}, false
            }
            length := forms[start+1].items[0]
            if !(length.kind == .Symbol || length.kind == .Number) {
                return "", start, Compile_Error{message = fmt.tprintf("%s length expects a symbol or number", forms[start].text), span = forms[start+1].span}, false
            }
            elem_text, next_elem, err_elem, ok_elem := parse_type_text_from_forms(forms, start+2)
            if !ok_elem {
                return "", start, err_elem, false
            }
            return fmt.tprintf("%s[%s]%s", forms[start].text, length.text, elem_text), next_elem, {}, true
        }
    }
    if forms[start].kind == .Vector {
        if start+1 >= len(forms) ||
           (forms[start+1].kind == .Symbol && len(forms[start+1].text) > 0 && forms[start+1].text[len(forms[start+1].text)-1] == ':') {
            text, err_text, ok_text := parse_type_text(forms[start])
            if !ok_text {
                return "", start, err_text, false
            }
            return text, start+1, {}, true
        }
        if len(forms[start].items) == 0 {
            elem_text, next_elem, err_elem, ok_elem := parse_type_text_from_forms(forms, start+1)
            if !ok_elem {
                return "", start, err_elem, false
            }
            return fmt.tprintf("[]%s", elem_text), next_elem, {}, true
        }
        if len(forms[start].items) == 1 {
            head := forms[start].items[0]
            if head.kind == .Symbol && head.text == "dynamic" {
                elem_text, next_elem, err_elem, ok_elem := parse_type_text_from_forms(forms, start+1)
                if !ok_elem {
                    return "", start, err_elem, false
                }
                return fmt.tprintf("[dynamic]%s", elem_text), next_elem, {}, true
            }
            if head.kind == .Symbol || head.kind == .Number {
                elem_text, next_elem, err_elem, ok_elem := parse_type_text_from_forms(forms, start+1)
                if !ok_elem {
                    return "", start, err_elem, false
                }
                return fmt.tprintf("[%s]%s", head.text, elem_text), next_elem, {}, true
            }
        }
    }
    text, err, ok = parse_type_text(forms[start])
    if !ok {
        return "", start, err, false
    }
    return text, start+1, {}, true
}

expect_kind :: proc(form: CST_Form, kind: CST_Form_Kind, message: string) -> (Compile_Error, bool) {
    if form.kind != kind {
        return Compile_Error{message = message, span = form.span}, false
    }
    return {}, true
}

parse_param_vector :: proc(form: CST_Form, scope: ^Local_Name_Scope = nil) -> (params: [dynamic]Param, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return params, Compile_Error{message = "expected parameter vector", span = form.span}, false
    }
    i := 0
    saw_default := false
    for i < len(form.items) {
        target := form.items[i]
        param := Param{}
        next_i := 0
        #partial switch target.kind {
        case .Symbol:
            param_name, spelling, type_start, ok_typed := typed_name_parts(form.items[:], i)
            if !ok_typed {
                return params, Compile_Error{message = "expected typed parameter such as name: Type", span = target.span}, false
            }
            if type_start >= len(form.items) {
                return params, Compile_Error{message = "missing parameter type", span = target.span}, false
            }
            if form.items[type_start].kind == .List &&
               len(form.items[type_start].items) > 0 &&
               form.items[type_start].items[0].kind == .Symbol &&
               (form.items[type_start].items[0].text == "owned" ||
                form.items[type_start].items[0].text == "borrowed") {
                return params, Compile_Error{
                    message = "ownership-qualified types have been removed; lifetimes are inferred from ordinary code",
                    span = form.items[type_start].span,
                }, false
            }
            type_text, parsed_next_i, err_type, ok_type :=
                parse_type_text_from_forms(form.items[:], type_start)
            if !ok_type {
                return params, err_type, false
            }
            if scope != nil {
                if collision, bad := check_local_name(scope, spelling, param_name, target.span); bad {
                    return params, collision, false
                }
            }
            param = Param{
                name      = param_name,
                ty        = type_text,
                ownership = .Borrowed,
            }
            next_i = parsed_next_i
        case .Brace:
            return params, Compile_Error{message = "field destructuring parameters have been removed; use a named parameter and dot access", span = target.span}, false
        case:
            return params, Compile_Error{message = "expected parameter name", span = target.span}, false
        }
        if next_i < len(form.items) && form.items[next_i].kind == .Keyword && form.items[next_i].text == ":default" {
            if next_i+1 >= len(form.items) {
                return params, Compile_Error{message = "missing default parameter value", span = form.items[next_i].span}, false
            }
            param.has_default = true
            param.default_value = form.items[next_i+1]
            next_i += 2
            saw_default = true
        } else if next_i < len(form.items) && is_symbol(form.items[next_i], "=") {
            return params, Compile_Error{
                message = "parameter defaults use :default; replace `= value` with `:default value`",
                span = form.items[next_i].span,
            }, false
        } else if saw_default {
            return params, Compile_Error{message = "parameters with defaults must trail required parameters", span = target.span}, false
        }
        append(&params, param)
        i = next_i
    }
    return params, {}, true
}

parse_named_returns :: proc(form: CST_Form, scope: ^Local_Name_Scope = nil) -> (fields: [dynamic]Named_Return, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return fields, Compile_Error{message = "expected return vector", span = form.span}, false
    }
    i := 0
    for i < len(form.items) {
        name_form := form.items[i]
        return_name, spelling, type_start, ok_typed := typed_name_parts(form.items[:], i)
        if !ok_typed {
            return fields, Compile_Error{message = "expected typed named return such as value: Type", span = name_form.span}, false
        }
        if type_start >= len(form.items) {
            return fields, Compile_Error{message = "missing named return type", span = name_form.span}, false
        }
        if form.items[type_start].kind == .List &&
           len(form.items[type_start].items) > 0 &&
           form.items[type_start].items[0].kind == .Symbol &&
           (form.items[type_start].items[0].text == "owned" ||
            form.items[type_start].items[0].text == "borrowed") {
            return fields, Compile_Error{
                message = "ownership-qualified types have been removed; lifetimes are inferred from ordinary code",
                span = form.items[type_start].span,
            }, false
        }
        type_text, next_i, err_type, ok_type :=
            parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return fields, err_type, false
        }
        if scope != nil {
            if collision, bad := check_local_name(scope, spelling, return_name, name_form.span); bad {
                return fields, collision, false
            }
        }
        append(&fields, Named_Return{
            name      = return_name,
            ty        = type_text,
            ownership = .Default,
        })
        i = next_i
    }
    return fields, {}, true
}

parse_struct_fields :: proc(form: CST_Form) -> (fields: [dynamic]Struct_Field, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return fields, Compile_Error{message = "struct fields use a vector such as [name: Type]", span = form.span}, false
    }
    i := 0
    for i < len(form.items) {
        if i+1 >= len(form.items) {
            return fields, Compile_Error{message = "missing struct field type", span = form.span}, false
        }
        key := form.items[i]
        field_name, source_name, type_start, ok_typed := typed_name_parts(form.items[:], i, field = true)
        if !ok_typed {
            return fields, Compile_Error{message = "expected typed struct field such as name: Type", span = key.span}, false
        }
        if struct_field_exists(fields[:], field_name) {
            return fields, Compile_Error{message = fmt.tprintf("duplicate struct field %s", key.text), span = key.span}, false
        }
        _, _, _, owned_handled, err_owned, ok_owned :=
            parse_owned_struct_field_type(form.items[type_start])
        if !ok_owned {
            return fields, err_owned, false
        }
        if owned_handled {
            return fields, err_owned, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return fields, err_type, false
        }
        using_field := false
        has_default := false
        default_value: CST_Form
        parsing_modifiers := true
        for parsing_modifiers && next_i < len(form.items) && form.items[next_i].kind == .Keyword {
            marker := form.items[next_i]
            switch marker.text {
            case ":using":
                if using_field {
                    return fields, Compile_Error{message = "duplicate :using struct field modifier", span = marker.span}, false
                }
                using_field = true
                next_i += 1
            case ":default":
                if has_default {
                    return fields, Compile_Error{message = "duplicate :default struct field modifier", span = marker.span}, false
                }
                if next_i+1 >= len(form.items) {
                    return fields, Compile_Error{message = "missing struct field default value", span = marker.span}, false
                }
                has_default = true
                default_value = form.items[next_i+1]
                next_i += 2
            case:
                parsing_modifiers = false
            }
        }
        append(&fields, Struct_Field{
            name          = field_name,
            source_name   = source_name,
            ty            = type_text,
            is_using      = using_field,
            owns_string   = false,
            owns_dynamic_array = false,
            has_default   = has_default,
            default_value = default_value,
        })
        i = next_i
    }
    return fields, {}, true
}

brace_key_name :: proc(form: CST_Form, field := false) -> (name: string, ok: bool) {
    if form.kind == .Keyword && len(form.text) > 1 {
        source := form.text[1:]
        if strings.index(source, "/") < 0 {
            return map_name(source, field = field), true
        }
    }
    return "", false
}

keyword_key_error :: proc(form: CST_Form, fallback: string) -> Compile_Error {
    if form.kind == .Symbol && len(form.text) > 1 && form.text[len(form.text)-1] == ':' {
        return Compile_Error{
            message = "suffix `:` is reserved for type annotations; use a prefix keyword such as :name",
            span = form.span,
        }
    }
    return Compile_Error{message = fallback, span = form.span}
}

reject_removed_struct_lifetime_metadata :: proc(form: CST_Form) -> (Compile_Error, bool) {
    if form.kind != .Brace {
        return Compile_Error{message = "defstruct metadata must be a brace form", span = form.span}, false
    }
    for i := 0; i < len(form.items); i += 2 {
        if i+1 >= len(form.items) {
            return Compile_Error{message = "missing defstruct metadata value", span = form.span}, false
        }
        key, ok_key := brace_key_name(form.items[i])
        if !ok_key || key != "managed" {
            continue
        }
        return Compile_Error{
            message = "managed: metadata has been removed; native resource cleanup remains explicit unless Kvist can infer it structurally",
            span = form.items[i].span,
        }, false
    }
    return {}, true
}

parse_defstruct_fields :: proc(form: CST_Form, syntax: ^[dynamic]CST_Form = nil) -> (fields: [dynamic]Struct_Field, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return fields, Compile_Error{message = "defstruct fields use a vector such as [name: Type]", span = form.span}, false
    }
    i := 0
    for i < len(form.items) {
        if i+1 >= len(form.items) {
            return fields, Compile_Error{message = "missing defstruct field type metadata", span = form.span}, false
        }
        key := form.items[i]
        field_name, source_name, type_start, ok_typed := typed_name_parts(form.items[:], i, field = true)
        if !ok_typed {
            return fields, Compile_Error{message = "expected typed defstruct field such as name: Type", span = key.span}, false
        }
        if struct_field_exists(fields[:], field_name) {
            return fields, Compile_Error{message = fmt.tprintf("duplicate defstruct field %s", key.text), span = key.span}, false
        }
        _, _, _, owned_handled, err_owned, ok_owned :=
            parse_owned_struct_field_type(form.items[type_start])
        if !ok_owned {
            return fields, err_owned, false
        }
        if owned_handled {
            return fields, err_owned, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return fields, err_type, false
        }
        if syntax != nil {
            append(syntax, declaration_field_form(key, source_name, form.items[type_start:next_i]))
        }
        using_field := false
        has_default := false
        default_value: CST_Form
        parsing_modifiers := true
        for parsing_modifiers && next_i < len(form.items) && form.items[next_i].kind == .Keyword {
            marker := form.items[next_i]
            switch marker.text {
            case ":using":
                if using_field {
                    return fields, Compile_Error{message = "duplicate :using defstruct field modifier", span = marker.span}, false
                }
                using_field = true
                next_i += 1
            case ":default":
                if has_default {
                    return fields, Compile_Error{message = "duplicate :default defstruct field modifier", span = marker.span}, false
                }
                if next_i+1 >= len(form.items) {
                    return fields, Compile_Error{message = "missing defstruct field default value", span = marker.span}, false
                }
                has_default = true
                default_value = form.items[next_i+1]
                next_i += 2
            case:
                parsing_modifiers = false
            }
        }
        append(&fields, Struct_Field{
            name          = field_name,
            source_name   = source_name,
            ty            = type_text,
            is_using      = using_field,
            owns_string   = false,
            owns_dynamic_array = false,
            has_default   = has_default,
            default_value = default_value,
        })
        i = next_i
    }
    return fields, {}, true
}

parse_union_variants :: proc(form: CST_Form, syntax: ^[dynamic]CST_Form = nil) -> (variants: [dynamic]Union_Variant, err: Compile_Error, ok: bool) {
    if form.kind != .Vector {
        return variants, Compile_Error{message = "union variants use a vector such as [value: Type]", span = form.span}, false
    }
    i := 0
    for i < len(form.items) {
        if i+1 >= len(form.items) {
            return variants, Compile_Error{message = "missing union variant type", span = form.span}, false
        }
        key := form.items[i]
        variant_name, source_name, type_start, ok_typed := typed_name_parts(form.items[:], i)
        if !ok_typed {
            return variants, Compile_Error{message = "expected typed union variant such as value: Type", span = key.span}, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return variants, err_type, false
        }
        if syntax != nil {
            append(syntax, declaration_field_form(key, source_name, form.items[type_start:next_i]))
        }
        append(&variants, Union_Variant{
            name = variant_name,
            ty   = type_text,
        })
        i = next_i
    }
    return variants, {}, true
}

parse_enum_variants :: proc(form: CST_Form) -> (variants: [dynamic]Enum_Variant, err: Compile_Error, ok: bool) {
    #partial switch form.kind {
    case .Vector:
        for item in form.items {
            if item.kind != .Symbol {
                return variants, Compile_Error{message = "expected enum variant symbol", span = item.span}, false
            }
            append(&variants, Enum_Variant{
                name = map_name(item.text),
                source_name = item.text,
            })
        }
        return variants, {}, true
    case .Brace:
        i := 0
        for i < len(form.items) {
            if i+1 >= len(form.items) {
                return variants, Compile_Error{message = "missing enum variant value", span = form.span}, false
            }
            key := form.items[i]
            variant_name, ok_keyword := brace_key_name(key)
            if !ok_keyword {
                return variants, Compile_Error{message = "explicit enum values use keyword keys such as {:OK 200}", span = key.span}, false
            }
            append(&variants, Enum_Variant{
                name = variant_name,
                source_name = key.text[1:],
                has_value = true,
                value = form.items[i+1],
            })
            i += 2
        }
        return variants, {}, true
    case .Set:
        return variants, Compile_Error{message = "expected enum variant vector or brace form", span = form.span}, false
    case:
        return variants, Compile_Error{message = "expected enum variant vector or brace form", span = form.span}, false
    }
    return variants, Compile_Error{message = "expected enum variant vector or brace form", span = form.span}, false
}

parse_proc_decl :: proc(form: CST_Form, source: string = "") -> (decl: Proc_Decl, err: Compile_Error, ok: bool) {
    if len(form.items) < 3 {
        return decl, Compile_Error{message = "defn requires name, params, and body", span = form.span}, false
    }
    name_form := form.items[1]
    if name_form.kind != .Symbol {
        return decl, Compile_Error{message = "expected defn name", span = name_form.span}, false
    }
    params_index := 2
    calling_convention := ""
    if params_index+1 < len(form.items) &&
       form.items[params_index].kind == .Keyword &&
       form.items[params_index].text == ":abi" {
        if form.items[params_index+1].kind != .String {
            return decl, Compile_Error{message = ":abi expects a string literal", span = form.items[params_index+1].span}, false
        }
        calling_convention = unquote_string(form.items[params_index+1].text)
        params_index += 2
    }
    if params_index >= len(form.items) {
        return decl, Compile_Error{message = "defn requires a parameter vector", span = form.span}, false
    }
    scope := Local_Name_Scope{source = source}
    defer delete(scope.names)
    params, err_params, ok_params := parse_param_vector(form.items[params_index], &scope)
    if !ok_params {
        return decl, err_params, false
    }

    body_index := params_index + 1
    returns := Return_Spec{kind = .None}
    if body_index < len(form.items) && is_symbol(form.items[body_index], "->") {
        if body_index+1 >= len(form.items) {
            return decl, Compile_Error{message = "missing return spec after '->'", span = form.items[body_index].span}, false
        }
        return_form := form.items[body_index+1]
        #partial switch return_form.kind {
        case .Symbol, .List, .Keyword:
            if return_form.kind == .List &&
               len(return_form.items) > 0 &&
               return_form.items[0].kind == .Symbol &&
               (return_form.items[0].text == "owned" ||
                return_form.items[0].text == "borrowed") {
                return decl, Compile_Error{
                    message = "ownership-qualified types have been removed; result lifetimes are inferred from the procedure body",
                    span = return_form.span,
                }, false
            }
            return_text, next_index, err_return, ok_return :=
                parse_type_text_from_forms(form.items[:], body_index+1)
            if !ok_return {
                return decl, err_return, false
            }
            returns.kind = .Single
            returns.single_ty = return_text
            body_index = next_index
        case .Vector:
            if vector_is_named_returns(return_form) {
                named, err_named, ok_named := parse_named_returns(return_form, &scope)
                if !ok_named {
                    return decl, err_named, false
                }
                returns.kind = .Named
                returns.named = named
                body_index += 2
            } else {
                return_text, next_index, err_return, ok_return := parse_type_text_from_forms(form.items[:], body_index+1)
                if !ok_return {
                    return decl, err_return, false
                }
                returns.kind = .Single
                returns.single_ty = return_text
                body_index = next_index
            }
        case:
            return decl, Compile_Error{message = "unsupported return spec", span = return_form.span}, false
        }
    }
    lifetime := External_Lifetime{}
    // A final keyword can itself be the implicit return expression.
    if body_index < len(form.items) && is_lifetime_keyword(form.items[body_index]) &&
       (body_index+1 < len(form.items) || returns.kind == .None) {
        when !EXTERNAL_OWNERS {
            return decl, Compile_Error{message = ":lifetime requires -define:KVIST_EXPERIMENTAL_EXTERNAL_OWNERS=true", span = form.items[body_index].span}, false
        } else {
            if body_index+1 >= len(form.items) {
                return decl, Compile_Error{message = "missing :lifetime specification", span = form.items[body_index].span}, false
            }
            spec, issue, valid := parse_external_lifetime(form.items[body_index+1], params[:], returns)
            if !valid { return decl, issue, false }
            lifetime = spec
            body_index += 2
        }
    }
    prefix_directives: [dynamic]string
    suffix_directives: [dynamic]string
    owns_result := false
    borrows_result := false
    for body_index < len(form.items) && is_proc_directive_symbol(form.items[body_index]) {
        directive := form.items[body_index].text
        if directive == "#owned" || directive == "#borrowed" {
            return decl, Compile_Error{
                message = fmt.tprintf("%s has been removed; result lifetimes are inferred from the procedure body or foreign binding metadata", directive),
                span = form.items[body_index].span,
            }, false
        } else if is_proc_prefix_directive(directive) {
            append(&prefix_directives, directive)
        } else {
            append(&suffix_directives, directive)
        }
        body_index += 1
    }
    where_constraints: [dynamic]CST_Form
    for body_index < len(form.items) &&
        form.items[body_index].kind == .List &&
        len(form.items[body_index].items) > 0 &&
        is_symbol(form.items[body_index].items[0], "where") {
        where_form := form.items[body_index]
        if len(where_form.items) != 2 {
            return decl, Compile_Error{message = "where expects exactly one constraint expression", span = where_form.span}, false
        }
        append(&where_constraints, where_form.items[1])
        body_index += 1
    }
    if body_index >= len(form.items) {
        return decl, Compile_Error{message = "proc body is empty", span = form.span}, false
    }
    body: [dynamic]CST_Form
    for item, i in form.items[body_index:] {
        if is_lifetime_keyword(item) && body_index+i+1 < len(form.items) {
            return decl, Compile_Error{message = "only one :lifetime is allowed, immediately after the signature", span = item.span}, false
        }
        if collision, bad := check_local_names(&scope, item); bad { return decl, collision, false }
        append(&body, item)
    }
    return Proc_Decl{
        name              = map_name(name_form.text),
        name_span         = name_form.span,
        calling_convention = calling_convention,
        params            = params,
        returns           = returns,
        external_lifetime = lifetime,
        owns_result       = owns_result,
        borrows_result    = borrows_result,
        prefix_directives = prefix_directives,
        suffix_directives = suffix_directives,
        where_constraints = where_constraints,
        body              = body,
    }, {}, true
}

parse_source_decl :: proc(form: CST_Form) -> (decl: Source_Decl, err: Compile_Error, ok: bool) {
    if len(form.items) < 8 {
        return decl, Compile_Error{message = "defiter expects name, params, -> state type, :yield item type, :next, optional :dispose, and body", span = form.span}, false
    }
    name_form := form.items[1]
    if name_form.kind != .Symbol {
        return decl, Compile_Error{message = "defiter expects a symbol name", span = name_form.span}, false
    }
    params, err_params, ok_params := parse_param_vector(form.items[2])
    if !ok_params {
        return decl, err_params, false
    }
    if !is_symbol(form.items[3], "->") {
        return decl, Compile_Error{message = "defiter expects -> state type after params", span = form.items[3].span}, false
    }
    state_ty, next_i, err_state_ty, ok_state_ty := parse_type_text_from_forms(form.items[:], 4)
    if !ok_state_ty {
        return decl, err_state_ty, false
    }
    if next_i >= len(form.items) {
        return decl, Compile_Error{message = "defiter expects :yield item type after state type", span = form.span}, false
    }
    if form.items[next_i].kind != .Keyword || form.items[next_i].text != ":yield" {
        return decl, Compile_Error{message = "defiter expects :yield item type after state type", span = form.items[next_i].span}, false
    }
    item_ty, body_i, err_item_ty, ok_item_ty := parse_type_text_from_forms(form.items[:], next_i+1)
    if !ok_item_ty {
        return decl, err_item_ty, false
    }
    if body_i >= len(form.items) {
        return decl, Compile_Error{message = "defiter expects :next, optional :dispose, and body", span = form.span}, false
    }
    i := body_i
    next_name := ""
    dispose_name := ""
    has_dispose := false
    saw_next := false
    for i < len(form.items) && form.items[i].kind == .Keyword {
        key := form.items[i]
        if i+1 >= len(form.items) {
            return decl, Compile_Error{message = fmt.tprintf("%s expects a function symbol", key.text), span = key.span}, false
        }
        value := form.items[i+1]
        if value.kind != .Symbol {
            return decl, Compile_Error{message = fmt.tprintf("%s currently expects a function symbol", key.text), span = value.span}, false
        }
        switch key.text {
        case ":next":
            if saw_next {
                return decl, Compile_Error{message = "defiter has duplicate :next", span = key.span}, false
            }
            next_name = map_name(value.text)
            saw_next = true
        case ":dispose":
            if has_dispose {
                return decl, Compile_Error{message = "defiter has duplicate :dispose", span = key.span}, false
            }
            dispose_name = map_name(value.text)
            has_dispose = true
        case:
            return decl, Compile_Error{message = fmt.tprintf("unsupported defiter option: %s", key.text), span = key.span}, false
        }
        i += 2
    }
    if !saw_next {
        return decl, Compile_Error{message = "defiter expects :next", span = form.span}, false
    }
    if i >= len(form.items) {
        return decl, Compile_Error{message = "defiter body is empty", span = form.span}, false
    }
    body: [dynamic]CST_Form
    for item in form.items[i:] {
        append(&body, item)
    }
    return Source_Decl{
        name = map_name(name_form.text),
        params = params,
        state_ty = state_ty,
        item_ty = item_ty,
        body = body,
        next_name = next_name,
        dispose_name = dispose_name,
        has_dispose = has_dispose,
    }, {}, true
}

parse_decl_typed_binding :: proc(
    form: CST_Form,
    head_name: string,
    value_index: int,
    allow_typed_missing_value := false,
) -> (
    name: string,
    has_ty: bool,
    ty: string,
    has_value: bool,
    value: CST_Form,
    err: Compile_Error,
    ok: bool,
) {
    raw_name := form.items[1].text
    typed_name := ""
    type_start := value_index
    has_annotation := false
    if len(raw_name) > 1 && raw_name[len(raw_name)-1] == ':' {
        typed_name = raw_name[:len(raw_name)-1]
        has_annotation = true
    } else if value_index < len(form.items) && is_type_separator_form(form.items[value_index]) {
        typed_name = raw_name
        type_start = value_index + 1
        has_annotation = true
    }
    if has_annotation {
        if type_start >= len(form.items) {
            return "", false, "", false, {}, Compile_Error{message = fmt.tprintf("typed %s missing type", head_name), span = form.span}, false
        }
        type_text, next_i, err_type, ok_type := parse_type_text_from_forms(form.items[:], type_start)
        if !ok_type {
            return "", false, "", false, {}, err_type, false
        }
        if next_i >= len(form.items) {
            if allow_typed_missing_value {
                return map_name(typed_name), true, type_text, false, {}, {}, true
            }
            return "", false, "", false, {}, Compile_Error{message = fmt.tprintf("typed %s missing value", head_name), span = form.span}, false
        }
        if next_i+1 != len(form.items) {
            return "", false, "", false, {}, Compile_Error{message = fmt.tprintf("%s expects exactly one value", head_name), span = form.items[next_i+1].span}, false
        }
        return map_name(typed_name), true, type_text, true, form.items[next_i], {}, true
    }

    if len(form.items) != value_index+1 {
        return "", false, "", false, {}, Compile_Error{message = fmt.tprintf("typed %s uses shorthand name: Type or full form name : Type", head_name), span = form.items[1].span}, false
    }
    return map_name(raw_name), false, "", true, form.items[value_index], {}, true
}

form_is_overload_rhs :: proc(form: CST_Form) -> bool {
    return form.kind == .List &&
           len(form.items) > 0 &&
           form.items[0].kind == .Symbol &&
           form.items[0].text == "overload"
}

parse_overload_members :: proc(form: CST_Form) -> (members: [dynamic]string, err: Compile_Error, ok: bool) {
    if !form_is_overload_rhs(form) {
        return members, {}, false
    }
    if len(form.items) < 2 {
        return members, Compile_Error{message = "overload expects at least one function name", span = form.span}, false
    }
    for item in form.items[1:] {
        if item.kind != .Symbol {
            return members, Compile_Error{message = "overload members must be symbols", span = item.span}, false
        }
        append(&members, map_name(item.text))
    }
    return members, {}, true
}

parse_decl :: proc(top_form: CST_Top_Form) -> (decl: AST_Decl, err: Compile_Error, ok: bool) {
    form := top_form.form
    if form.kind == .Symbol && len(form.text) > 1 && form.text[0] == '@' {
        return AST_Decl{
            kind = .Raw,
            span = form.span,
            doc_lines = top_form.doc_lines,
            raw_text = fmt.tprintf("@(%s)", form.text[1:]),
        }, {}, true
    }
    if form.kind != .List || len(form.items) == 0 {
        return decl, Compile_Error{message = "expected top-level list form", span = form.span}, false
    }
    head := form.items[0]
    if head.kind != .Symbol {
        return decl, Compile_Error{message = "expected top-level symbol head", span = head.span}, false
    }

    switch head.text {
    case "package":
        if len(form.items) != 2 || form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = "package expects one symbol", span = form.span}, false
        }
        return AST_Decl{
            kind = .Package,
            span = form.span,
            doc_lines = top_form.doc_lines,
            package_name = map_name(form.items[1].text),
        }, {}, true
    case "import":
        if len(form.items) == 2 && form.items[1].kind == .String {
            return decl, Compile_Error{message = "import expects alias plus string path, string path plus :as alias, or string path plus :refer vector", span = form.span}, false
        }
        if len(form.items) >= 4 &&
           len(form.items)%2 == 0 &&
           form.items[1].kind == .String {
            alias := ""
            has_alias := false
            refer_names: [dynamic]string
            has_refer := false
            for i := 2; i+1 < len(form.items); i += 2 {
                option := form.items[i]
                value := form.items[i+1]
                if option.kind != .Keyword {
                    return decl, Compile_Error{message = "import options must be keyword/value pairs", span = option.span}, false
                }
                switch option.text {
                case ":as":
                    if has_alias {
                        return decl, Compile_Error{message = "import accepts :as only once", span = option.span}, false
                    }
                    if value.kind != .Symbol {
                        return decl, Compile_Error{message = "import :as expects a symbol alias", span = value.span}, false
                    }
                    alias = map_name(value.text)
                    has_alias = true
                case ":refer":
                    if has_refer {
                        return decl, Compile_Error{message = "import accepts :refer only once", span = option.span}, false
                    }
                    if value.kind != .Vector {
                        return decl, Compile_Error{message = "import :refer expects a vector of symbols", span = value.span}, false
                    }
                    for item in value.items {
                        if item.kind != .Symbol {
                            return decl, Compile_Error{message = "import :refer expects a vector of symbols", span = item.span}, false
                        }
                        append(&refer_names, item.text)
                    }
                    has_refer = true
                case:
                    return decl, Compile_Error{message = fmt.tprintf("unknown import option: %s", option.text), span = option.span}, false
                }
            }
            if !has_alias && !has_refer {
                return decl, Compile_Error{message = "import expects :as, :refer, or both", span = form.span}, false
            }
            return AST_Decl{
                kind = .Import,
                span = form.span,
                doc_lines = top_form.doc_lines,
                import_decl = Import_Decl{
                    alias       = alias,
                    path        = form.items[1].text,
                    has_alias   = has_alias,
                    has_refer   = has_refer,
                    refer_names = refer_names,
                },
            }, {}, true
        }
        if len(form.items) == 3 && form.items[1].kind == .Symbol && form.items[2].kind == .String {
            return AST_Decl{
                kind = .Import,
                span = form.span,
                doc_lines = top_form.doc_lines,
                import_decl = Import_Decl{
                    alias     = map_name(form.items[1].text),
                    path      = form.items[2].text,
                    has_alias = true,
                },
            }, {}, true
        }
        return decl, Compile_Error{message = "import expects alias plus string path, string path plus :as alias, or string path plus :refer vector", span = form.span}, false
    case "def", "def-":
        if len(form.items) < 3 {
            return decl, Compile_Error{message = "def expects a name, optional docstring, optional type, and value", span = form.span}, false
        }
        if form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = "def expects a symbol name", span = form.items[1].span}, false
        }
        doc_lines := top_form.doc_lines
        value_index := 2
        if len(form.items) > 3 && form.items[2].kind == .String {
            doc_lines = append_doc_lines(doc_lines[:], doc_lines_from_string(unquote_string(form.items[2].text))[:])
            value_index = 3
        }
        if len(form.items[1].text) > 0 && form.items[1].text[len(form.items[1].text)-1] != ':' &&
           type_alias_candidate_from_forms(form.items[:], value_index) {
            type_alias, next_alias, err_alias, ok_alias := parse_type_text_from_forms(form.items[:], value_index)
            if ok_alias && next_alias == len(form.items) {
                return AST_Decl{
                    kind = .Const,
                    span = form.span,
                    doc_lines = doc_lines,
                    const_decl = Const_Decl{
                        name = map_name(form.items[1].text),
                        is_type_alias = true,
                        type_alias = type_alias,
                    },
                }, {}, true
            }
            if !ok_alias && len(form.items) != value_index+1 {
                return decl, err_alias, false
            }
        }
        name, has_ty, ty, _, value, err_binding, ok_binding := parse_decl_typed_binding(form, head.text, value_index)
        if !ok_binding {
            return decl, err_binding, false
        }
        // A closed, immutable function literal has a declaration identity.
        // Share defn's signature, lifetime analysis and callback resolution.
        if !has_ty && decl_head_name(value) == "fn" {
            literal, issue, parsed := parse_proc_literal_form(value)
            if !parsed { return decl, issue, false }
            return AST_Decl{
                kind = .Proc, span = form.span, doc_lines = doc_lines,
                proc_decl = {
                    name = name, params = literal.params, returns = literal.returns,
                    body = literal.body, build_needs_wide_int = top_form.build_needs_wide_int,
                },
            }, {}, true
        }
        when CORE_COLLECTIONS {
            if decl_head_name(value) == "experimental-operation" {
                if has_ty { return decl, Compile_Error{message = "experimental-operation has its own signature", span = value.span}, false }
                group, err_group, ok_group := parse_operation_contract(name, form.items[1].text, value)
                if !ok_group { return decl, err_group, false }
                return AST_Decl{kind = .Const, span = form.span, doc_lines = doc_lines, const_decl = group}, {}, true
            }
        }
        if form_is_overload_rhs(value) {
            if has_ty {
                return decl, Compile_Error{message = "overload def cannot have an explicit type", span = value.span}, false
            }
            members, err_members, ok_members := parse_overload_members(value)
            if !ok_members {
                return decl, err_members, false
            }
            return AST_Decl{
                kind = .Const,
                span = form.span,
                doc_lines = doc_lines,
                const_decl = Const_Decl{
                    name = name,
                    is_overload = true,
                    overload_members = members,
                },
            }, {}, true
        }
        const_decl := Const_Decl{
            name   = name,
            has_ty = has_ty,
            ty     = ty,
            value  = value,
        }
        return AST_Decl{
            kind = .Const,
            span = form.span,
            doc_lines = doc_lines,
            const_decl = const_decl,
        }, {}, true
    case "defvar", "defvar-":
        if len(form.items) < 3 {
            return decl, Compile_Error{message = "defvar expects a name, optional docstring, optional type, and value", span = form.span}, false
        }
        if form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = "defvar expects a symbol name", span = form.items[1].span}, false
        }
        doc_lines := top_form.doc_lines
        value_index := 2
        if len(form.items) > 3 && form.items[2].kind == .String {
            doc_lines = append_doc_lines(doc_lines[:], doc_lines_from_string(unquote_string(form.items[2].text))[:])
            value_index = 3
        }
        name, has_ty, ty, has_value, value, err_binding, ok_binding := parse_decl_typed_binding(form, head.text, value_index, true)
        if !ok_binding {
            return decl, err_binding, false
        }
        var_decl := Var_Decl{
            name      = name,
            has_ty    = has_ty,
            ty        = ty,
            has_value = has_value,
            value     = value,
        }
        return AST_Decl{
            kind = .Var,
            span = form.span,
            doc_lines = doc_lines,
            var_decl = var_decl,
        }, {}, true
    case "defstruct", "defstruct-":
        if len(form.items) != 3 && len(form.items) != 4 && len(form.items) != 5 {
            return decl, Compile_Error{message = fmt.tprintf("%s expects a name, optional docstring, a vector field form, and optional metadata", head.text), span = form.span}, false
        }
        if form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = fmt.tprintf("%s expects a symbol name", head.text), span = form.items[1].span}, false
        }
        doc_lines := top_form.doc_lines
        field_index := 2
        meta_index := -1
        if len(form.items) >= 4 && form.items[2].kind == .String {
            if form.items[2].kind != .String {
                return decl, Compile_Error{message = fmt.tprintf("%s docstring must be a string literal", head.text), span = form.items[2].span}, false
            }
            doc_lines = append_doc_lines(doc_lines[:], doc_lines_from_string(unquote_string(form.items[2].text))[:])
            field_index = 3
            if len(form.items) == 5 {
                meta_index = 4
            }
        } else if len(form.items) == 4 {
            meta_index = 3
        }
        if form.items[field_index].kind != .Vector {
            return decl, Compile_Error{message = fmt.tprintf("%s fields use a vector such as [name: Type]", head.text), span = form.items[field_index].span}, false
        }
        if meta_index >= 0 && form.items[meta_index].kind != .Brace {
            return decl, Compile_Error{message = fmt.tprintf("%s metadata must be a brace form", head.text), span = form.items[meta_index].span}, false
        }
        fields, err_fields, ok_fields := parse_defstruct_fields(form.items[field_index])
        if !ok_fields {
            return decl, err_fields, false
        }
        if meta_index >= 0 {
            err_metadata, ok_metadata := reject_removed_struct_lifetime_metadata(form.items[meta_index])
            if !ok_metadata {
                return decl, err_metadata, false
            }
        }
        return AST_Decl{
            kind = .Struct,
            span = form.span,
            doc_lines = doc_lines,
            struct_decl = Struct_Decl{
                name   = map_name(form.items[1].text),
                fields = fields,
            },
        }, {}, true
    case "defenum", "defenum-":
        if len(form.items) < 3 || form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = "defenum expects a name and a variant vector or explicit keyword map", span = form.span}, false
        }
        doc_lines := top_form.doc_lines
        variant_index := 2
        if len(form.items) > 3 && form.items[2].kind == .String {
            doc_lines = append_doc_lines(doc_lines[:], doc_lines_from_string(unquote_string(form.items[2].text))[:])
            variant_index = 3
        }
        if len(form.items) != variant_index+1 {
            return decl, Compile_Error{message = "defenum expects a name and a variant vector or explicit keyword map", span = form.span}, false
        }
        variants, err_variants, ok_variants := parse_enum_variants(form.items[variant_index])
        if !ok_variants {
            return decl, err_variants, false
        }
        return AST_Decl{
            kind = .Enum,
            span = form.span,
            doc_lines = doc_lines,
            enum_decl = Enum_Decl{
                name = map_name(form.items[1].text),
                variants = variants,
            },
        }, {}, true
    case "defunion", "defunion-":
        if len(form.items) < 3 || form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = "defunion expects a name and variant vector", span = form.span}, false
        }
        doc_lines := top_form.doc_lines
        variant_index := 2
        if len(form.items) > 3 && form.items[2].kind == .String {
            doc_lines = append_doc_lines(doc_lines[:], doc_lines_from_string(unquote_string(form.items[2].text))[:])
            variant_index = 3
        }
        if len(form.items) != variant_index+1 {
            return decl, Compile_Error{message = "defunion expects a name and variant vector", span = form.span}, false
        }
        variants, err_variants, ok_variants := parse_union_variants(form.items[variant_index])
        if !ok_variants {
            return decl, err_variants, false
        }
        return AST_Decl{
            kind = .Union,
            span = form.span,
            doc_lines = doc_lines,
            union_decl = Union_Decl{
                name     = map_name(form.items[1].text),
                variants = variants,
            },
        }, {}, true
    case "odin":
        if len(form.items) != 2 || form.items[1].kind != .String {
            return decl, Compile_Error{message = "odin expects one string literal", span = form.span}, false
        }
        return AST_Decl{
            kind = .Raw,
            span = form.span,
            doc_lines = top_form.doc_lines,
            raw_text = unquote_string(form.items[1].text),
        }, {}, true
    case "foreign-import":
        if len(form.items) != 3 || form.items[1].kind != .Symbol || form.items[2].kind != .String {
            return decl, Compile_Error{message = "foreign-import expects a symbol alias and string path", span = form.span}, false
        }
        return AST_Decl{
            kind = .Raw,
            span = form.span,
            doc_lines = top_form.doc_lines,
            raw_text = fmt.tprintf("foreign import %s %s", map_name(form.items[1].text), form.items[2].text),
        }, {}, true
    case "export":
        return decl, Compile_Error{message = "`(export)` has been removed; use `@export`", span = form.span}, false
    case "attr":
        return decl, Compile_Error{message = "`(attr name)` has been removed; use `@name`", span = form.span}, false
    case "@exports":
        if len(form.items) != 2 || form.items[1].kind != .Vector {
            return decl, Compile_Error{message = "@exports expects one vector of symbol names", span = form.span}, false
        }
        for item in form.items[1].items {
            if item.kind != .Symbol {
                return decl, Compile_Error{message = "@exports expects symbol names", span = item.span}, false
            }
        }
        return AST_Decl{kind = .Ignored, span = form.span}, {}, true
    case "exports":
        return decl, Compile_Error{message = "`(exports [Name])` has been removed; use `@exports [Name]`", span = form.span}, false
    case "defn", "defn-":
        doc_lines := top_form.doc_lines
        proc_form := form
        doc_index := 2
        if len(form.items) > 4 &&
           form.items[2].kind == .Keyword &&
           form.items[2].text == ":abi" &&
           form.items[3].kind == .String {
            doc_index = 4
        }
        if len(form.items) > doc_index+1 && form.items[doc_index].kind == .String {
            doc_lines = append_doc_lines(doc_lines[:], doc_lines_from_string(unquote_string(form.items[doc_index].text))[:])
            items: [dynamic]CST_Form
            for item, idx in form.items {
                if idx == doc_index {
                    continue
                }
                append(&items, item)
            }
            proc_form = CST_Form{kind = .List, items = items, span = form.span}
        }
        proc_decl, err_proc, ok_proc := parse_proc_decl(proc_form, top_form.source_file)
        if !ok_proc {
            return decl, err_proc, false
        }
        proc_decl.build_needs_wide_int = top_form.build_needs_wide_int
        return AST_Decl{
            kind = .Proc,
            span = form.span,
            doc_lines = doc_lines,
            proc_decl = proc_decl,
        }, {}, true
    case "defmacro", "defmacro-":
        return AST_Decl{kind = .Ignored, span = form.span}, {}, true
    case "deftransform", "deftransform-":
        if len(form.items) < 3 {
            return decl, Compile_Error{message = fmt.tprintf("%s expects a name and transform spec", head.text), span = form.span}, false
        }
        if form.items[1].kind != .Symbol {
            return decl, Compile_Error{message = fmt.tprintf("%s expects a symbol name", head.text), span = form.items[1].span}, false
        }
        spec, err_transform, ok_transform := parse_transform_spec_forms(form.items[2:], form.span)
        if !ok_transform {
            return decl, err_transform, false
        }
        return AST_Decl{
            kind = .Transform,
            span = form.span,
            doc_lines = top_form.doc_lines,
            transform_decl = Transform_Decl{
                name = map_name(form.items[1].text),
                spec = spec,
            },
        }, {}, true
    case "defiter", "defiter-":
        source_decl, err_source, ok_source := parse_source_decl(form)
        if !ok_source {
            return decl, err_source, false
        }
        return AST_Decl{
            kind = .Source,
            span = form.span,
            doc_lines = top_form.doc_lines,
            source_decl = source_decl,
        }, {}, true
    case:
        when !EXPERIMENTAL_DERIVATION {
            if head.text == "derive" {
                return decl, Compile_Error{message = "derive requires -define:KVIST_EXPERIMENTAL_DERIVATION=true", span = head.span}, false
            }
        }
        return decl, Compile_Error{message = fmt.tprintf("unsupported top-level form: %s", head.text), span = head.span}, false
    }
}

parse_decls :: proc(forms: []CST_Top_Form) -> (decls: [dynamic]AST_Decl, err: Compile_Error, ok: bool) {
    extensions: [dynamic]CST_Top_Form
    defer delete(extensions)
    library: string
    defer delete(library)
    callable_library: string
    defer delete(callable_library)
    for form in forms {
        head := decl_head_name(form.form)
        if is_extension_registration(head) {
            when !STATIC_PROTOCOLS {
                return decls, extension_required(form, head), false
            }
            append(&extensions, form)
            continue
        }
        callable_protocol := STATIC_PROTOCOLS && head == "def" && len(form.form.items) >= 3 &&
            extension_display_name(form.form.items[1].text) == "Callable" &&
            decl_head_name(form.form.items[len(form.form.items)-1]) == "experimental-protocol" &&
            installed_package_source(form.source_path, &callable_library, "kvist:protocols")
        user_method := false
        when STANDARD_PROTOCOLS {
            // Check after macro expansion as well as at the import boundary.
            // defprotocol has already lowered into ordinary def forms here.
            if (head == "def" || head == "def-") && len(form.form.items) >= 3 {
                value := decl_head_name(form.form.items[len(form.form.items)-1])
                switch value {
                case "experimental-operation", "experimental-protocol", "experimental-result":
                    if !callable_protocol && !core_protocol_source(form.source_path, &library) {
                        if issue := standard_protocol_declaration_error(form); issue.message != "" {
                            return decls, issue, false
                        }
                        user_method = value == "experimental-operation"
                    }
                }
            }
        }
        decl, err_decl, ok_decl := parse_decl(form)
        if !ok_decl {
            err_decl.source_path = form.source_path
            err_decl.source_file = form.source_file
            return decls, err_decl, false
        }
        when STANDARD_PROTOCOLS {
            if user_method {
                op := decl.const_decl.operation
                if op == nil || len(op.inputs) != 0 || op.receiver_index != 0 {
                    return decls, extension_error(form, "standard Kvist requires a value method with $Self first"), false
                }
                op.user_method = true
            }
        }
        if callable_protocol { decl.const_decl.callable_protocol = true }
        decl.source_path = form.source_path
        decl.source_file = form.source_file
        if decl.kind != .Ignored {
            append(&decls, decl)
        }
    }
    when STATIC_PROTOCOLS {
        if link_err, linked := link_extensions(decls[:], extensions[:]); !linked { return decls, link_err, false }
    }
    return decls, {}, true
}

parse_program :: proc(forms: []CST_Top_Form) -> (program: AST_Program, err: Compile_Error, ok: bool) {
    decls, err_decls, ok_decls := parse_decls(forms)
    if !ok_decls {
        return program, err_decls, false
    }
    program.decls = decls
    return program, {}, true
}
