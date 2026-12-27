package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

check_build_int :: proc(t: ^testing.T, body, input, expected: string, success := true, arithmetic := false) {
    source := fmt.aprintf(`(package main)
(defstruct Row [n: int])
(defn calc [x: int] -> int %s)
(defmacro generate [T f arg]
  (let [answer (build-call calc arg)]
    (quasiquote (defn (unquote f) [] -> int (unquote answer)))))
`, body)
    defer delete(source)
    query := fmt.tprintf("(derive generate Row answer %s)", input)
    result, err, ok := kvist.macroexpand_eval_source_with_map(source, query)
    defer kvist.compile_error_delete(&err)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    if !testing.expect(t, ok == success, fmt.tprintf("%s for %s: %s %s", body, input, err.message, result.output)) { return }
    if ok {
        testing.expect_value(t, strings.trim_space(result.output), fmt.tprintf("(defn answer [] -> int %s)", expected))
    } else {
        testing.expect(t, strings.contains(err.message, expected), fmt.tprintf("%s: expected %s, got %s", body, expected, err.message))
        if arithmetic && testing.expect(t, err.note != nil, err.message) {
            testing.expect_value(t, err.note.message, "arithmetic expression evaluated here")
            testing.expect_value(t, err.note.line, 3)
        }
    }
}

@(test)
build_checked_integer_operations_follow_control_flow :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    check_build_int(t, "(let [scaled (* x 3)] (+ scaled 7))", "-13", "-32")
    check_build_int(t, "(+ (- x) 3 4)", "-35", "42")
    check_build_int(t, "(- x 10 2)", "54", "42")
    check_build_int(t, "(+ 0xFE x)", "-0x1e", "224")
    check_build_int(t, "(/ x 3)", "-11", "-3")
    check_build_int(t, "(% x 3)", "-11", "-2")
    check_build_int(t, "(if (= x 0) 1 (/ 2 x))", "0", "1")
    check_build_int(t, "(if (!= x 0) (/ 2 x) 1)", "0", "1")
    check_build_int(t, "(if (or (< x 0) (= x 0) (> (/ 10 x) 1)) 7 8)", "0", "7")
    check_build_int(t, "(if (and (>= x 0) (!= x 0) (<= (% 10 x) 2)) 7 8)", "0", "8")
    check_build_int(t, "(if true (if false (/ 1 0) 9) (+ 9223372036854775807 1))", "2", "9")
    check_build_int(t, "(if (if (= x 0) true (> (/ 1 x) 0)) (let [n x] (+ n 2)) (/ x 0))", "0", "2")
    check_build_int(t, "(% x -1)", "-9223372036854775808", "0")
}

@(test)
build_integer_failures_and_unsupported_arguments :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    for expr in ([]string{"(- x 1)", "(- x)", "(* x 2)", "(/ x -1)"}) {
        check_build_int(t, expr, "-9223372036854775808", "integer overflow", false, true)
    }
    check_build_int(t, "(+ x 1)", "9223372036854775807", "integer overflow", false, true)
    check_build_int(t, "(/ 1 x)", "0", "division by zero", false, true)
    check_build_int(t, "(let [unused (% 3 x)] 1)", "0", "remainder by zero", false, true)
    check_build_int(t, "(if (or false (= (/ 2 x) 1)) 1 0)", "0", "division by zero", false, true)
    for arg in ([]string{"true", "1.5", "9223372036854775808", "(+ 1 2)", "name"}) {
        check_build_int(t, "x", arg, "argument 1 must be int", false)
    }
    check_build_int(t, "(if true x (size-of int))", "1", "unsupported call to size-of", false)
    check_build_int(t, "(if true x (println x))", "1", "unsupported call to fmt.println", false)
    check_build_int(t, "(if true x false)", "1", "ill-typed expression", false)
}

@(test)
build_arguments_and_nested_calls_share_scratch_safely :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    output, err, ok := kvist.compile_source(`(package main)
(defstruct Row [id: int, name: string])
(defn calc [x: int, y: int, label: string, use: bool] -> int
  (if (and use (= label "go") (> y 0)) (quotient x y) -1))
(defn- quotient [x: int, y: int] -> int (/ x y))
(defn scale [x: int] -> int (* x 42))
(defmacro generate [T f width key enabled]
  (let [total (count (struct-fields T))
        v (build-call calc (build-call scale total) width key enabled)]
    (quasiquote (defn (unquote f) [] -> int (unquote v)))))
(derive generate Row first-result 2 "go" true)
(derive generate Row disabled 0 "go" false)
(derive generate Row different 3 "go" true)
(derive generate Row skip 1 "other" true)`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "return 42"))
    testing.expect(t, strings.contains(output, "return 28"))
    testing.expect_value(t, strings.count(output, "return -1"), 3)
}

@(test)
build_integer_width_tracks_only_evaluated_operations_per_request :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL || size_of(int) < 8 { return }
    code, err, ok := kvist.compile_source(`(package main)
(defstruct Row [id: int])
(defn- square? [n: int] -> bool (> (* n n) 0))
(defn check [n: int] -> bool (or (= n 50001) (square? n)))
(defmacro emit [T f x]
  (let [v (build-call check x)]
    (quasiquote (defn (unquote f) [] -> bool (unquote v)))))
(derive emit Row small 46340)
(derive emit Row wide 46341)
(derive emit Row skipped 50001)
(derive emit Row small-again 42)`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(code, "#assert(size_of(int) >= 8"), 1)
    testing.expect(t, strings.contains(code, "64-bit int on this target\")\nwide ::"))
}
