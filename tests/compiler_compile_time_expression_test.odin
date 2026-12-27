package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

compile_time_form :: proc(t: ^testing.T, source: string) -> kvist.CST_Form {
    expr, err, ok := kvist.read_single_eval_form(source)
    testing.expect(t, ok, err.message)
    return expr
}

compile_time_helpers :: proc(t: ^testing.T, source: string) -> kvist.Build_Helpers {
    helpers: kvist.Build_Helpers
    forms, err, parsed := kvist.read_top_forms(source)
    if testing.expect(t, parsed, err.message) {
        for top in forms { helpers.procedures[top.form.items[1].text] = top }
    }
    return helpers
}

expect_compile_time_error :: proc(
    t: ^testing.T, source, message: string, helpers: ^kvist.Build_Helpers = nil,
    expected := kvist.Semantic_Value_Kind.Invalid,
) {
    expr := compile_time_form(t, source)
    _, err, ok := kvist.evaluate_compile_time_expression(helpers, expr, expected)
    testing.expect(t, !ok && strings.contains(err.message, message) && !strings.contains(err.message, "build-call"),
                   fmt.tprintf("%s: expected %s, got %s", source, message, err.message))
}

@(test)
compile_time_scalars_check_types_and_only_execute_selected_branches :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    for source in ([]string{
        "0x2a", "(+ 3 (* 3 13))", "(if true 42 (/ 1 0))",
        "(let [a: int 7 b (* a 6)] (if (= a 7) b 2147483648))",
        "(if (and true (or true (= (% 4 0) 2))) 42 -1)",
    }) {
        value, err, ok := kvist.evaluate_compile_time_expression(nil, compile_time_form(t, source), .Int)
        testing.expect(t, ok && value.kind == .Int && value.int_value == 42, fmt.tprintf("%s: %s", source, err.message))
    }
    for source in ([]string{"false", "(and false (= (/ 1 0) 1))", "(not (< -2 0))"}) {
        value, err, ok := kvist.evaluate_compile_time_expression(nil, compile_time_form(t, source), .Invalid)
        testing.expect(t, ok && value.kind == .Bool && !value.bool_value, err.message)
    }
    for source in ([]string{`"Å\n"`, `(if true "Å\n" "")`}) {
        value, err, ok := kvist.evaluate_compile_time_expression(nil, compile_time_form(t, source), .String)
        testing.expect(t, ok && value.kind == .String && value.owns_string && value.string_value == "Å\n", err.message)
    }

    for source in ([]string{"true", "9223372036854775808", "1.5", "unknown", "(* unknown 2)", "(if true 3 false)"}) {
        expect_compile_time_error(t, source, "expected a compile-time int", expected = .Int)
    }
    expect_compile_time_error(t, "unknown", "unknown compile-time symbol unknown")
    expect_compile_time_error(t, "9223372036854775808", "out-of-range integer literal")
    expect_compile_time_error(t, "(+ 1 2)", "expected a compile-time bool", expected = .Bool)
    expect_compile_time_error(t, "(if true 1 (read-file \"no\"))", "unsupported call to read-file")
    expect_compile_time_error(t, "(let [x 1] (set! x 2))", "unsupported call to set!")
    expect_compile_time_error(t, "(% 1 0)", "remainder by zero")
    expect_compile_time_error(t, "(let [unused (/ 1 0)] 3)", "division by zero")
    when size_of(int) == 8 {
        expect_compile_time_error(t, "(+ 9223372036854775807 1)", "integer overflow")
        for source in ([]string{"2147483648", "(> (* 46341 46341) 0)", "(+ 2147483647 1 -1)"}) {
            expect_compile_time_error(t, source, "wider than 32 bits")
        }
    }
    deep := fmt.tprintf("%s1%s", strings.repeat("(- ", 65), strings.repeat(")", 65))
    expect_compile_time_error(t, deep, "excessive expression")
}

@(test)
compile_time_calls_check_dependencies_and_copy_borrowed_strings :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    helpers := compile_time_helpers(t, `
(defn answer [] -> int (add-one 41))
(defn add-one [x: int] -> int (+ x 1))
(defn normalize [s: string] -> string (text.trim_space (text.to_lower s)))
(defn div [x: int] -> int (/ 4 x))
(defn loop-a [] -> int (loop-b))
(defn loop-b [] -> int (loop-a))`)
    helpers.string_imports["text"] = true
    first, err, ok := kvist.evaluate_compile_time_expression(&helpers, compile_time_form(t, `(normalize "  ÆØÅ  ")`), .Invalid)
    testing.expect(t, ok && first.kind == .String && first.owns_string, err.message)
    second, other_err, valid := kvist.evaluate_compile_time_expression(&helpers, compile_time_form(t, "(answer)"), .Invalid)
    testing.expect(t, valid && second.kind == .Int && second.int_value == 42, other_err.message)
    expect_compile_time_error(t, "(add-one false)", "ill-typed", &helpers)
    expect_compile_time_error(t, "(loop-a)", "cyclic compile-time call: loop-a -> loop-b -> loop-a", &helpers)
    expect_compile_time_error(t, "(div 0)", "division by zero in div", &helpers)
    expect_compile_time_error(t, "(let [text 3] (text.to_lower \"x\"))", "ill-typed", &helpers)
    expect_compile_time_error(t, "(if true 2 (no-such-fn 2))", "unsupported call to no-such-fn", &helpers)
    kvist.build_helpers_delete(&helpers)
    testing.expect_value(t, first.string_value, "æøå")
}

@(test)
compile_time_calls_recheck_package_visibility_on_cache_hits :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    helpers := compile_time_helpers(t, "(defn- lib__private [] -> int 42)")
    defer kvist.build_helpers_delete(&helpers)
    helpers.procedures["lib__private"].form.items[1].source_text = "private"
    trusted := compile_time_form(t, "(lib__private)")
    trusted.items[0].source_text = "private"
    value, err, ok := kvist.evaluate_compile_time_expression(&helpers, trusted, .Int)
    testing.expect(t, ok && value.int_value == 42, err.message)
    expect_compile_time_error(t, "(lib__private)", "unsupported call to lib.private", &helpers)
}

@(test)
compile_time_macro_helpers_accept_values_and_never_execute_syntax_bindings :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    helpers := compile_time_helpers(t, `
(defn calc [x: int] -> int (* x 2))
(defn always [] -> int 42)
(defn identity-int [x: int] -> int x)`)
    defer kvist.build_helpers_delete(&helpers)
    call := compile_time_form(t, "(calc n)")
    bindings := []kvist.Macro_Binding{{name = "n", value = kvist.macro_int_value(21)}}
    value, err, ok := kvist.macro_call_helper(&helpers, call, nil, bindings)
    testing.expect(t, ok && value.int_value == 42, err.message)
    zero, zero_err, accepted := kvist.macro_call_helper(&helpers, compile_time_form(t, "(always)"), nil, nil)
    testing.expect(t, accepted && zero.int_value == 42, zero_err.message)
    for source in ([]string{"(+ 20 1)", `(read-file "no")`, "9223372036854775808", "1.0"}) {
        bindings[0].value = kvist.macro_form_value(compile_time_form(t, source))
        _, failure, evaluated := kvist.macro_call_helper(&helpers, call, nil, bindings)
        testing.expect(t, !evaluated && strings.has_prefix(failure.message, "compile-time call: calc argument 1 must be int"), failure.message)
    }
    for example in ([][2]string{
        {"(calc missing)", "unknown macro symbol: missing"},
        {"(calc 18446744073709551617)", "calc argument 1 must be int"},
        {"(calc)", "calc expects 1 arguments, got 0"},
        {"(unknown 1)", "unsupported call to unknown"},
    }) {
        _, failure, evaluated := kvist.macro_call_helper(&helpers, compile_time_form(t, example[0]), nil, nil)
        testing.expect(t, !evaluated && strings.contains(failure.message, example[1]) && !strings.contains(failure.message, "build-call"), failure.message)
    }
    when size_of(int) == 8 {
        _, failure, evaluated := kvist.macro_call_helper(&helpers, compile_time_form(t, "(identity-int 2147483648)"), nil, nil)
        testing.expect(t, !evaluated && strings.contains(failure.message, "wider than 32 bits") && !helpers.needs_wide_int, failure.message)
    }
}

@(test)
compile_time_case_evaluates_the_subject_once_and_skips_later_branches :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    helpers := compile_time_helpers(t, `
(defn manual-phase [status: string] -> string
  (case status "open" "ready" "in-progress" "active" "done" "closed" ""))
(defn classify [n: int] -> string
  (manual-phase (case (+ n 1) 1 "open" 2 "in-progress" 3 "done" "other")))`)
    defer kvist.build_helpers_delete(&helpers)
    for phase, i in ([]string{"ready", "active", "closed", ""}) {
        signal := compile_time_form(t, fmt.tprintf("(classify %d)", i))
        value, err, ok := kvist.evaluate_compile_time_expression(&helpers, signal, .String)
        testing.expect(t, ok && value.kind == .String && value.string_value == phase, err.message)
    }
    for source in ([]string{
        "(case 3 3 42 3 (/ 1 0) (% 4 0))",
        "(case (if true 1 2) 2 (/ 1 0) 1 (case true true 42 0) 0)",
        "(let [kvist_case 1 x 42] (case kvist_case 1 x 0))",
        "(+ 1 (case 2 3 (/ 1 0) (let [y 41] y)))",
    }) {
        value, err, ok := kvist.evaluate_compile_time_expression(&helpers, compile_time_form(t, source), .Invalid)
        testing.expect(t, ok && value.kind == .Int && value.int_value == 42, fmt.tprintf("%s: %s", source, err.message))
    }
    // A second conversion would exceed the shared 1 MiB budget.
    helpers.string_imports["text"] = true
    large := strings.repeat("Z", kvist.BUILD_MAX_CASE_BYTES/2+1)
    single := compile_time_form(t, `(case (text.to_lower "") "a" 0 "b" 0 42)`)
    single.items[1].items[1].text = fmt.tprintf(`"%s"`, large)
    value, err, accepted := kvist.evaluate_compile_time_expression(&helpers, single, .Int)
    testing.expect(t, accepted && value.int_value == 42, err.message)
}

@(test)
compile_time_case_checks_all_arms_and_rejects_shadowing :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    expect_compile_time_error(t, "(case 1 1 42)", "case expects subject, clause/body pairs, and default")
    expect_compile_time_error(t, "(case 1 (int x) x 0)", "only scalar value clauses")
    expect_compile_time_error(t, "(case 1 1 42 2 (read-file \"x\") 1)", "unsupported call to read-file")
    expect_compile_time_error(t, "(case 1 1 42 2 3 true)", "ill-typed")
    expect_compile_time_error(t, "(case 1 1 42 true 3 0)", "ill-typed")
    expect_compile_time_error(t, "(case 1 1 (/ 1 0) 2 3 0)", "division by zero")
    expect_compile_time_error(t, fmt.tprintf("(case 1 %s0)", strings.repeat("1 42 ", 64)), "excessive expression")
    expect_compile_time_error(t, "(let [case 1] (case 1 1 42 0))", "ill-typed")
    shadow := compile_time_helpers(t, "(defn case [x: int] -> int 42)")
    defer kvist.build_helpers_delete(&shadow)
    expect_compile_time_error(t, "(case 1 1 42 0)", "shadowed compile-time case", &shadow)
    local := kvist.Build_Helpers{case_shadowed = true}
    expect_compile_time_error(t, "(case 1 1 42 0)", "shadowed compile-time case", &local)
}
