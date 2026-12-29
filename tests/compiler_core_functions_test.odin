package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

CORE_COMPOSITION_INPUTS :: `(package main)
(import fun "kvist:core")
(defn add [n: int] -> int (+ n 1))
(def twice (fn [n: int] -> int (* n 2)))
(defn positive? [n: int] -> bool (> n 0))
(defn yes? [x: bool] -> bool x)
`

@(test)
core_functions_compose_across_declarations :: proc(t: ^testing.T) {
    source :: CORE_COMPOSITION_INPUTS + `
(def score (fun.comp twice add))
(def accepted? (fun.comp yes? positive? score))
(def both? (fun.every-pred accepted? small?))
(defn small? [n: int] -> bool (< n 4))
(defn main []
  (let [adjust (fun.comp add twice)
        either? (fun.some-fn both? small?)
        step (comp (filter either?) (map adjust))]
    (println (transduce step + 0 ([]int [1 2 3])))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for name in ([]string{"score :: proc(", "return twice(add(", "return yes_p(positive_p(score(", "return add(twice("}) {
        testing.expect(t, strings.contains(output, name), name)
    }
}

@(test)
core_function_signatures_reject_ambiguous_operands :: proc(t: ^testing.T) {
    for example in ([][2]string{
        {"(def f (fun.comp add positive?))", "comp expects int at add but receives bool"},
        {"(def f (fun.every-pred positive? yes?))", "must accept int but accepts bool"},
        {"(def f (fun.some-fn positive? add))", "must return bool but returns int"},
        {"(def f (fun.comp add unknown))", "named unary function"},
        {"(defn f [] (let [twice 2 g (fun.comp twice add)] (println g)))", "named unary function"},
        {"(defn f [positive?: int] (let [g (fun.complement positive?)] (println g)))", "named unary function"},
        {"(defn fresh [n: int] -> []int (make []int n)) (def f (fun.comp fresh add))", "scalar input and result"},
        {"(defn length [s: string] -> int (len s)) (def f (fun.comp add length))", "scalar input and result"},
        {"(defn wrong [] (println (fun.comp add twice)))", "def initializer or simple let"},
    }) {
        source := strings.concatenate({CORE_COMPOSITION_INPUTS, example[0]})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !strings.contains(err.message, "fun__"), err.message)
        if strings.has_prefix(example[0], "(def f (fun.comp add positive?") {
            testing.expect_value(t, err.span.start, len(CORE_COMPOSITION_INPUTS + "(def f (fun.comp "))
        }
        testing.expectf(t, !ok && strings.contains(err.message, example[1]), "%s: %s", example[0], err.message)
    }
}
