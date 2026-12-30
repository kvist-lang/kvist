package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
scalar_protocol_methods_as_static_callbacks :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    source :: PROTOCOL_MODEL + PROTOCOL_REGISTRATION + `
(defn apply-to [$f: (fn [x: $T] -> $U) x: T] -> U (f x))
(defn main [] (println (apply-to measure (Box 7))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "apply_to(get_x, Box{7})"))
}

@(test)
scalar_protocol_callback_errors :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    hidden :: PROTOCOL_MODEL + PROTOCOL_REGISTRATION + `
(defn main [] (let [get-x 3 result (map measure ([]Box []))] (println result)))`
    out, issue, valid := kvist.compile_source(hidden)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !valid && strings.contains(issue.message, "a local hides the selected implementation"), issue.message)
    for example in ([][2]string{
        {"(count-if measure ([]Box []))", "must return bool"},
        {"(map measure ([]int []))", "no implementation of measure for int"},

        {"(transduce (filter measure) + 0 ([]Box []))", "filter transform expects bool"},
        {"(transduce (map measure) + 0 ([]int []))", "no implementation of measure for int"},
    }) {
        source := strings.concatenate({PROTOCOL_MODEL, PROTOCOL_REGISTRATION, "(defn main [] (println ", example[0], "))"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, example[1]), "%s: %s", example[0], err.message)
        testing.expect(t, err.span.start >= len(PROTOCOL_MODEL + PROTOCOL_REGISTRATION))
    }
}

@(test)
static_lookup_fallback_requires_plain_result :: proc(t: ^testing.T) {
    for example in ([]string{
        "(get-or read buf[:] 0 ([]int []))",
        "(get-or read ([]int []) 0 buf[:])",
        "(get-or allocate 1 0 ([]int []))",
        "(get-or allocate 1 1 ([]int []))",
        "(get-or allocate 1 1 :fallback ([]int []))",
    }) {
        source := strings.concatenate({`(package main)
(defn get-or [$read: (fn [xs: $C key: int] -> [item: $V found: bool])
              xs: C key: int fallback: V] -> V
  (let [[item found] (read xs key)] (if found item fallback)))
(defn read [xs: []int k: int] -> [result: []int ok: bool] (return xs true))
(defn allocate [n: int k: int] -> [result: []int ok: bool] (return (make []int n) (= n k)))
(defn escaped [] -> []int
  (let [buf ([3]int [1 2 3])] `, example, "))"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "lookup with a fallback requires a plain result"), "%s: %s", example, err.message)
        testing.expect_value(t, err.span.start, strings.last_index(source, example) + len("(get-or "))
    }
}
