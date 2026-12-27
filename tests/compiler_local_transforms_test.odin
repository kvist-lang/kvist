package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
transform_let_emits_configuration_once_even_if_unused :: proc(t: ^testing.T) {
    source :: `(package main)
(defn quota [] -> int 3)
(defn unused [] -> int
  (let [window (take (quota))] 0))
(defn both [xs: []int kvist-bound-1: int] -> int
  (let [window (take (quota))
        alias window
        derived (comp alias (drop 1))]
    (+ kvist-bound-1 (transduce window + 0 xs) (transduce derived + 0 xs))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, ":= quota()"), 2)
    testing.expect(t, strings.contains(output, "kvist_bound_2 := quota()"), output)
    testing.expect(t, !strings.contains(output, "[dynamic]"), output)
}

@(test)
transform_let_rejects_escaping_and_shadowed_names :: proc(t: ^testing.T) {
    for sample in ([]struct{source, message: string}{
        {`(def xf (take 2)) (defn bad [] -> int xf)`, "cannot be used as a runtime value"},
        {`(def xf (take 2)) (defn bad [] -> int (xf 2))`, "cannot be used as a runtime value"},
        {`(defn bad [] (let [xf (take 2)] (println xf)))`, "cannot be used as a runtime value"},
        {`(defn bad [] (let [xf (take 2) :defer] (println 1)))`, "simple untyped let binding"},
        {`(defn bad [xs: []int] -> int (let [xf (take 2)] (let [xf 1] (transduce xf + 0 xs))))`, "local xf is not a transform"},
        {`(def xf (comp missing (take 1)))`, "unknown transform: missing"},
        {`(def a (comp b (take 1))) (def b a)`, "cyclic transform definition"},
        {`(deftransform a (comp b (drop 1))) (deftransform b (comp a (take 1)))`, "cyclic transform definition"},
    }) {
        source := strings.concatenate({"(package main)\n", sample.source})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok, source)
        testing.expect(t, strings.contains(err.message, sample.message), err.message)
    }
}

@(test)
transform_let_precedes_try_and_loop_lowering :: proc(t: ^testing.T) {
    source :: `(package main)
(defenum Window-Error [None Invalid])
(defn check [x: int] -> Window-Error (if (> x 0) .None .Invalid))
(defn run [xs: []int limit: int] -> [total: int err: Window-Error]
  (let [window (take limit)]
    (for [x xs :transform window] (try (check x)))
    (return (transduce window + 0 xs) nil)))
(defn prefixes [xs: []int] -> int
  (loop [i 0 total 0]
    (if (= i (count xs))
      total
      (let [prefix (take (+ i 1))]
        (recur (+ i 1) (+ total (transduce prefix + 0 xs)))))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
}
