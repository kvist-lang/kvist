package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
direct_tail_calls_share_recur_lowering_and_keep_source_spans :: proc(t: ^testing.T) {
    source := `(package main)
(defn greatest-divisor [a: int b: int] -> int
  (if (= b 0) a (greatest-divisor b (% a b))))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    explicit, err, valid := kvist.compile_source(`(package main)
(defn greatest-divisor [a: int b: int] -> int
  (if (= b 0) a (recur b (% a b))))`)
    defer delete(explicit)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, valid, err.message)
    testing.expect_value(t, result.output, explicit)
    testing.expect_value(t, strings.count(result.output, "for {"), 1)
    testing.expect(t, !strings.contains(result.output, "greatest_divisor("))
    mapped := false
    for entry in result.source_map {
        if entry.source_span.start == strings.index(source, "(greatest-divisor ") { mapped = true }
    }
    testing.expect(t, mapped)
}

@(test)
direct_tail_calls_select_only_the_returning_paths :: proc(t: ^testing.T) {
    for example in ([]struct{body: string, calls: int}{
        {"(if (= n 0) 0 (f (- n 1)))", 0},
        {"(if (> n 0) (return (f (- n 1)))) 17", 0},
        {"(let [m (- n 1)] (do (println n) (if (= n 0) 0 (f m))))", 0},
        {"(case n 0 0 1 (f 0) (+ 1 (f (- n 1))))", 1},
        {"(if (= n 0) 0 (f (f (- n 1))))", 1},
        {"(if (= n 0) 0 (if (> n 5) (recur 4) (f (- n 1))))", 0},
        {"(if (= n 0) 0 (let [n (- n 1)] (f n)))", 0},
        {"(if (> n 0) (f (- n 1)) (let [f (fn [x: int] -> int x)] (f n)))", 1},
        {"(return (if (= n 0) 0 (f (- n 1))))", 0},
    }) {
        code, err, ok := kvist.compile_source(fmt.tprintf("(package main)\n(defn f [n: int] -> int %s)", example.body))
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok, "%s gave %s", example.body, err.message) { continue }
        testing.expectf(t, strings.count(code, "for {") == 1, "%s", code)
        testing.expectf(t, strings.count(code, "f(") == example.calls, "%s", code)
    }
}

@(test)
ordinary_calls_keep_their_frame_and_call_contract :: proc(t: ^testing.T) {
    for example in ([][2]string{
        {"(defn f [n: int] -> int (* n (f (- n 1))))", "f("},
        {"(defn f [n: int] -> int (let [x (f n)] x))", "f(n)"},
        {"(defn f [n: int] -> int (if (= (f n) 0) 1 2))", "f(n)"},
        {"(defn f [n: int] -> int (let [alias f] (alias n)))", "alias(n)"},
        {"(defn f [n: int] -> int (let [cb (fn [m: int] -> int (f m))] (cb n)))", "f(m)"},
        {"(defn f [n: int] -> int (let [f (fn [m: int] -> int m)] (f n)))", "f(n)"},
        {"(defn f [n: int x: int :default 3] -> int (f n))", "f(n, 3)"},
        {"(defn f [n: int x: int :default 3] -> int (f :n n))", "f("},
        {"(defn f [n: int] -> int (defer (println n)) (f n))", "return f(n)"},
        {"(defn f [n: int] -> int (let [xs ([dynamic]int [1]) :defer] (f (count xs))))", "return f("},
        {"(defn f [xs: []int] -> int (let [ys ([dynamic]int [1])] (f ys[:])))", "return f("},
        {"(defn f [n: int] -> int (let [x n] (println &x) (f x)))", "return f(x)"},
        {"(defn f [n: int] -> int (g n)) (defn g [n: int] -> int (f n))", "return f(n)"},
    }) {
        code, err, ok := kvist.compile_source(fmt.tprintf("(package main)\n%s", example[0]))
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok, "%s gave %s", example[0], err.message) { continue }
        testing.expectf(t, !strings.contains(code, "for {") && strings.contains(code, example[1]), "%s", code)
    }
}

@(test)
direct_tail_calls_respect_nested_targets_and_user_named_recur :: proc(t: ^testing.T) {
    code, err, ok := kvist.compile_source(`(package main)
(defn recur [n: int] -> int (+ n 1))
(defn step [n: int] -> int (if (= n 0) (recur n) (step (- n 1))))
(defn nested [n: int] -> int
  (loop [m n] (if (= m 0) 0 (nested (- m 1)))))`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(code, "for {"), 2)
    testing.expect(t, strings.contains(code, "return nested("), code)
    testing.expect(t, strings.contains(code, "return recur(n)") && !strings.contains(code, "step("), code)
}
