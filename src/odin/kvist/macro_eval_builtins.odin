package kvist

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "base:runtime"

// Separate builtin families keep unrelated local values off recursive evaluator
// frames. The nesting limit remains shared through macro_eval_expr.

macro_eval_control_builtin :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    head := form.items[0]
    switch head.text {
    case "quote":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "quote expects one form", span = form.span}, false
        }
        return macro_form_value(form.items[1]), Compile_Error{}, true
    case "quasiquote":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "quasiquote expects one form", span = form.span}, false
        }
        quoted, err_quoted, ok_quoted := macro_quasiquote_form(form.items[1], macros, bindings)
        if !ok_quoted {
            return Macro_Value{}, err_quoted, false
        }
        return macro_owned_form_value(quoted), Compile_Error{}, true
    case "do":
        return macro_eval_sequence(form.items[1:], macros, bindings)
    case "not":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "not expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        truthy := macro_truthy(value)
        macro_value_delete_backing(&value)
        return macro_bool_value(!truthy), Compile_Error{}, true
    case "and":
        for arg in form.items[1:] {
            value, err_value, ok_value := macro_eval_expr(arg, macros, bindings)
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            truthy := macro_truthy(value)
            macro_value_delete_backing(&value)
            if !truthy {
                return macro_bool_value(false), Compile_Error{}, true
            }
        }
        return macro_bool_value(true), Compile_Error{}, true
    case "or":
        for arg in form.items[1:] {
            value, err_value, ok_value := macro_eval_expr(arg, macros, bindings)
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            truthy := macro_truthy(value)
            macro_value_delete_backing(&value)
            if truthy {
                return macro_bool_value(true), Compile_Error{}, true
            }
        }
        return macro_bool_value(false), Compile_Error{}, true
    case "if":
        if len(form.items) != 4 {
            return Macro_Value{}, Compile_Error{message = "if expects condition, then, and else", span = form.span}, false
        }
        cond_value, err_cond, ok_cond := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_cond {
            return Macro_Value{}, err_cond, false
        }
        cond_truthy := macro_truthy(cond_value)
        macro_value_delete_backing(&cond_value)
        if cond_truthy {
            return macro_eval_expr(form.items[2], macros, bindings)
        }
        return macro_eval_expr(form.items[3], macros, bindings)
    case "cond":
        if len(form.items) < 3 {
            return Macro_Value{}, Compile_Error{message = "cond expects at least one clause", span = form.span}, false
        }
        if (len(form.items)-1)%2 != 0 {
            return Macro_Value{}, Compile_Error{message = "cond expects test/body pairs", span = form.span}, false
        }
        i := 1
        for i < len(form.items) {
            test_form := form.items[i]
            if test_form.kind == .Keyword && test_form.text == ":else" {
                if i+2 < len(form.items) {
                    return Macro_Value{}, Compile_Error{message = "cond :else must be the final clause", span = test_form.span}, false
                }
                return macro_eval_expr(form.items[i+1], macros, bindings)
            }
            test_value, err_test, ok_test := macro_eval_expr(test_form, macros, bindings)
            if !ok_test {
                return Macro_Value{}, err_test, false
            }
            truthy := macro_truthy(test_value)
            macro_value_delete_backing(&test_value)
            if truthy {
                return macro_eval_expr(form.items[i+1], macros, bindings)
            }
            i += 2
        }
        return macro_nil_value(), Compile_Error{}, true
    case "let":
        if len(form.items) < 3 || form.items[1].kind != .Vector {
            return Macro_Value{}, Compile_Error{message = "macro let expects binding vector and body", span = form.span}, false
        }
        local: [dynamic]Macro_Binding
        defer delete(local)
        for binding in bindings {
            append(&local, binding)
        }
        local_owned_start := len(local)
        binding_form := form.items[1]
        if len(binding_form.items)%2 != 0 {
            return Macro_Value{}, Compile_Error{message = "macro let expects [name value ...] bindings", span = binding_form.span}, false
        }
        i := 0
        for i < len(binding_form.items) {
            name_form := binding_form.items[i]
            if name_form.kind != .Symbol {
                return Macro_Value{}, Compile_Error{message = "macro let binding name must be a symbol", span = name_form.span}, false
            }
            value, err_value, ok_value := macro_eval_expr(binding_form.items[i+1], macros, local[:])
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            append(&local, Macro_Binding{name = name_form.text, value = value})
            i += 2
        }
        value, err_value, ok_value := macro_eval_sequence(form.items[2:], macros, local[:])
        for idx in local_owned_start ..< len(local) {
            macro_value_delete_backing(&local[idx].value)
        }
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        return value, Compile_Error{}, true
    }
    return Macro_Value{}, Compile_Error{message = "unknown macro builtin", span = form.span}, false
}

macro_eval_construct_builtin :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    head := form.items[0]
    switch head.text {
    case "list":
        return macro_eval_list_builder(.List, form, macros, bindings)
    case "vector":
        return macro_eval_list_builder(.Vector, form, macros, bindings)
    case "brace":
        return macro_eval_list_builder(.Brace, form, macros, bindings)
    case "concat", "forms":
        out: [dynamic]CST_Form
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
                append(&out, item)
            }
            delete(forms)
            macro_value_delete_backing(&value)
        }
        result := macro_owned_forms_value(out[:])
        delete(out)
        return result, Compile_Error{}, true
    }
    return Macro_Value{}, Compile_Error{message = "unknown macro builtin", span = form.span}, false
}

// Top-level macro arguments arrive as syntax. Index literals supplied
// by a caller must work just like integer values computed by the macro.
macro_index_value :: proc(value: Macro_Value) -> (int, bool) {
    if value.kind == .Int { return value.int_value, true }
    if value.kind == .Form && value.form.kind == .Number {
        return repl_plan_parse_int(value.form.text)
    }
    return 0, false
}

macro_eval_access_builtin :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    head := form.items[0]
    switch head.text {
    case "first":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "first expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        forms, err_forms, ok_forms := macro_list_from_value(value, form.items[1].span)
        if !ok_forms {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_forms, false
        }
        if len(forms) == 0 {
            macro_value_delete_backing(&value)
            return macro_nil_value(), Compile_Error{}, true
        }
        result := macro_owned_form_value(clone_cst_form(forms[0]))
        macro_value_delete_backing(&value)
        return result, Compile_Error{}, true
    case "rest":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "rest expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        forms, err_forms, ok_forms := macro_list_from_value(value, form.items[1].span)
        if !ok_forms {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_forms, false
        }
        if len(forms) <= 1 {
            macro_value_delete_backing(&value)
            return macro_forms_value(nil), Compile_Error{}, true
        }
        cloned := clone_cst_form_slice(forms[1:])
        result := macro_owned_forms_value(cloned[:])
        delete(cloned)
        macro_value_delete_backing(&value)
        return result, Compile_Error{}, true
    case "nth":
        if len(form.items) != 3 {
            return Macro_Value{}, Compile_Error{message = "nth expects sequence and index", span = form.span}, false
        }
        seq_form := form.items[1]
        index_form := form.items[2]
        seq_value, err_seq, ok_seq := macro_eval_expr(seq_form, macros, bindings)
        if !ok_seq {
            return Macro_Value{}, err_seq, false
        }
        forms, err_forms, ok_forms := macro_list_from_value(seq_value, seq_form.span)
        if !ok_forms {
            macro_value_delete_backing(&seq_value)
            return Macro_Value{}, err_forms, false
        }
        index_value, err_index, ok_index := macro_eval_expr(index_form, macros, bindings)
        if !ok_index {
            macro_value_delete_backing(&seq_value)
            return Macro_Value{}, err_index, false
        }
        defer macro_value_delete_backing(&index_value)
        index, index_ok := macro_index_value(index_value)
        if !index_ok {
            macro_value_delete_backing(&seq_value)
            return Macro_Value{}, Compile_Error{message = "nth index must be an integer", span = index_form.span}, false
        }
        if index < 0 || index >= len(forms) {
            macro_value_delete_backing(&seq_value)
            return macro_nil_value(), Compile_Error{}, true
        }
        result := macro_owned_form_value(clone_cst_form(forms[index]))
        macro_value_delete_backing(&seq_value)
        return result, Compile_Error{}, true
    case "count":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "count expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        #partial switch value.kind {
        case .Forms:
            return macro_int_value(len(value.forms)), Compile_Error{}, true
        case .Form:
            if value.form.kind == .List || value.form.kind == .Vector || value.form.kind == .Brace {
                return macro_int_value(len(value.form.items)), Compile_Error{}, true
            }
            return macro_int_value(1), Compile_Error{}, true
        case .String:
            return macro_int_value(len(value.string_value)), Compile_Error{}, true
        case .Nil:
            return macro_int_value(0), Compile_Error{}, true
        case:
            return macro_int_value(1), Compile_Error{}, true
        }
    case "slice":
        if len(form.items) != 3 && len(form.items) != 4 {
            return Macro_Value{}, Compile_Error{message = "slice expects sequence, start, and optional end", span = form.span}, false
        }
        seq_value, err_seq, ok_seq := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_seq {
            return Macro_Value{}, err_seq, false
        }
        start_value, err_start, ok_start := macro_eval_expr(form.items[2], macros, bindings)
        if !ok_start {
            macro_value_delete_backing(&seq_value)
            return Macro_Value{}, err_start, false
        }
        defer macro_value_delete_backing(&start_value)
        start, start_ok := macro_index_value(start_value)
        if !start_ok {
            macro_value_delete_backing(&seq_value)
            return Macro_Value{}, Compile_Error{message = "slice start must be an integer", span = form.items[2].span}, false
        }
        end := -1
        if len(form.items) == 4 {
            end_value, err_end, ok_end := macro_eval_expr(form.items[3], macros, bindings)
            if !ok_end {
                macro_value_delete_backing(&seq_value)
                return Macro_Value{}, err_end, false
            }
            defer macro_value_delete_backing(&end_value)
            stop, stop_ok := macro_index_value(end_value)
            if !stop_ok {
                macro_value_delete_backing(&seq_value)
                return Macro_Value{}, Compile_Error{message = "slice end must be an integer", span = form.items[3].span}, false
            }
            end = stop
        }
        if seq_value.kind == .String {
            result := macro_owned_string_value(macro_slice_string(seq_value.string_value, start, end))
            macro_value_delete_backing(&seq_value)
            return result, Compile_Error{}, true
        }
        forms, err_forms, ok_forms := macro_list_from_value(seq_value, form.items[1].span)
        if !ok_forms {
            macro_value_delete_backing(&seq_value)
            return Macro_Value{}, err_forms, false
        }
        sliced := macro_slice_forms(forms, start, end)
        cloned := clone_cst_form_slice(sliced)
        result := macro_owned_forms_value(cloned[:])
        delete(cloned)
        delete(sliced)
        macro_value_delete_backing(&seq_value)
        return result, Compile_Error{}, true
    case "form?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "form? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        return macro_bool_value(value.kind == .Form), Compile_Error{}, true
    case "vector?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "vector? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .Vector), Compile_Error{}, true
    case "brace?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "brace? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .Brace), Compile_Error{}, true
    case "list?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "list? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .List), Compile_Error{}, true
    case "symbol?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "symbol? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .Symbol), Compile_Error{}, true
    case "keyword?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "keyword? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .Keyword), Compile_Error{}, true
    case "string?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "string? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind == .String {
            return macro_bool_value(true), Compile_Error{}, true
        }
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .String || value.form.kind == .Regex), Compile_Error{}, true
    case "number?":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "number? expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        defer macro_value_delete_backing(&value)
        if value.kind == .Int {
            return macro_bool_value(true), Compile_Error{}, true
        }
        if value.kind == .Float {
            return macro_bool_value(true), Compile_Error{}, true
        }
        if value.kind != .Form {
            return macro_bool_value(false), Compile_Error{}, true
        }
        return macro_bool_value(value.form.kind == .Number), Compile_Error{}, true
    }
    return Macro_Value{}, Compile_Error{message = "unknown macro builtin", span = form.span}, false
}

macro_eval_text_builtin :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    head := form.items[0]
    switch head.text {
    case "str":
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        for arg in form.items[1:] {
            value, err_value, ok_value := macro_eval_expr(arg, macros, bindings)
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            text, err_text, ok_text := macro_value_to_string(value, arg.span)
            if !ok_text {
                macro_value_delete_backing(&value)
                return Macro_Value{}, err_text, false
            }
            strings.write_string(&builder, text)
            delete(text)
            macro_value_delete_backing(&value)
        }
        return macro_owned_string_value(strings.clone(strings.to_string(builder))), Compile_Error{}, true
    case "read-file":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "read-file expects one path argument", span = form.span}, false
        }
        path_value, err_path_value, ok_path_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_path_value {
            return Macro_Value{}, err_path_value, false
        }
        raw_path, err_raw_path, ok_raw_path := macro_value_to_string(path_value, form.items[1].span)
        if !ok_raw_path {
            macro_value_delete_backing(&path_value)
            return Macro_Value{}, err_raw_path, false
        }
        defer delete(raw_path)
        defer macro_value_delete_backing(&path_value)
        path, err_path, ok_path := macro_eval_read_file_path(raw_path, form.items[1].span)
        if !ok_path {
            return Macro_Value{}, err_path, false
        }
        defer delete(path)
        data, read_err := os.read_entire_file_from_path(path, context.allocator)
        if read_err != nil {
            return Macro_Value{}, Compile_Error{message = fmt.tprintf("compile-time read-file could not read file: %s", path), span = form.items[1].span}, false
        }
        record_macro_file_read(path, data)
        text := strings.clone(string(data))
        delete(data)
        return macro_owned_string_value(text), Compile_Error{}, true
    case "symbol":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "symbol expects one string argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        if value.kind != .String {
            macro_value_delete_backing(&value)
            return Macro_Value{}, Compile_Error{message = "symbol expects one string argument", span = form.items[1].span}, false
        }
        symbol_text := strings.clone(value.string_value)
        macro_value_delete_backing(&value)
        return macro_owned_form_value(CST_Form{kind = .Symbol, text = symbol_text, span = macro_generated_span(form.span)}), Compile_Error{}, true
    case "gensym":
        prefix := "__kvist_gensym"
        if len(form.items) > 2 {
            return Macro_Value{}, Compile_Error{message = "gensym expects zero or one string argument", span = form.span}, false
        }
        gensym_value := Macro_Value{}
        gensym_has_value := false
        if len(form.items) == 2 {
            value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            if value.kind != .String {
                macro_value_delete_backing(&value)
                return Macro_Value{}, Compile_Error{message = "gensym expects zero or one string argument", span = form.items[1].span}, false
            }
            gensym_value = value
            gensym_has_value = true
            prefix = value.string_value
        }
        gensym_text := strings.clone(fmt.tprintf("%s_%d", prefix, next_macro_gensym_id()))
        if gensym_has_value {
            macro_value_delete_backing(&gensym_value)
        }
        return macro_owned_form_value(CST_Form{
            kind = .Symbol,
            text = gensym_text,
            span = macro_generated_span(form.span),
        }), Compile_Error{}, true
    case "keyword":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "keyword expects one string argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        if value.kind != .String {
            macro_value_delete_backing(&value)
            return Macro_Value{}, Compile_Error{message = "keyword expects one string argument", span = form.items[1].span}, false
        }
        keyword_text := strings.clone(fmt.tprintf(":%s", value.string_value))
        macro_value_delete_backing(&value)
        return macro_owned_form_value(CST_Form{kind = .Keyword, text = keyword_text, span = macro_generated_span(form.span)}), Compile_Error{}, true
    case "name":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "name expects one symbol or keyword", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        single, err_single, ok_single := macro_value_to_form(value, form.items[1].span)
        if !ok_single {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_single, false
        }
        #partial switch single.kind {
        case .Symbol:
            // Package resolution can qualify even a bare symbol. Derive
            // names from its spelling while preserving the resolved form.
            spelling := single.source_text if single.source_text != "" else single.text
            result := macro_owned_string_value(strings.clone(macro_unqualified_symbol_name(spelling)))
            macro_value_delete_backing(&value)
            return result, Compile_Error{}, true
        case .Keyword:
            if len(single.text) > 0 && single.text[0] == ':' {
                result := macro_owned_string_value(strings.clone(single.text[1:]))
                macro_value_delete_backing(&value)
                return result, Compile_Error{}, true
            }
            result := macro_owned_string_value(strings.clone(single.text))
            macro_value_delete_backing(&value)
            return result, Compile_Error{}, true
        case:
            macro_value_delete_backing(&value)
            return Macro_Value{}, Compile_Error{message = "name expects one symbol or keyword", span = form.items[1].span}, false
        }
    case "source":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "source expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        single, err_single, ok_single := macro_value_to_form(value, form.items[1].span)
        if !ok_single {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_single, false
        }
        if planning_native_match() && single.kind == .Symbol && single.source_text != "" &&
           single.member_origin == .None && single.typed_declaration != 0 {
            spelling := single.source_text if strings.contains(single.source_text, ".") else display_head_name(single.text)
            result := macro_owned_string_value(strings.clone(spelling))
            macro_value_delete_backing(&value)
            return result, {}, true
        }
        result := macro_owned_string_value(macro_form_text(single))
        macro_value_delete_backing(&value)
        return result, Compile_Error{}, true
    case "macro-doc":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "macro-doc expects one symbol", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        single, err_single, ok_single := macro_value_to_form(value, form.items[1].span)
        if !ok_single {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_single, false
        }
        target := single
        if single.kind == .List &&
           len(single.items) == 2 &&
           single.items[0].kind == .Symbol &&
           single.items[0].text == "quote" {
            target = single.items[1]
        }
        if target.kind != .Symbol {
            macro_value_delete_backing(&value)
            return Macro_Value{}, Compile_Error{message = "macro-doc expects one symbol", span = form.items[1].span}, false
        }
        macro_decl, found_macro := find_user_macro(macros, target.text)
        if !found_macro || len(macro_decl.doc_lines) == 0 {
            macro_value_delete_backing(&value)
            return macro_nil_value(), Compile_Error{}, true
        }
        builder := strings.builder_make()
        defer strings.builder_destroy(&builder)
        for line, i in macro_decl.doc_lines {
            if i > 0 {
                strings.write_byte(&builder, '\n')
            }
            strings.write_string(&builder, symbols_clean_doc_line(line))
        }
        result := macro_owned_string_value(strings.clone(strings.to_string(builder)))
        macro_value_delete_backing(&value)
        return result, Compile_Error{}, true
    case "text":
        if len(form.items) != 2 {
            return Macro_Value{}, Compile_Error{message = "text expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        if value.kind == .String {
            result := macro_owned_string_value(strings.clone(value.string_value))
            macro_value_delete_backing(&value)
            return result, Compile_Error{}, true
        }
        if value.kind == .Int {
            result := macro_owned_string_value(strings.clone(macro_int_text(value.int_value)))
            macro_value_delete_backing(&value)
            return result, Compile_Error{}, true
        }
        if value.kind == .Float {
            result := macro_owned_string_value(strings.clone(macro_float_text(value.float_value)))
            macro_value_delete_backing(&value)
            return result, Compile_Error{}, true
        }
        if value.kind == .Bool {
            if value.bool_value {
                return macro_owned_string_value(strings.clone("true")), Compile_Error{}, true
            }
            return macro_owned_string_value(strings.clone("false")), Compile_Error{}, true
        }
        if value.kind == .Nil {
            return macro_owned_string_value(strings.clone("nil")), Compile_Error{}, true
        }
        if value.kind == .Form {
            #partial switch value.form.kind {
            case .String:
                result := macro_owned_string_value(unquote_string(value.form.text))
                macro_value_delete_backing(&value)
                return result, Compile_Error{}, true
            case .Regex:
                result := macro_owned_string_value(unquote_regex_literal(value.form.text))
                macro_value_delete_backing(&value)
                return result, Compile_Error{}, true
            case .Symbol:
                name := value.form.text
                if active_macro_lookup_index != nil && active_macro_lookup_index.in_core_function {
                    name = function_operand_name(value.form)
                }
                result := macro_owned_string_value(strings.clone(name))
                macro_value_delete_backing(&value)
                return result, Compile_Error{}, true
            case .Keyword:
                if len(value.form.text) > 0 && value.form.text[0] == ':' {
                    result := macro_owned_string_value(strings.clone(value.form.text[1:]))
                    macro_value_delete_backing(&value)
                    return result, Compile_Error{}, true
                }
                result := macro_owned_string_value(strings.clone(value.form.text))
                macro_value_delete_backing(&value)
                return result, Compile_Error{}, true
            case .Number, .Bool, .Nil:
                result := macro_owned_string_value(strings.clone(value.form.text))
                macro_value_delete_backing(&value)
                return result, Compile_Error{}, true
            case:
            }
        }
        macro_value_delete_backing(&value)
        return Macro_Value{}, Compile_Error{message = "text expects a scalar literal, symbol, or keyword", span = form.items[1].span}, false
    case "error":
        at_operand := len(form.items) == 3 && active_macro_lookup_index != nil && active_macro_lookup_index.in_core_function
        with_member := len(form.items) == 3 && (planning_native_match() || (EXPERIMENTAL_DERIVATION && active_derivation != nil) ||
                                                 (EXPERIMENTAL_TYPED_MACROS && active_typed_macro))
        if len(form.items) != 2 && !with_member && !at_operand {
            return Macro_Value{}, Compile_Error{message = "error expects one argument", span = form.span}, false
        }
        value, err_value, ok_value := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_value {
            return Macro_Value{}, err_value, false
        }
        message, err_message, ok_message := macro_value_to_string(value, form.items[1].span)
        if !ok_message {
            macro_value_delete_backing(&value)
            return Macro_Value{}, err_message, false
        }
        macro_value_delete_backing(&value)
        rejection := Compile_Error{message = message, span = macro_generated_span(form.items[1].span)}
        if with_member || at_operand {
            member, failure, ok := macro_eval_expr(form.items[2], macros, bindings)
            if !ok { return {}, failure, false }
            defer macro_value_delete_backing(&member)
            if at_operand && member.kind == .Form {
                rejection.span = member.form.span
                return {}, rejection, false
            }
            if member.kind != .Form || member.form.member_origin == .None {
                return {}, {message = "error location must come from struct-fields or enum-variants", span = rejection.span}, false
            }
            label := "field declared here" if member.form.member_origin == .Field else "enum variant declared here"
            declaration, found := typed_macro_origin(member.form)
            if !found {
                if active_derivation == nil {
                    return {}, {message = "invalid member declaration", span = rejection.span}, false
                }
                declaration = active_derivation.declaration
            }
            rejection.note = compile_note(label, declaration, member.form.span)
        }
        return {}, rejection, false
    }
    return Macro_Value{}, Compile_Error{message = "unknown macro builtin", span = form.span}, false
}

macro_eval_operators_builtin :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    head := form.items[0]
    switch head.text {
    case "+":
        int_sum := 0
        float_sum := 0.0
        all_int := true
        for item in form.items[1:] {
            value, err_value, ok_value := macro_eval_expr(item, macros, bindings)
            if !ok_value {
                return Macro_Value{}, err_value, false
            }
            if value.kind == .Int {
                int_sum += value.int_value
                float_sum += f64(value.int_value)
                macro_value_delete_backing(&value)
                continue
            }
            if value.kind == .Form && value.form.kind == .Number {
                parsed_int, ok_int := strconv.parse_int(value.form.text)
                if ok_int {
                    int_sum += parsed_int
                    float_sum += f64(parsed_int)
                    macro_value_delete_backing(&value)
                    continue
                }
            }
            number, ok_number := macro_value_number(value)
            macro_value_delete_backing(&value)
            if !ok_number {
                return Macro_Value{}, Compile_Error{message = "+ expects numeric arguments", span = item.span}, false
            }
            all_int = false
            float_sum += number
        }
        if all_int {
            return macro_int_value(int_sum), Compile_Error{}, true
        }
        return macro_float_value(float_sum), Compile_Error{}, true
    case "-":
        if len(form.items) < 2 {
            return Macro_Value{}, Compile_Error{message = "- expects at least one argument", span = form.span}, false
        }
        first, err_first, ok_first := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_first {
            return Macro_Value{}, err_first, false
        }
        result, ok_first_number := macro_value_number(first)
        if !ok_first_number {
            macro_value_delete_backing(&first)
            return Macro_Value{}, Compile_Error{message = "- expects numeric arguments", span = form.items[1].span}, false
        }
        all_int := true
        int_result := 0
        if first.kind == .Int {
            int_result = first.int_value
        } else if first.kind == .Form && first.form.kind == .Number {
            parsed_int, ok_int := strconv.parse_int(first.form.text)
            if ok_int {
                int_result = parsed_int
            } else {
                all_int = false
            }
        } else {
            all_int = false
        }
        macro_value_delete_backing(&first)
        if len(form.items) == 2 {
            result = -result
            int_result = -int_result
        } else {
            for item in form.items[2:] {
                value, err_value, ok_value := macro_eval_expr(item, macros, bindings)
                if !ok_value {
                    return Macro_Value{}, err_value, false
                }
                if all_int && value.kind == .Int {
                    int_result -= value.int_value
                    result -= f64(value.int_value)
                    macro_value_delete_backing(&value)
                    continue
                }
                if all_int && value.kind == .Form && value.form.kind == .Number {
                    parsed_int, ok_int := strconv.parse_int(value.form.text)
                    if ok_int {
                        int_result -= parsed_int
                        result -= f64(parsed_int)
                        macro_value_delete_backing(&value)
                        continue
                    }
                }
                number, ok_number := macro_value_number(value)
                macro_value_delete_backing(&value)
                if !ok_number {
                    return Macro_Value{}, Compile_Error{message = "- expects numeric arguments", span = item.span}, false
                }
                all_int = false
                result -= number
            }
        }
        if all_int {
            return macro_int_value(int_result), Compile_Error{}, true
        }
        return macro_float_value(result), Compile_Error{}, true
    case "=":
        if len(form.items) < 3 {
            return Macro_Value{}, Compile_Error{message = "= expects at least two arguments", span = form.span}, false
        }
        previous, err_previous, ok_previous := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_previous {
            return Macro_Value{}, err_previous, false
        }
        for item in form.items[2:] {
            current, err_current, ok_current := macro_eval_expr(item, macros, bindings)
            if !ok_current {
                macro_value_delete_backing(&previous)
                return Macro_Value{}, err_current, false
            }
            if !macro_value_equal(previous, current) {
                macro_value_delete_backing(&previous)
                macro_value_delete_backing(&current)
                return macro_bool_value(false), Compile_Error{}, true
            }
            macro_value_delete_backing(&previous)
            previous = current
        }
        macro_value_delete_backing(&previous)
        return macro_bool_value(true), Compile_Error{}, true
    case "<", "<=", ">", ">=":
        if len(form.items) < 3 {
            return Macro_Value{}, Compile_Error{message = fmt.tprintf("%s expects at least two arguments", head.text), span = form.span}, false
        }
        previous, err_previous, ok_previous := macro_eval_expr(form.items[1], macros, bindings)
        if !ok_previous {
            return Macro_Value{}, err_previous, false
        }
        previous_number, ok_previous_number := macro_value_number(previous)
        if !ok_previous_number {
            macro_value_delete_backing(&previous)
            return Macro_Value{}, Compile_Error{message = fmt.tprintf("%s expects numeric arguments", head.text), span = form.items[1].span}, false
        }
        macro_value_delete_backing(&previous)
        for item in form.items[2:] {
            current, err_current, ok_current := macro_eval_expr(item, macros, bindings)
            if !ok_current {
                return Macro_Value{}, err_current, false
            }
            current_number, ok_current_number := macro_value_number(current)
            if !ok_current_number {
                macro_value_delete_backing(&current)
                return Macro_Value{}, Compile_Error{message = fmt.tprintf("%s expects numeric arguments", head.text), span = item.span}, false
            }
            macro_value_delete_backing(&current)
            matched := false
            switch head.text {
            case "<":
                matched = previous_number < current_number
            case "<=":
                matched = previous_number <= current_number
            case ">":
                matched = previous_number > current_number
            case ">=":
                matched = previous_number >= current_number
            }
            if !matched {
                return macro_bool_value(false), Compile_Error{}, true
            }
            previous_number = current_number
        }
        return macro_bool_value(true), Compile_Error{}, true
    case "contains?":
        return macro_eval_contains_expr(form, macros, bindings)
    case "map", "filter", "some?", "every?":
        return macro_eval_sequence_helper(form, macros, bindings)
    case "reduce-right":
        return macro_eval_reduce_right(form, macros, bindings)
    case "partition":
        return macro_eval_partition(form, macros, bindings)
    }
    return Macro_Value{}, Compile_Error{message = "unknown macro builtin", span = form.span}, false
}
