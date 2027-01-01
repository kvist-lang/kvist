package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
mapping_preserves_caller_generics :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(import c "kvist:coll")
(defn apply-first [step: (fn [acc: $A x: T] -> [value: A stop: bool])
                   init: A xs: (c.Indexed $C $T)] -> A
  (let [[value stop] (step init (c.nth xs 0))] value))
`
    code, err, ok := kvist.compile_source(source + `
(defn first-a [f: (fn [a: $A x: int] -> [v: A done: bool]) a: A xs: []int] -> A
  (apply-first f a xs))
(defn first-b [f: (fn [a: $B x: int] -> [v: B done: bool]) a: B xs: []int] -> B
  (apply-first f a xs))
(defn from-seed [a: $T f: (fn [a: T x: int] -> [v: T done: bool]) xs: []int] -> T
  (apply-first f a xs))
(defn add [a: int x: int] -> [v: int stop: bool] (return (+ a x) false))
(defn concrete [xs: []int] -> int (apply-first add 0 xs))`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    // The three outer spellings share a helper. The concrete call gets its own.
    testing.expect_value(t, strings.count(code, ":: proc(step: proc(acc: $A, x: int)"), 1)
    testing.expect_value(t, strings.count(code, ":: proc(step: proc(acc: int, x: int)"), 1)
    for example in ([][2]string{
        {`(defn bad [f: (fn [a: $B x: string] -> [v: B done: bool]) a: B xs: []int] -> B
           (apply-first f a xs))`, "callback, got"},
        {`(defn bad [f: (fn [a: $B x: int] -> [v: B done: int]) a: B xs: []int] -> B
           (apply-first f a xs))`, "callback, got"},
        {`(defn bad [f: (fn [a: $A x: int] -> [v: A done: bool]) a: A xs: int] -> A
           (apply-first f a xs))`, "expected Indexed receiver"},
    }) {
        result, issue, compiled := kvist.compile_source(strings.concatenate({source, example[0]}, context.temp_allocator))
        defer delete(result)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !compiled && strings.contains(issue.message, example[1]), issue.message)
    }
}
