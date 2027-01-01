package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
conditional_tuple_binds_after_selected_call :: proc(t: ^testing.T) {
    source :: `(package main)
(defn choose [n: int] -> bool (> n 0))
(defn pair [n: int] -> [a: int b: int] (return n (+ n 1)))
(defn run [a: int] -> int
  (let [[a b] (if (choose a) (pair a) (pair 3))
        kvist-thread-1 4]
    (+ a b kvist-thread-1)))
(defn main []
  (let [answer (let [[_ b] (if false (pair 4) (if true (pair 5) (pair 6)))] b)]
    (println answer)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for fragment in ([]string{
        "if choose(a) {", " = pair(a)", " = pair(3)", "a, b := kvist_thread_",
        " = pair(4)", " = pair(5)", " = pair(6)", "_, b := kvist_thread_",
    }) {
        testing.expectf(t, strings.count(code, fragment) == 1, "expected one %s in %s", fragment, code)
    }
    testing.expect(t, strings.index(code, " = pair(3)") < strings.index(code, "a, b := "))
    testing.expect(t, !strings.contains(code, "kvist_thread_1: int"))
}

@(test)
conditional_tuple_preserves_aliases_and_branch_cleanup :: proc(t: ^testing.T) {
    source :: `(package main)
(import str "core:strings")
(defenum State [Open Closed])
(def Mode State)
(defn read-first [s: string] -> [a: Mode b: bool] (return .Open true))
(defn read-second [s: string] -> [a: State b: bool] (return .Closed false))
(defn run [choose: bool] -> int
  (let [[a b] (if choose (read-first (str.clone "x")) (read-second (str.clone "y")))]
    (if b (case a .Open 1 .Closed 2) 0)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    previous := -1
    for fragment in ([]string{
        ": Mode\n", ": bool\n", "if choose {", `str.clone("x")`, " = read_first(",
        "} else {", `str.clone("y")`, " = read_second(", "a, b := ",
    }) {
        pos := strings.index(code, fragment)
        testing.expectf(t, pos > previous, "unexpected position of %s in %s", fragment, code)
        previous = pos
    }
    testing.expect_value(t, strings.count(code, "defer delete(kvist_thread_"), 2)
    when kvist.EXHAUSTIVE_CASE {
        testing.expect(t, strings.contains(code, "invalid enum value in exhaustive case"))
    }
}

@(test)
conditional_tuple_reports_incompatible_branches :: proc(t: ^testing.T) {
    prefix :: `(package main)
(def Id (distinct int))
(defn pair [] -> [x: int y: bool] (return 1 true))
(defn other [] -> [x: Id y: bool] (return (Id 1) true))
(defn lone [] -> int 2)
(defn payload [] -> [x: Data y: bool] (return [1] true))
(defn view [] -> [x: int y: string] (return 1 "borrowed"))
(defn main [] (let [[x y] `
    for example in ([][2]string{
        {"(if true (pair))", "both branches"},
        {"(if true (pair) (lone))", "expects 2 results, got 1"},
        {"(if true (pair) (other))", "different types int and Id"},
        {"(if true (pair) (unknown))", "known result signatures"},
        {"(if true (payload) (payload))", "result 1 is Data"},
        {"(if true (view) (view))", "result 2 is string"},
    }) {
        source := fmt.tprintf("%s%s] (println x y)))", prefix, example[0])
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, example[1]), "%s gave %s", example[0], issue.message)
        testing.expect(t, issue.span.start >= len(prefix))
    }
}

@(test)
conditional_sequence_and_data_still_destructure_one_value :: proc(t: ^testing.T) {
    source :: `(package main)
(defn show [choose: bool xs: []int ys: []int x: Data y: Data]
  (let [[a b] (if choose xs ys)
        [c d] (if choose x y)]
    (println a b c d)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(code, "xs if choose else ys"))
    testing.expect(t, strings.contains(code, "native sequence pattern requires at least 2 elements"))
    testing.expect(t, strings.contains(code, "kvist_data_nth_or_nil(kvist_thread_"))
}

@(test)
conditional_tuple_specializes_before_result_guard :: proc(t: ^testing.T) {
    source :: `(package main)
(defn read-pair [x: $T valid: bool] -> [value: T ok: bool] (return x valid))
(defn run [n: int] -> [value: int ok: bool]
  (let [[value ok] (if (> n 0) (read-pair n true) (read-pair n false)) :or-return]
    (return (+ value 10) true)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    assignment := strings.index(code, "value, ok = kvist_thread_")
    testing.expect(t, assignment > 0 && assignment < strings.index(code, "if !ok {"))
    testing.expect(t, strings.contains(code, ": int\n"))
}

@(test)
block_tuple_scopes_inputs_and_results :: proc(t: ^testing.T) {
    source :: `(package main)
(def Handle (distinct rawptr))
(defstruct View [handle: Handle id: int])
(defn read [v: $T] -> [value: T valid?: bool] (return v true))
(defn run [view: View] -> [result: int valid?: bool]
  (let [kvist-thread-1 2
        view (try (let [view view] (read view)))
        [n ok] (do (let [view view.id] (read view)))]
    (return (+ kvist-thread-1 n) ok)))
(defn show [xs: []int data: Data]
  (let [[a b] (let [v xs] v)
        [c d] (do data)]
    (println a b c d)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(code, " := read(view)"), 2)
    testing.expect(t, !strings.contains(code, "kvist_thread_1: View"), code)
    testing.expect(t, strings.contains(code, "native sequence pattern requires at least 2 elements"), code)
    testing.expect(t, strings.contains(code, "kvist_data_nth_or_nil("), code)
}

@(test)
block_tuple_rejects_escaping_storage :: proc(t: ^testing.T) {
    header :: `(package main)
(import str "core:strings")
(defn text [s: string] -> [x: string ok: bool] (return s true))
(defn window [xs: []int] -> [x: []int ok: bool] (return xs true))
(defn fresh [] -> [xs: [dynamic]int ok: bool] (return ([dynamic]int [7]) true))
(defn snapshot [] -> [x: Data ok: bool] (return [1] true))
(defn read [x: int] -> [value: int ok: bool] (return x true))
`
    for example in ([][2]string{
        {`(defn f [] (let [[x ok] (let [s (str.clone "x") :defer] (text s))] (println x)))`, "result 1 is string"},
        {`(defn f [] (let [[x ok] (let [a ([dynamic]int [1]) :defer] (window a[:]))] (println x)))`, "result 1 is []int"},
        {`(defn f [] (let [[x ok] (do (fresh))] (println x)))`, "result 1 is [dynamic]int"},
        {`(defn f [] (let [[x ok] (do (snapshot))] (println x)))`, "result 1 is Data"},
        {`(defn f [] -> bool (let [x (try (do (snapshot)))] true))`, "result 1 is Data"},
        {`(defn f [] -> bool (let [x (try (let [s (str.clone "x") :defer] (text s)))] true))`, "result 1 is string"},
        {`(defn f [] -> rawptr (let [x (try (let [n 7] (read n)))] nil))`, "cannot propagate"},
        {`(defn f [] (let [[x y z] (let [n 7] (read n))] (println x)))`, "expects 3 results, got 2"},
    }) {
        source := fmt.tprintf("%s%s", header, example[0])
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, example[1]), "%s gave %s", example[0], issue.message)
    }
}
