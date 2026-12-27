package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
recur_rejects_invalid_targets_arguments_and_ownership :: proc(t: ^testing.T) {
    for example in ([][2]string{
        {"(def answer (recur 1))", "enclosing function"},
        {"(defn f [] -> int (loop [i] i))", "missing value"},
        {"(defn f [] -> int (loop [i 0 i 1] i))", "duplicate loop binding"},
        {"(defn f [] -> int (loop [[x y] [1 2]] x))", "named bindings"},
        {"(defn f [] -> int (loop [x 0] (if (= x 0) (recur 1))))", "else branch"},
        {"(defn f [] -> int (loop [i 0] (break)))", "require for or while"},
        {"(defn f [x: int] -> int (recur x) 1)", "tail position"},
        {"(defn f [x: int] -> int (+ 1 (recur x)))", "tail position"},
        {"(defn f [x: int] -> int (if (recur x) 1 2))", "tail position"},
        {"(defn f [x: int] -> int (let [a (recur x)] a))", "tail position"},
        {"(defn f [x: int] -> int (while true (recur x)) x)", "tail position"},
        {"(defn f [] -> int (loop [i 0] (recur (recur 1))))", "tail position"},
        {"(defn f [] -> int (loop [i 0] (do (recur 1) i)))", "tail position"},
        {"(defn f [x: int] -> int (recur))", "expects 1 argument, got 0"},
        {"(defn f [x: int] -> int (loop [i 1 j 0] (recur x)))", "expects 2 arguments, got 1"},
        {"(defn f [] -> int (loop [i 0] (recur false)))", "expects int, got bool"},
        {"(defn f [x: int] -> int (recur \"wrong\"))", "expects int, got string"},
        {"(defn f [x: int] -> int (loop [b true] (recur x)))", "expects bool, got int"},
        {"(defn f [] -> int (loop [a ([dynamic]int [1]) b ([dynamic]int [2])] (recur a a)))", "single compatible slot"},
        {"(defn f [xs: [dynamic]int] -> int (loop [a ([dynamic]int [1])] (recur xs)))", "fresh allocation"},
        {"(defn f [xs: [dynamic]int] -> int (recur ([dynamic]int [1])))", "borrowed value"},
    }) {
        prefix := "(package main)\n"
        source := fmt.tprintf("%s%s", prefix, example[0])
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, example[1]), "%s gave %s", example[0], issue.message)
        testing.expectf(t, issue.span.start >= len(prefix), "wrong span for %s", example[0])
    }
}

@(test)
recur_emits_a_native_loop_and_maps_updates_to_source :: proc(t: ^testing.T) {
    source := `(package main)
(defn gcd [a: int b: int] -> int
  (if (= b 0) a (recur b (% a b))))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    code := result.output
    testing.expect_value(t, strings.count(code, "for {"), 1)
    testing.expect_value(t, strings.count(code, "continue"), 1)
    testing.expect(t, !strings.contains(code, "gcd(") && !strings.contains(code, "recur("), code)
    testing.expect(t, strings.index(code, "(a) % (b)") < strings.index(code, "a = kvist_recur_"), code)
    mapped := false
    for entry in result.source_map {
        if entry.source_span.start == strings.index(source, "(recur ") { mapped = true }
    }
    testing.expect(t, mapped)
}

@(test)
recur_does_not_reinterpret_existing_names_or_quoted_data :: proc(t: ^testing.T) {
    code, issue, ok := kvist.compile_source(`(package main)
(defn loop [x: int] -> int x)
(defn recur [x: int] -> int (+ x 1))
(defn call [] -> int (loop (recur 4)))`)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok && strings.contains(code, "return loop(recur(4))"), issue.message)
    quoted, err, valid := kvist.compile_source(`(package main)
(defn syntax [] -> Data (quote (loop [i 0] (recur i))))`)
    defer delete(quoted)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, valid && !strings.contains(quoted, "kvist_recur_"), err.message)
}
