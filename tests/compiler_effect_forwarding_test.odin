package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
forwarded_array_cleanup_tracks_the_actual_slot :: proc(t: ^testing.T) {
    for sample in ([]struct{body, warning: string}{
        {"(delete rows)", "b"},
        {"(delete spare)", "a"},
        {"(when ok (delete rows))", "ab"},
        {"(println (len rows))", "ab"},
    }) {
        source := fmt.tprintf(`(package main)
(defn finish [ok: bool rows: [dynamic]int spare: [dynamic]int] %s)
(defn send [a: [dynamic]int b: [dynamic]int]
  (finish :spare a :rows b :ok true))
(defn relay [x: [dynamic]int y: [dynamic]int] (send y x))
(defn example []
  (let [a (make [dynamic]int) b (make [dynamic]int)]
    (delete a)
    (delete b)
    (set! a (make [dynamic]int 2))
    (set! b (make [dynamic]int 2))
    (defer (relay :y b :x a))))`, sample.body)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expectf(t, len(result.warnings) == len(sample.warning), "%s: %v", sample.body, result.warnings)
        for warning in result.warnings {
            testing.expect(t, warning.code == .Ownership_Unreleased_Local, warning.message)
            for name in ([]string{"a", "b"}) {
                if strings.contains(sample.warning, name) { continue }
                testing.expect(t, !strings.contains(warning.message, fmt.tprintf("local %s ", name)), warning.message)
            }
        }
    }
}

@(test)
forwarded_array_updates_keep_the_callers_cleanup :: proc(t: ^testing.T) {
    for ty in ([]string{"[dynamic]int", "[]int"}) {
        source := fmt.tprintf(`(package main)
(defn set-first [n: int rows: %s] -> int (set! rows[0] n) n)
(defn write [xs: %s v: int] -> int (return (set-first v xs)))
(defn release [n: int items: %s] -> int (write :v n :xs items))
(defn main []
  (let [items (make %s 1) :defer]
    (println (release 3 items) items[0])))`, ty, ty, ty, ty)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expect_value(t, len(result.warnings), 0)
        testing.expect_value(t, strings.count(result.output, "defer delete(items)"), 1)
    }
}

@(test)
forwarded_array_inspection_does_not_reuse_a_foreign_prefix :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Row [data: [dynamic]int])
(defn dispose [rows: [dynamic]Row] (delete rows))
(defn dispose-all [rows: [dynamic]Row] (for [r rows] (delete r.data)) (delete rows))
(defn shallow [xs: [dynamic]Row] (dispose xs))
(defn deep [xs: [dynamic]Row] (dispose-all xs))
(defn run []
  (let [a (make [dynamic]Row 1) b (make [dynamic]Row 1)]
    (defer (shallow a))
    (defer (deep b))))`
    rows, issue, ok := kvist.lifetimes_locals_source("forward.kvist", source)
    defer kvist.compile_error_delete(&issue)
    defer delete(rows)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(rows, "deferred delete of a does not release a[].data"), rows)
    testing.expect(t, !strings.contains(rows, "delete of b does not release b[].data"), rows)
}

@(test)
forwarded_array_deletes_require_an_exact_call :: proc(t: ^testing.T) {
    for relay in ([]string{
        "(defn relay [xs: [dynamic]Row] (destroy xs xs))",
        "(defn relay [xs: [dynamic]Row] (destroy xs (copy xs)))",
        "(defn relay [xs: [dynamic]Row] (when (> (len xs) 0) (destroy xs nil)))",
        "(defn relay [xs: [dynamic]Row] (let [destroy skip] (destroy xs nil)))",
        "(defn relay [xs: [dynamic]Row] (bounce xs)) (defn bounce [ys: [dynamic]Row] (relay ys))",
        "(defn relay [xs: [dynamic]Row] (destroy xs (zero [dynamic]Row)) (println 0))",
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Row [data: [dynamic]int])
(defn destroy [rows: [dynamic]Row spare: [dynamic]Row] (delete rows))
(defn skip [rows: [dynamic]Row spare: [dynamic]Row] (println (len rows)))
(defn copy [rows: [dynamic]Row] -> [dynamic]Row rows)
%s
(defn run []
  (let [a (make [dynamic]Row 1)]
    (defer (relay a))))`, relay)
        rows, issue, ok := kvist.lifetimes_locals_source("forward.kvist", source)
        defer kvist.compile_error_delete(&issue)
        defer delete(rows)
        if !testing.expectf(t, ok, "%s: %s", relay, issue.message) { continue }
        testing.expectf(t, !strings.contains(rows, "delete of a does not release a[].data"), "%s: %s", relay, rows)
    }
}
