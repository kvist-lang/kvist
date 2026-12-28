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
