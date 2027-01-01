package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
immediate_blocks_address_the_callers_storage :: proc(t: ^testing.T) {
    source :: `(package main)
(import strings "core:strings")
(defstruct Meter [n: int])
(defn bump [n: ^int] -> int (inc! n^) n^)
(defn main []
  (let [x 1 m (Meter 3) kvist-thread-1 7]
    (println (let [a (bump (addr x))] (+ a x)))
    (println (let [a (bump &x)] (+ a x)))
    (println (let [a (bump (addr m.n))] (+ a m.n)))
    (println (let [a: int (bump (addr x)) x: int 9] (+ a x)))
    (println (let [a (bump (addr x))] (+ a (strings.index "aba" "b"))))
    (println x m.n kvist-thread-1)))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(out, "})(&x)"), 4)
    testing.expect_value(t, strings.count(out, "})(&m)"), 1)
    testing.expect(t, !strings.contains(out, "proc(kvist_thread_1:"))
    testing.expect(t, strings.contains(out, "return (a) + (x)"))
    testing.expect(t, strings.contains(out, "strings.index("))
    testing.expect(t, strings.contains(out, "^.n"))
}

@(test)
address_of_inner_shadow_leaves_outer_capture_by_value :: proc(t: ^testing.T) {
    source :: `(package main)
(defn bump [n: ^int] -> int (inc! n^) n^)
(defn show [x: int]
  (println (let [initial x x: int 7] (+ initial (bump (addr x))))))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(out, "})(x)"))
    testing.expect(t, !strings.contains(out, "})(&x)"))
}

@(test)
immediate_blocks_check_address_uses_for_aggregate_results :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Pair [x: int y: [dynamic]int])
(defn total [x: Pair] -> int (defer (delete x.y)) (+ x.x x.y[0]))
(defn bump [p: ^int] -> int (inc! p^) p^)
(defn mark [v: Pair calls: ^int] -> Pair (inc! calls^) v)
(defn apply [f: (fn [x: int] -> int) x: int] -> int (f x))
(defn main []
  (let [n 0 m 3
        first (total (let [a (bump (addr n))] (Pair n ([dynamic]int [a]))))
        second (total (let [p (Pair 4 ([dynamic]int [5]))] (mark :calls &n :v p)))
        third (total (let [a (bump (addr n))]
                       (Pair (apply (fn [x: int] -> int (+ x n m)) a) ([dynamic]int [a]))))]
    (println first second third n)))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(out, "})(&n)"), 2)
    testing.expect(t, strings.contains(out, "})(&n, m)"))
    testing.expect(t, strings.contains(out, "apply__kvist_capture_0_2("))
    testing.expect(t, !strings.contains(out, "bump(&n)"))
    testing.expect(t, !strings.contains(out, "calls = &n"))
}

@(test)
immediate_blocks_preserve_unproven_address_boundaries :: proc(t: ^testing.T) {
    // The first call writes only the pointee. Neither a second helper
    // returning its address nor a direct field store permits promotion.
    source :: `(package main)
(defstruct View [x: int ref: ^int])
(defn bump [p: ^int] -> int (inc! p^) p^)
(defn saved [p: ^int] -> View (inc! p^) (View p^ p))
(defn read [v: View] -> int v.x)
(defn main []
  (let [n 0]
    (println (read (let [a (bump (addr n))] (View a (addr n)))))
    (println (read (let [a (bump (addr n))] (saved (addr n)))))))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(out, "proc(n: int) -> View"), 2)
    testing.expect(t, !strings.contains(out, "})(&n)"))
}
