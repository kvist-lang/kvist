package tests

import "base:runtime"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Pin a private counter to make both references and distinct identities
// visible without relying on execution order across concurrent tests.
check_auto_expansion :: proc(t: ^testing.T, source, expression, expected: string) {
    previous := kvist.program_gensym_counter
    counter := 0
    kvist.program_gensym_counter = &counter
    defer kvist.program_gensym_counter = previous
    result, err, ok := kvist.macroexpand_eval_source_with_map(source, expression)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    testing.expect_value(t, strings.trim_space(result.output), expected)
}

@(test)
macro_hygiene_is_opt_in_and_preserves_callers :: proc(t: ^testing.T) {
    source := `(package main)
(defmacro probe [input & body]
  (quasiquote [value# value#: value#.field other# (unquote input) (splice body)
               (quote value#) :value# "value#" .value# lib.value#]))`
    when kvist.EXPERIMENTAL_HYGIENE {
        check_auto_expansion(t, source, "(probe value# value# :x)",
            `[__kvist_auto_1_value __kvist_auto_1_value: __kvist_auto_1_value.field __kvist_auto_2_other value# value# :x (quote value#) :value# "value#" .value# lib.value#]`)
    } else {
        check_auto_expansion(t, source, "(probe value# value# :x)",
            `[value# value#: value#.field other# value# value# :x (quote value#) :value# "value#" .value# lib.value#]`)
    }
}

@(test)
macro_hygiene_assigns_ids_after_splices_and_respects_odin_names :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_HYGIENE { return }
    source := `(package main)
(defmacro plus [& xs]
  (quasiquote (let [value# 2] (+ value# (splice xs) (unquote (symbol "__kvist_auto_3_value"))))))`
    check_auto_expansion(t, source, "(plus __kvist_auto_1_value __kvist-auto-2-value)",
        "(let [__kvist_auto_4_value 2] (+ __kvist_auto_4_value __kvist_auto_1_value __kvist-auto-2-value __kvist_auto_3_value))")
}

@(test)
macro_hygiene_separates_nested_and_generated_templates :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_HYGIENE { return }
    source := `(package main)
(defmacro nest [x] (quasiquote [v# (unquote (quasiquote [v# (unquote x) v#])) v#]))
(defmacro outer [x] (quasiquote [v# (quasiquote [v# (unquote v#) (unquote (unquote x))]) v#]))
(defmacro install [name]
  (quasiquote (defmacro (unquote name) [x] (quasiquote (let [v# (unquote x)] (+ v# v#))))))
(install twice)`
    check_auto_expansion(t, source, "(nest v#)", "[__kvist_auto_2_v [__kvist_auto_1_v v# __kvist_auto_1_v] __kvist_auto_2_v]")
    check_auto_expansion(t, source, "(outer v#)", "[__kvist_auto_1_v (quasiquote [v# (unquote __kvist_auto_1_v) (unquote v#)]) __kvist_auto_1_v]")
    check_auto_expansion(t, source, "(+ (twice a) (twice b))",
        "(+ (let [__kvist_auto_1_v a] (+ __kvist_auto_1_v __kvist_auto_1_v)) (let [__kvist_auto_2_v b] (+ __kvist_auto_2_v __kvist_auto_2_v)))")
}

@(test)
macro_hygiene_keeps_explicit_gensym_and_intentional_bindings :: proc(t: ^testing.T) {
    source := `(package main)
(defmacro bind [x] (let [tmp (gensym "tmp")]
  (quasiquote (let [(unquote x) 40 (unquote tmp) 2] (+ (unquote x) (unquote tmp))))))`
    check_auto_expansion(t, source, "(bind value)", "(let [value 40 tmp_1 2] (+ value tmp_1))")
}

@(test)
macro_hygiene_separates_definition_and_evaluation_scopes :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, parsed := kvist.read_top_forms(`(defmacro invoke [helper lib]
        (quasiquote [(helper (unquote helper)) (lib.twice (unquote lib))
                     (quote helper) (zero (unquote helper))]))`)
    testing.expect(t, parsed)
    if !parsed do return

    index := kvist.index_rewrite_locals({"helper", "invoke"})
    aliases := []kvist.Alias_Prefix{{alias = "lib", prefix = "nested"}}
    rewritten, _, ok := kvist.rewrite_package_top_form(forms[0], &index, nil, aliases, "pkg")
    testing.expect(t, ok)
    if !ok do return
    actual := kvist.macro_form_text(rewritten.form.items[3].items[1])
    when kvist.EXPERIMENTAL_HYGIENE {
        testing.expect_value(t, actual, "[(pkg__helper (unquote helper)) (nested__twice (unquote lib)) (quote helper) (zero (unquote helper))]")
    } else {
        testing.expect_value(t, actual, "[(helper (unquote helper)) (lib.twice (unquote lib)) (quote helper) (zero (unquote helper))]")
    }
}

@(test)
macro_hygiene_resolves_library_and_caller_helpers_independently :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_HYGIENE { return }
    path, ok_path := repo_temp_test_path("experiments/macro-hygiene/main.kvist")
    testing.expect_value(t, ok_path, true)
    if !ok_path { return }
    defer delete(path)
    first, err, ok := kvist.compile_path(path)
    defer delete(first)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    testing.expect_value(t, strings.contains(first, "lib__helper(value)"), true)
    testing.expect_value(t, strings.contains(first, " + (helper(value))"), true)
    for fragment in ([]string{
        "lib__helper(helper(1))",
        "(lib__helper(1)) + (facade__helper(1))",
        "lib__count(3)",
        "helper := lib__helper(1)",
        "helper := lib__helper(2)",
        "return (helper) + (5)",
        "add_three :: proc(helper: int)",
        "for helper in ([2]int{lib__helper(1), 1})",
    }) {
        testing.expect(t, strings.contains(first, fragment), fragment)
    }
    testing.expect_value(t, strings.contains(first, "_row.amount"), true)
    testing.expect_value(t, strings.contains(first, "value#"), false)
    again, again_err, again_ok := kvist.compile_path(path)
    defer delete(again)
    defer kvist.compile_error_delete(&again_err)
    testing.expect_value(t, again_ok, true)
    testing.expect_value(t, again, first)
}
