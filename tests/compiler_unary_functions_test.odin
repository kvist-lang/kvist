package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
function_def_callback_uses_declared_signature :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(def increment "Named function" (fn [x: int] -> int (+ x 1)))
(def- offset (map increment))
(defn total [xs: []int] -> int (transduce offset + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "increment :: proc(x: int) -> int"), 1)
    testing.expect(t, strings.contains(output, "increment(kvist_item)"), output)
}

@(test)
function_def_rejects_unsupported_signature_or_scope :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prelude :: `(package main)
(defmacro probe [f] (let [sig (kvist-intrinsic-unary-signature f)] 1))
(defn add [x: int] -> int (+ x 1))
`
    for sample in ([]struct{source, message: string}{
        {`(defn f [x: int] x) (def a (probe f))`, "named unary function"},
        {`(defn f [x: $T] -> T x) (def a (probe f))`, "named unary function"},
        {`(def f (fn [x: int y: int] -> int x)) (def a (probe f))`, "named unary function"},
        {`(defn f [x: int] -> [a: int b: int] (return x x)) (def a (probe f))`, "named unary function"},
        {`(def a (probe (add 42)))`, "named unary function"},
        {`(defn f [] -> int (let [add 2] (probe add)))`, "top-level def initializer"},
        {`(def a (fn [add: int] -> int (probe add)))`, "top-level def initializer"},
        {`(defvar a (probe add))`, "top-level def initializer"},
        {`(def f (fn [x: bool] -> int 0)) (defn test [xs: []int] -> int (transduce (map f) + 0 xs))`,
         "transform callback expects bool but pipeline has int"},
    }) {
        source := strings.concatenate({prelude, sample.source})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, sample.message), err.message)
    }
}

@(test)
resolved_transform_head_preserves_ordinary_callers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defmacro stage [f] (list (kvist-intrinsic-transform-head "map") f))
(defmacro steps [a b] (list (kvist-intrinsic-transform-head "comp") a b))
(defn twice [x: int] -> int (* 2 x))
(defn comp [a: int b: int] -> int (* a b))
(defn map [n: int] -> int (+ 4 n))
(def first-step (stage twice))
(defn run [xs: []int] -> int
  (let [both (steps first-step (stage twice))]
    (+ (map 3) (comp 6 7) (transduce both + 0 xs))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "twice("), 2)
    testing.expect(t, strings.contains(output, "comp(6, 7)"), output)
}

@(test)
resolved_transform_head_rejects_invalid_or_runtime_use :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{source, message: string}{
        {`(defmacro bad [] (kvist-intrinsic-transform-head "println"))
          (def y (bad))`, "expected a built-in transform name"},
        {`(defmacro stage [f] (list (kvist-intrinsic-transform-head "mapcat") f))
          (defn mapcat [x: int] -> int x)
          (defn bad [] -> int (stage 1))`, "transform cannot be used as a runtime value"},
    }) {
        source := strings.concatenate({"(package main)\n", sample.source})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, sample.message), err.message)
    }
}

@(test)
transform_binds_the_incoming_type_to_a_generic_parameter :: proc(t: ^testing.T) {
    source :: `(package main)
(defn twice [x: $Value] -> Value (+ x x))
(defn total [xs: []int] -> int (transduce (map twice) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    when kvist.EXPERIMENTAL_EXTENSIONS {
        if !testing.expect(t, ok, err.message) { return }
        testing.expect(t, strings.contains(output, " := twice("), output)
    } else {
        testing.expect(t, !ok && strings.contains(err.message, "transform callback expects $Value"), err.message)
    }
}

@(test)
generic_transform_does_not_infer_borrowed_outputs :: proc(t: ^testing.T) {
    when kvist.EXPERIMENTAL_EXTENSIONS {
        source :: `(package main)
(defn unchanged [x: $T] -> T x)
(defn total [xs: [][]int] -> int
  (transduce (comp (map unchanged) (map (fn [ys: []int] -> int (len ys)))) + 0 xs))`
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "generic transform callback needs a plain value or Data, got []int"), err.message)
    }
}

@(test)
local_signature_rule_is_static_and_preserves_lexical_scope :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prelude :: `(package main)
(defmacro rule [f]
  (let [sig (kvist-intrinsic-unary-signature f)]
    (list 'fn (vector (symbol "x:") (first sig)) '-> (nth sig 1) (list f 'x))))
(defn twice [x: int] -> int (* x 2))
(defn consume [$f: (fn [x: int] -> int) xs: []int] -> int (transduce (map f) + 0 xs))
`
    for sample in ([]struct{body, failure: string}{
        {`(defn total [xs: []int] -> int
  (let [twice (rule twice) saved (map twice)]
    (let [twice 10] (+ twice (transduce saved + 0 xs)))))`, ""},
        {`(defn total [xs: []int] -> int
  (let [score (rule twice)] (+ (score 2) (consume score xs))))`, ""},
        {`(defn bad [twice: int] -> int (let [score (rule twice)] (score 2)))`, "named unary function"},
        {`(defn bad [] -> int (let [twice 10 score (rule twice)] (score 2)))`, "named unary function"},
        {`(defn bad [] -> int (let [score: int (rule twice)] score))`, "simple let binding"},
    }) {
        source := strings.concatenate({prelude, sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if sample.failure != "" {
            testing.expect(t, !ok && strings.contains(err.message, sample.failure), err.message)
        } else if testing.expect(t, ok, err.message) {
            testing.expect(t, strings.contains(output, "kvist_bound_1 :: proc("), output)
            testing.expect(t, strings.contains(output, "return twice(x)"), output)
        }
    }
}

@(test)
concrete_callback_inference_rejects_incompatible_results :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defn answer [x: $T] -> int 42)
(defn check [$p: (fn [x: int] -> bool) x: int] -> bool (p x))
(defn invoke [] -> bool (check answer 0))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "callback"), err.message)
}
