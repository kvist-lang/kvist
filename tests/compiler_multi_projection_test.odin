package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
projection_cleanup_wraps_each_two_input_callback_once :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(import coll "kvist:coll")
(defn choose [left: (coll.Reducible $C $T), right: (coll.Reducible $D $S),
              $pick: (fn [x: T y: S] -> [value: $U, good: bool])] -> [dynamic]U
  (let [out (make [dynamic]U)
        [x present] (coll.first left)
        [y valid] (coll.first right)]
    (when (and present valid)
      (let [[v ok] (pick x y)]
        (when ok (append (addr out) v))))
    out))
(defn fresh [n: int m: int] -> [row: [dynamic]int, accepted: bool]
  (return ([dynamic]int [n m]) (> n m)))
(defn demo [xs: []int ys: []int limit: int]
  (let [direct (choose xs ys fresh) :defer
        captured (choose ys xs (fn [a: int b: int] -> [row: [dynamic]int, accepted: bool]
                                 (return ([dynamic]int [a b]) (> (+ a b) limit)))) :defer]
    (for [row direct] (delete row))
    (for [row captured] (delete row))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.count(output, "if !kvist_ok { delete(kvist_item)") == 2)
}

// Each callback has a distinct source. Only the first one is always
// guarded and fresh. The second must prove both conditions separately.
@(test)
projection_cleanup_proves_each_callback_independently :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    Case :: struct { body, actual: string, wrappers: int }
    for c in ([]Case{
        {"(when accepted (append (addr out) w))", "copy-row", 2},
        {"(when accepted (append (addr out) w))", "borrow-row", 1},
        {"(if accepted (append (addr out) w) (discard w))", "copy-row", 1},
    }) {
        source := fmt.tprintf(`(package main)
(import coll "kvist:coll")
(defn gather [left: (coll.Reducible $C $T), $pick: (fn [x: T] -> [value: $U, good: bool]),
              right: (coll.Reducible $D $S), $other: (fn [x: S] -> [value: U, good: bool])] -> [dynamic]U
  (let [out (make [dynamic]U)
        [x present] (coll.first left)
        [y valid] (coll.first right)]
    (when present
      (let [[v ok] (pick x)]
        (when ok (append (addr out) v))))
    (when valid
      (let [[w accepted] (other y)]
        %s))
    out))
(defn copy-row [xs: [dynamic]int] -> [row: [dynamic]int, ok: bool]
  (return ([dynamic]int [(len xs)]) false))
(defn borrow-row [xs: [dynamic]int] -> [row: [dynamic]int, ok: bool]
  (return xs false))
(defn demo [xs: []int ys: [][dynamic]int limit: int]
  (let [rows (gather xs (fn [n: int] -> [row: [dynamic]int, accepted: bool]
                          (return ([dynamic]int [n]) (> n limit)))
                     ys %s) :defer]
    (for [row rows] (delete row))))`, c.body, c.actual)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s %s: %s", c.body, c.actual, issue.message) { continue }
        testing.expectf(t, strings.count(output, "if !kvist_ok { delete(kvist_item)") == c.wrappers,
                        "%s %s", c.body, c.actual)
    }
}

@(test)
projection_cleanup_ignores_unrelated_receiver :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(import coll "kvist:coll")
(defn project [gate: (coll.Reducible $C $T), $pick: (fn [x: S] -> [value: $U, good: bool]),
               rows: (coll.Reducible $D $S)] -> [dynamic]U
  (let [out (make [dynamic]U)
        [_ enabled] (coll.first gate)
        [x present] (coll.first rows)]
    (when (and enabled present)
      (let [[v ok] (pick x)]
        (when ok (append (addr out) v))))
    out))
(defn fresh [n: int] -> [row: [dynamic]int, accepted: bool]
  (return ([dynamic]int [n]) (> n 0)))
(defn demo [xs: []bool ys: []int]
  (let [rows (project xs fresh ys) :defer]
    (for [row rows] (delete row))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.count(output, "if !kvist_ok { delete(kvist_item)") == 1)
}
