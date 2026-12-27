package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
comptime_and_macro_calls_share_scalar_helpers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    source := `(package main)
(import str "kvist:str")
(defmacro tag [s: string] (normalize s))
(defmacro double-value [x: int] (* x 2))
(defmacro pick [test: bool a: Form b: Form] (if test a b))
(def default-tag (comptime (normalize "  ÅPEN  ")))
(defn normalize [s: string] -> string (str.lower (str.trim s)))
(defn combined [s: string] -> string (normalize s))
(defn answer [] -> int (double-value (+ 10 11)))
`
    code, err, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for part in ([]string{`"åpen"`, "return normalize(s)", "return 42"}) {
        testing.expect(t, strings.contains(code, part), part)
    }
    for example in ([][2]string{
        {`(tag "  ÅPEN  ")`, `"åpen"`},
        {`(comptime (normalize "  ÅPEN  "))`, `"åpen"`},
        {`(pick (= 1 1) (double-value (+ 10 11)) (comptime (/ 1 0)))`, "42"},
        {`(comptime (if false (/ 1 0) (+ 40 2)))`, "42"},
        {`(quote (comptime (/ 1 0)))`, `(quote (comptime (/ 1 0)))`},
    }) {
        result, failure, valid := kvist.macroexpand_eval_source_with_map(source, example[0])
        defer kvist.compile_error_delete(&failure)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        if testing.expect(t, valid, failure.message) {
            testing.expect_value(t, strings.trim_space(result.output), example[1])
        }
    }
}

@(test)
comptime_rejects_runtime_bindings_and_effects :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    for expr in ([]string{
        "(comptime)", "(comptime 1 2)", "(comptime (read-file \"dummy\"))",
        "(comptime x)", "(comptime (read-number))", "(double-value (read-number))",
        "(comptime (let [helper 4] (helper 3)))", "(comptime (x 3))", "(double-value (x 3))",
        "(comptime (if true 1 (read-number)))", "(comptime (/ 10 0))",
    }) {
        source := fmt.aprintf(`(package main)
(defmacro double-value [n: int] (* 2 n))
(defn x [n: int] -> int (+ 1 n))
(defn helper [n: int] -> int n)
(defn read-number [] -> int (read-int-from-device))
(defn broken [x: int] -> int %s)
`, expr)
        defer delete(source)
        code, err, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && (strings.contains(err.message, "compile-time") ||
            strings.contains(err.message, "comptime")), fmt.tprintf("%s: %s", expr, err.message))
    }
}

@(test)
comptime_remains_an_ordinary_name_when_disabled :: proc(t: ^testing.T) {
    when kvist.EXPERIMENTAL_TYPED_MACROS { return }
    code, err, ok := kvist.compile_source(`(package main)
(defn comptime [n: int] -> int (+ 1 n))
(defn call [] -> int (comptime 41))`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok && strings.contains(code, "return comptime(41)"), err.message)
}

@(test)
comptime_checks_core_string_operations_before_expansion :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    // Byte indices, including a multibyte character. Declare the helper
    // last so this test cannot rely on partially expanded declarations.
    code, err, ok := kvist.compile_source(`(package main)
(defn label [] -> string (comptime (strip "[Å]")))
(defn strip [s: string] -> string (slice s 1 (- (count s) 1)))
`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok && strings.contains(code, `return "Å"`), err.message)
}

@(test)
typed_macro_calls_keep_builtin_and_quoted_names_separate :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    source := `(package main)
(defn name [s: string] -> string "helper")
(defmacro inspect [x: Symbol] (name x))
(defmacro emit [s: string] (quasiquote (name (unquote s))))
`
    for pair in ([][2]string{
        {"(inspect label)", `"label"`},
        {`(emit "abc")`, `(name "abc")`},
        {`(comptime (name "abc"))`, `"helper"`},
    }) {
        result, err, ok := kvist.macroexpand_eval_source_with_map(source, pair[0])
        defer kvist.compile_error_delete(&err)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        if testing.expect(t, ok, err.message) {
            testing.expect_value(t, strings.trim_space(result.output), pair[1])
        }
    }
}

@(test)
comptime_recognizes_resolved_core_operations_through_imports :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    source := `(package main)
(import c "kvist:core")
(import s "kvist:str")
(defn part [x: string] -> string (if (empty? x) x (c.slice x 1)))
(defn size [] -> int (comptime (s.count (s.trim-prefix "!Ås" "!"))))
(defn tail [] -> string (comptime (part "!Ås")))
`
    code, issue, valid := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, valid, issue.message) { return }
    testing.expect(t, strings.contains(code, "return 3") && strings.contains(code, `return "Ås"`))
    for pair in ([][2]string{
        {`(comptime (c.count "Ås"))`, "3"},
        {`(comptime (c.empty? ""))`, "true"},
        {`(comptime (c.slice "Ås" 0 2))`, `"Å"`},
    }) {
        result, err, ok := kvist.macroexpand_eval_source_with_map(source, pair[0])
        defer kvist.compile_error_delete(&err)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        if testing.expect(t, ok, err.message) {
            testing.expect_value(t, strings.trim_space(result.output), pair[1])
        }
    }
}

@(test)
comptime_rejects_replacements_of_core_string_macros :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    for name in ([]string{"count", "empty?", "slice"}) {
        source := fmt.aprintf(`(package main)
(defmacro %s [x] 42)
(def n (comptime (%s "")))`, name, name)
        defer delete(source)
        code, err, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "compile-time"), name)
    }
}
