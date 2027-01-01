package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
protocol_callbacks_share_a_result_binding_in_either_order :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defn from-int [x: int] -> []int (zero []int))
(defn from-bool [x: bool] -> []int (zero []int))
(defn flag [x: bool] -> bool x)
(def project (overload from-int from-bool))
(defn gather [left: (coll.Reducible $L $X), $f: (fn [x: X] -> %s),
              right: (coll.Reducible $R $Y), $g: (fn [y: Y] -> %s)] -> [dynamic]U
  (discard (reduce (fn [n: int x: X] -> int (discard (f x)) n) 0 left))
  (coll.collect g right))
(defn demo [xs: []int ys: []bool] -> [dynamic][]int (gather xs %s ys %s))`
    for sample in ([]struct{first, second, f, g: string}{
        {"$U", "U", "from-int", "from-bool"},
        {"U", "$U", "from-int", "from-bool"},
        {"$U", "U", "project", "project"},
        {"U", "$U", "project", "project"},
        {"$U", "U", "from-int", "flag"},
        {"U", "$U", "from-int", "flag"},
    }) {
        source := fmt.aprintf(prefix, sample.first, sample.second, sample.f, sample.g)
        defer delete(source)
        out, issue, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&issue)
        if sample.g == "flag" {
            testing.expect(t, !ok && strings.contains(issue.message, "callback must return []int for Reducible, got bool"), issue.message)
            testing.expect_value(t, issue.span.start, strings.index(source, "flag))"))
        } else {
            testing.expect(t, ok, issue.message)
            if ok {
                testing.expect(t, strings.contains(out, "(xs, from_int, ys, from_bool)"), out)
                testing.expect(t, strings.contains(out, "$g: proc(y: bool) -> []int) -> [dynamic][]int"), out)
            }
        }
    }
}

@(test)
protocol_callback_overloads_can_use_a_later_callbacks_result :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(import coll "kvist:coll")
(defn as-int [x: int] -> int x)
(defn as-flag [x: bool] -> bool x)
(defn to-flag [x: int] -> bool (> x 0))
(defn to-int [x: bool] -> int (if x 1 0))
(def convert (overload to-flag to-int))
(def finish (overload as-int as-flag))
(defn project [$last: (fn [m: M] -> $U) xs: (coll.Reducible $C $T)
               $first: (fn [x: T] -> $M)] -> [dynamic]U
  (coll.collect (fn [x: T] -> U (last (first x))) xs))
(defn demo [xs: []int] -> [dynamic]bool (project finish xs convert))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok, issue.message)
    if ok { testing.expect(t, strings.contains(out, "(as_flag, xs, to_flag)"), out) }
}
