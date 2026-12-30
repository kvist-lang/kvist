package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
static_transform_callbacks_use_source_signatures :: proc(t: ^testing.T) {
    source :: `(package main)
(defn project [x: string] -> int 0)
(defn sum [$project: (fn [x: int] -> int) $good?: (fn [x: int] -> bool) xs: []int] -> int
  (let [xf (comp (filter good?) (map project))]
    (transduce xf + 0 xs)))
(defn selected [$good?: (fn [x: int] -> bool) xs: []int] -> int
  (let [n 0]
    (for [x xs :transform (filter good?)] (inc! n))
    n))
(defn counted [n: int xs: []int] -> int
  (selected (fn [x: int] -> bool (> x n)) xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for part in ([]string{"if good_p(kvist_item)", ":= project(kvist_item)", "good_p(kvist_capture_1, kvist_item)"}) {
        testing.expect(t, strings.contains(output, part), output)
    }
}

@(test)
static_transform_callbacks_preserve_local_and_ownership_checks :: proc(t: ^testing.T) {
    for sample in ([]struct{source, message: string}{
        {`(defn bad [f: (fn [x: []int] -> int) xs: [][]int] -> int (transduce (map f) + 0 xs))`, "is a local binding"},
        {`(defn bad [$f: (fn [x: int] -> int) xs: []int] -> int (let [f 0] (transduce (map f) + 0 xs)))`, "is a local binding"},
        {`(defn bad [$f: (fn [x: int] -> int) xs: []int] -> int (let [xf (map f) f 0] (transduce xf + 0 xs)))`, "is hidden by a local binding"},
        {`(defn bad [$f: (fn [x: int y: int] -> int) xs: []int] -> int (transduce (map f) + 0 xs))`, "one-argument function"},
        {`(defn bad [$f: (fn [x: string] -> int) xs: []int] -> int (transduce (map f) + 0 xs))`, "expects string but pipeline has int"},
        {`(defn bad [$f: (fn [x: int] -> int) xs: []int] -> int (transduce (filter f) + 0 xs))`, "expects bool callback result"},
        {`(defn bad [$f: (fn [x: int] -> [dynamic]int) xs: []int] -> int (transduce (mapcat f) + 0 xs))`, "known ownership"},
        {`(defn bad [$f: (fn [x: int] -> Data) xs: []int] -> Data (into Data (map f) xs))`, "known ownership"},
        {`(defn expand [$f: (fn [x: int] -> []int) xs: []int] -> int (transduce (mapcat f) + 0 xs))
          (defn fresh [x: int] -> []int (make []int x))
          (defn bad [xs: []int] -> int (expand fresh xs))`, "must return a borrowed slice"},
        {`(defn expand [$f: (fn [x: int] -> []int) xs: []int] -> int (transduce (mapcat f) + 0 xs))
          (defn fresh [x: int] -> []int (make []int x))
          (defn bad [xs: []int] -> int (expand fresh :xs xs))`, "must return a borrowed slice"},
        {`(defn expand [$f: (fn [x: int] -> []int) xs: []int] -> int (transduce (mapcat f) + 0 xs))
          (defn via [$g: (fn [x: int] -> []int) xs: []int] -> int (expand g xs))
          (defn fresh [x: int] -> []int (make []int x))
          (defn bad [xs: []int] -> int (via fresh xs))`, "must return a borrowed slice"},
        {`(defn expand [$f: (fn [x: int] -> []int) xs: []int] -> int (transduce (mapcat f) + 0 xs))
          (defn bad [xs: []int] -> int (expand (fn [x: int] -> []int (make []int x)) xs))`, "must return a borrowed slice"},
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
static_transform_borrow_follows_each_forwarded_parameter :: proc(t: ^testing.T) {
    // A fixed search depth could silently turn an allocating callback
    // into a borrowed one. A cycle must still allow visiting the other edge.
    for wrapper in ([]string{
        `(defn branch [$g: (fn [x: int] -> []int) xs: []int] -> int
           (if (= (len xs) 0) (branch g xs) (expand g xs)))`,
        `(defn branch [$g: (fn [x: int] -> []int) xs: []int] -> int
           (let [expand 0] (delegate g xs)))
         (defn delegate [$g: (fn [x: int] -> []int) xs: []int] -> int (expand g :xs xs))`,
    }) {
        source: strings.Builder
        defer strings.builder_destroy(&source)
        strings.write_string(&source, `(package main)
(defn expand [$f: (fn [x: int] -> []int) xs: []int] -> int
  (let [xf (mapcat f)] (transduce xf + 0 xs)))
(defn fresh [n: int] -> []int (make []int n))
`)
        strings.write_string(&source, wrapper)
        previous := "branch"
        for name in ([]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j"}) {
            strings.write_string(&source, fmt.tprintf("\n(defn %s [$fnc: (fn [x: int] -> []int) xs: []int] -> int (%s fnc xs))", name, previous))
            previous = name
        }
        strings.write_string(&source, "\n(defn bad [xs: []int] -> int (j fresh xs))")
        output, err, ok := kvist.compile_source(strings.to_string(source))
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "must return a borrowed slice"), err.message)
    }
}

@(test)
scalar_transform_callbacks_capture_lexical_values_once :: proc(t: ^testing.T) {
    source :: `(package main)
(defn project [x: int] -> bool false)
(defn total [project: (fn [x: int] -> i64) p?: (fn [v: i64] -> bool) xs: []int] -> i64
  (let [xf (comp (map project) (filter p?) (take-while p?))
        project 0
        p? true]
    (+ (transduce xf + (i64 0) xs) (transduce xf + (i64 1) xs))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, ":= project\n"), 1)
    testing.expect_value(t, strings.count(output, ":= p_p\n"), 1)
    testing.expect_value(t, strings.count(output, "for kvist_item in "), 2)
    testing.expect(t, !strings.contains(output, "[dynamic]"), output)
}

@(test)
scalar_transform_callbacks_require_the_lexical_signature :: proc(t: ^testing.T) {
    for sample in ([]struct{source, message: string}{
        {`(defn bad [f: (fn [x: int] -> int) xs: []int] -> int (transduce (filter f) + 0 xs))`, "expects bool callback result"},
        {`(defn bad [f: (fn [x: bool] -> int) xs: []int] -> int (let [xf (map f)] (transduce xf + 0 xs)))`, "callback f parameter 1 must be int, got bool"},
        {`(defn bad [f: (fn [x: int y: int] -> int) xs: []int] -> int (transduce (map f) + 0 xs))`, "callback f is a local binding"},
        {`(defn bad [f: (fn [x: int] -> []int) xs: []int] -> [dynamic][]int (let [xf (map f)] (into [dynamic][]int xf xs)))`, "callback f is a local binding"},
        {`(defn bad [f: (fn [x: string] -> bool) xs: []string] -> int (let [xf (filter f)] (transduce xf + 0 xs)))`, "callback f is a local binding"},
        {`(defn bad [$f: (fn [x: int] -> int) g: (fn [x: int] -> int) xs: []int] -> int (let [xf (map f) f g] (transduce xf + 0 xs)))`, "callback f is hidden by a local binding"},
    }) {
        source := strings.concatenate({"(package main)\n(defn f [x: int] -> int x)\n", sample.source})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, sample.message), "%s: %s", sample.source, issue.message)
        if !ok { testing.expect_value(t, source[issue.span.start:issue.span.end], "f") }
    }
}

@(test)
callbacks_capture_destructured_overload_results :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Row [text: string])
(defn- reader [r: Row] -> [x: string ok: bool] (return r.text true))
(defn- slot [id: int] -> int id)
(def company (overload reader slot))
(defn probe [rows: []Row names: []string] -> bool
  (let [[name known] (company rows[0])]
    (reduce (fn [prev: bool x: string] -> bool (and known (= x name))) false names)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "name, known := company("), output)
    testing.expect(t, strings.contains(output, "proc(known: bool, name: string, prev: bool, x: string)"), output)
}
