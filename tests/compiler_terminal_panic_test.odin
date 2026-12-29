package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
native_tail_panic_terminates_without_a_return_value :: proc(t: ^testing.T) {
    source := `(package main)
(defn require [n: int] -> int
  (when (> n 0) (return n))
  (panic "missing"))
(defn checked [n: int] -> int
  (if (> n 0) n (panic "invalid")))
(defn pair [n: int] -> [value: int, ok: bool]
  (when (> n 0) (return n true))
  (panic "missing pair"))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    calls := []string{`panic("missing")`, `panic("invalid")`, `panic("missing pair")`}
    for call in calls {
        testing.expect(t, strings.contains(output, call), output)
    }
    testing.expect(t, !strings.contains(output, "return panic("), output)
    testing.expect(t, !strings.contains(output, "_ = panic("), output)
}

@(test)
shadowed_tail_panic_still_returns_a_value :: proc(t: ^testing.T) {
    sources := []string{
        `(package main)
(defn panic [v: int] -> int v)
(defn run [] -> int (panic 3))`,
        `(package main)
(odin "panic :: proc(v: int) -> int { return v }")
(defn run [] -> int (panic 3))`,
        `(package main)
(defn run [panic: (fn [v: int] -> int)] -> int (panic 3))`,
        `(package main)
(defn answer [v: int] -> int v)
(defn run [] -> int (def panic answer) (panic 3))`,
        `(package main)
(defn answer [v: int] -> int v)
(defn run [] -> int (let [panic answer] (panic 3)))`,
    }
    for source in sources {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if testing.expect(t, ok, err.message) {
            testing.expect(t, strings.contains(output, "return panic(3)"), output)
        }
    }
}
