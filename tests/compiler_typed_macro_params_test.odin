package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
macro_parameter_kinds_survive_cloning_and_follow_the_build_flag :: proc(t: ^testing.T) {
    form, _, parsed := kvist.read_single_eval_form(
        `(defmacro- emit "doc" [user-id: Symbol T: Type x: Form value: int flag: bool text: string raw #form y & body] y)`,
    )
    if !testing.expect(t, parsed) { return }
    defer kvist.delete_borrowed_cst_form(&form)
    decl, _, ok := kvist.parse_user_macro_decl({form = form})
    if !testing.expect(t, ok) { return }
    clone := kvist.clone_user_macro(decl)
    kvist.delete_user_macro(&decl)
    defer kvist.delete_user_macro(&clone)
    testing.expect_value(t, kvist.macro_has_typed_params(clone.params), kvist.EXPERIMENTAL_TYPED_MACROS)
    testing.expect_value(t, clone.params.rest_name, "body")
    when kvist.EXPERIMENTAL_TYPED_MACROS {
        names := []string{"user-id", "T", "x", "value", "flag", "text", "raw", "y"}
        kinds := []kvist.Macro_Param_Kind{.Symbol, .Type, .Form, .Int, .Bool, .String, .Raw_Form, .Untyped}
        if !testing.expect(t, len(clone.params.names) == len(names) && len(clone.params.kinds) == len(kinds)) { return }
        for name, i in names {
            testing.expect_value(t, clone.params.names[i], name)
            testing.expect_value(t, clone.params.kinds[i], kinds[i])
        }
    }
}

@(test)
macro_typed_parameters_preserve_syntax_and_forward_values :: proc(t: ^testing.T) {
    source := `(package main)
(defmacro raw [x #form] (source x))
(defmacro old [] (raw (+ 1 2)))`
    check_auto_expansion(t, source, "(old)", `"(+ 1 2)"`)
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    typed := `(package main)
(defmacro emit [flag: bool x: int s: string name: Symbol expr: Form & body]
  (quasiquote [(unquote flag) (unquote x) (unquote s) (unquote name) (unquote expr) (splice body)]))
(defmacro scalar [x : int] x)
(defmacro pass [x] (scalar x))
(defmacro shadow [x: int] (let [x 22] (scalar x)))
(defmacro call [s: string flag: bool] (emit flag (+ 20 22) s (symbol "item") (read-file "path")))
(defmacro capture [x: Form] (source x))
(defmacro captured [] (capture (error "no")))
(defmacro pass-scalar [x: int] (capture x))`
    for pair in ([][2]string{
        {`(emit false (+ 10 11) "abc" foo (read-number) z w)`, `[false 21 "abc" foo (read-number) z w]`},
        {`(call "q" true)`, `[true 42 "q" item (read-file "path")]`},
        {"(pass (+ 10 11))", "21"},
        {"(shadow 9)", "22"},
        {"(captured)", `"(error \"no\")"`},
        {"(pass-scalar 42)", `"42"`},
    }) {
        check_auto_expansion(t, typed, pair[0], pair[1])
    }
}

@(test)
macro_typed_parameters_reject_malformed_annotations_and_wrong_arguments :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    for pair in ([][2]string{
        {"x:", "missing its type"},
        {"x: f64", "parameter type must be"},
        {"x: int #form", "cannot combine"},
        {"x: int & rest: Form", "rest parameters"},
        {"x: int & rest:", "rest parameters"},
        {"x:: int", "invalid typed macro parameter name"},
        {"x #form #form", "#form follows"},
    }) {
        source := fmt.tprintf("(package main) (defmacro bad [%s] 1)", pair[0])
        _, err, ok := kvist.macroexpand_eval_source_with_map(source, "(bad)")
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, pair[1]), err.message)
    }
    source := `(package main)
(defmacro put [s: string x: int] x)
(defmacro forward [x: Form] (put "string" x))
(defmacro named [name: Symbol] name)
(defmacro typed [T: Type] T)
(defmacro nested [x: bool] (put "string" x))
(defmacro wrong [] (named (quote :key)))`
    for pair in ([][2]string{
        {`(put "ok" true)`, "put argument x"},
        {`(put "ok" 1.5)`, "compile-time int"},
        {`(put 1 2)`, "compile-time string"},
        {"(typed [int])", "Type argument"},
        {"(named (foo))", "Symbol argument"},
        {`(forward (read-file "secret"))`, "compile-time int"},
        {"(nested false)", "put argument x"},
        {"(wrong)", "Symbol argument"},
    }) {
        _, err, ok := kvist.macroexpand_eval_source_with_map(source, pair[0])
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, pair[1]), err.message)
        if pair[0] == `(put "ok" true)` || strings.has_prefix(pair[0], "(forward ") {
            testing.expect_value(t, err.span.source, kvist.Source_Kind.Eval)
            testing.expect_value(t, err.span.start, 10 if strings.has_prefix(pair[0], "(put ") else 9)
        }
    }
}

@(test)
macro_typed_parameters_shadow_imported_helpers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    dir, err := os.make_directory_temp("", "kvist-typed-params-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    for file in ([][2]string{
        {main, `(package app) (import ops "lib")`},
        {fmt.tprintf("%s/lib/lib.kvist", dir), `(package lib)
(defn- label [] -> int 9)
(defmacro choose [label: int expr: Form] (quasiquote (+ (unquote label) (unquote expr))))`},
    }) {
        if !testing.expect(t, os.write_entire_file_from_string(file[0], file[1]) == nil) { return }
    }
    result, issue, ok := kvist.macroexpand_eval_path_with_map(main, "(ops.choose (+ 1 2) 4)")
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok, issue.message)
    testing.expect_value(t, strings.trim_space(result.output), "(+ 3 4)")
}

@(test)
macro_typed_parameters_work_in_retained_repl_definitions :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    session := "(defmacro as-value [x: int] x)"
    for query in ([]string{"(as-value (+ 20 22))", "(as-value true)", "(as-value 7)"}) {
        plan: kvist.Repl_Execution_Plan
        result, err, ok := kvist.compile_eval_path_with_map(
            "examples/collections/higher-order.kvist", query,
            repl_generation = true, repl_session_source = session,
            repl_context_cache_key = "typed-parameter-repl",
            repl_execution_plan = &plan,
        )
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        defer kvist.compile_error_delete(&err)
        defer kvist.repl_execution_plan_delete(&plan)
        if query == "(as-value true)" {
            testing.expect(t, !ok && strings.contains(err.message, "compile-time int"), err.message)
        } else {
            testing.expect(t, ok && plan.encoded != "", err.message)
            testing.expect_value(t, plan.result_abi, "value:int")
        }
    }
}

@(test)
macro_typed_parameters_bind_only_names_for_editor_references :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    form, _, parsed := kvist.read_single_eval_form("[x: int y : Form z #form & body]")
    if !testing.expect(t, parsed) { return }
    defer kvist.delete_borrowed_cst_form(&form)
    file := kvist.Reference_File{path = "params.kvist"}
    index := kvist.Reference_Index{file = &file}
    defer delete(index.bindings)
    defer delete(index.occurrences)
    kvist.reference_walk_params(&index, form, true)
    if !testing.expect_value(t, len(index.bindings), 4) { return }
    for name, i in ([]string{"x", "y", "z", "body"}) {
        testing.expect_value(t, index.bindings[i].name, name)
    }
}
