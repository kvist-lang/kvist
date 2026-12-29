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
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, " := twice("), output)
}

@(test)
generic_transform_does_not_infer_borrowed_outputs :: proc(t: ^testing.T) {
    source :: `(package main)
(defn unchanged [x: $T] -> T x)
(defn total [xs: [][]int] -> int
  (transduce (comp (map unchanged) (map (fn [ys: []int] -> int (len ys)))) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "generic transform callback needs a plain value or Data, got []int"), err.message)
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

@(test)
generic_unary_callback_binds_at_the_forwarding_call :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defn twice [x: $Number] -> Number (+ x x))
(defn call [$f: (fn [x: $Input] -> $Output) x: Input] -> Output (f x))
(defn via [$f: (fn [x: $T] -> $U) x: T] -> U (call f x))
(defn run [] -> int (via twice 7))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "proc($f: proc(x: int) -> int, x: int) -> int"), output)
    testing.expect(t, strings.contains(output, "return twice(kvist_arg)"), output)
}

@(test)
generic_unary_callback_rejects_unsupported_contracts :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prelude :: `(package main)
(defn call [$f: (fn [x: $Item] -> $Result) x: Item] -> Result (f x))
(defn via [$f: (fn [x: $T] -> $U) x: T] -> U (call f x))
(defn same [x: $Value] -> Value x)
(defn pair [x: $Value] -> [a: Value b: bool] (return x true))
(defn borrowed [x: $Value] -> string "text")
(defn optional [x: $Value :default 1] -> Value x)
(defn inc1 [x: int] -> int (+ x 1))
(defn inc2 [x: int] -> int (+ x 2))
(def ambiguous (overload inc1 inc2))
`
    for sample in ([]struct{expr, message: string}{
        {`(via same xs)`, "needs a plain value or Data, got []int"},
        {`(via pair 1)`, "generic callback requires one borrowed input"},
        {`(via borrowed 1)`, "generic callback requires one borrowed input"},
        {`(via optional 1)`, "generic callback requires one borrowed input"},
        {`(via ambiguous 1)`, "ambiguous callback ambiguous for int"},
        {`(via ambiguous true)`, "no overload of ambiguous accepts bool"},
        {`(transduce (map ambiguous) + 0 xs)`, "ambiguous callback ambiguous for int"},
        {`(transduce (map borrowed) + 0 xs)`, "generic callback requires one borrowed input"},
    }) {
        source := strings.concatenate({prelude, "(defn bad [xs: []int] -> int ", sample.expr, ")"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, sample.message), err.message)
    }
}

@(test)
generic_unary_callback_cannot_escape_through_a_forwarder :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defn retain [$f: (fn [x: $T] -> int) x: T] -> (fn [x: T] -> int) f)
(defn via [$f: (fn [x: $T] -> int) x: T] -> (fn [x: T] -> int) (retain f x))
(defn leaking [delta: int] -> (fn [x: int] -> int)
  (via (fn [x: int] -> int (+ x delta)) 4))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "cannot be passed to via because callback parameter $f may escape"), err.message)
}

@(test)
generic_transform_does_not_guess_an_overloaded_callback :: proc(t: ^testing.T) {
    source :: `(package main)
(defn a [x: int] -> int x)
(defn b [x: int] -> int (+ x 1))
(def ambiguous (overload a b))
(defn total [xs: []int] -> int (transduce (map ambiguous) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    expected := "ambiguous callback ambiguous for int" if kvist.EXPERIMENTAL_EXTENSIONS else "transform callback must be a known one-argument function"
    testing.expect(t, !ok && strings.contains(err.message, expected), err.message)
}
