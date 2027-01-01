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

@(test)
macro_hygiene_checks_deferred_aliases_after_snapshot_reuse :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, parsed := kvist.read_top_forms(`(defmacro field [target]
        (quasiquote (let [(unquote target) 42] lib.hidden)))`)
    if !testing.expect(t, parsed) { return }
    index := kvist.index_rewrite_locals({"field"})
    aliases := []kvist.Alias_Prefix{{alias = "lib", prefix = "library", raw_prefix = "library"}}
    definition, err, ok := kvist.rewrite_package_top_form(forms[0], &index, nil, aliases, "pkg")
    when !kvist.EXPERIMENTAL_HYGIENE {
        testing.expect(t, !ok && strings.contains(err.message, "member is private or undefined"))
        return
    }
    if !testing.expect(t, ok, err.message) { return }
    template := definition.form.items[3].items[1]
    writer := kvist.Cache_Writer{}
    kvist.import_write_form(&writer, template)
    reader := kvist.Cache_Reader{data = writer.data[:]}
    restored: kvist.CST_Form
    if !testing.expect(t, kvist.import_read_form(&reader, &restored)) { return }
    for tree in ([]kvist.CST_Form{template, restored}) {
        for target in ([]string{"lib", "other", "lib"}) {
            params := []kvist.Macro_Binding{{name = "target", value = kvist.macro_form_value({kind = .Symbol, text = target})}}
            output, failure, expanded := kvist.macro_quasiquote_form(tree, nil, params)
            if target == "lib" {
                testing.expect(t, expanded, failure.message)
                testing.expect_value(t, kvist.macro_form_text(output), "(let [lib 42] lib.hidden)")
                testing.expect(t, !output.items[2].pending_template_member)
            } else {
                testing.expect(t, !expanded)
                testing.expect_value(t, failure.message, "source package member is private or undefined: lib.hidden")
            }
        }
    }
}

@(test)
macro_hygiene_interpolated_lets_preserve_declaration_order :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_HYGIENE { return }
    path, ok_path := repo_temp_test_path("experiments/macro-hygiene/main.kvist")
    if !testing.expect(t, ok_path) { return }
    defer delete(path)
    code, err, ok := kvist.compile_path(path)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for fragment in ([]string{
        "helper := lib__helper(1)",
        "return (helper) + (1)",
        "return (helper) + (3)",
        "add_five :: proc(helper: int)",
        "for helper in ([2]int{1, 2})",
        "return invoke(3)",
        "return lib.invoke",
        "return lib.amount",
        "return (helper) + (facade__helper(2))",
    }) {
        testing.expect(t, strings.contains(code, fragment), fragment)
    }
    testing.expect(t, !strings.contains(code, "return (lib__helper) +"))
}

@(test)
macro_hygiene_derived_binding_uses_the_callers_field_name :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_HYGIENE || !kvist.EXPERIMENTAL_DERIVATION { return }
    path, ok_path := repo_temp_test_path("experiments/macro-hygiene/derivation/main.kvist")
    if !testing.expect(t, ok_path) { return }
    defer delete(path)
    code, err, ok := kvist.compile_path(path)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(code, "amount := gen__amount(row.amount)"))
    testing.expect(t, strings.contains(code, "extra := (amount) + (1)"))
    testing.expect(t, strings.contains(code, "return (amount) + (extra)"))
}

@(test)
macro_templates_resolve_runtime_members_separately_from_evaluator_helpers :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, parsed := kvist.read_top_forms(`(defmacro invoke [x]
        (quasiquote [(text (unquote x)) (count (unquote (count x)))
                     (quote text) (unquote (text x))]))`)
    if !testing.expect(t, parsed) { return }
    index := kvist.index_rewrite_locals({"text", "count", "invoke"})
    rewritten, err, ok := kvist.rewrite_package_top_form(forms[0], &index, nil, nil, "pkg")
    if !testing.expect(t, ok, err.message) { return }
    actual := kvist.macro_form_text(rewritten.form.items[3].items[1])
    testing.expect_value(t, actual, "[(pkg__text (unquote x)) (pkg__count (unquote (count x))) (quote text) (unquote (text x))]")
}
