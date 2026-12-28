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
