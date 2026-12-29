package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
slice_of_parameter_storage_needs_an_address :: proc(t: ^testing.T) {
    for example in ([]struct{ty, expr: string, valid: bool}{
        {"Batch", "(slice p.ops 0 p.n)", false},
        {"Batch", "p.ops[:]", false},
        {"[2]int", "p[1:]", false},
        {"Batch", "(let [ops p.ops] (slice ops 0 p.n))", true},
        {"Batch", "(let [p p] p.ops[:])", true},
        {"^Batch", "p.ops[:]", true},
        {"Indirect", "p.batch.ops[:]", true},
        {"[]int", "p[:]", true},
        {"[dynamic]int", "(slice p 0)", true},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Batch [ops: [2]int n: int])
(defstruct Indirect [batch: ^Batch])
(defn total [items: []int] -> int (len items))
(defn demo [p: %s] -> int (total %s))`, example.ty, example.expr)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == example.valid, "%s %s %s", example.ty, example.expr, err.message)
        if !example.valid {
            testing.expect(t, strings.contains(err.message, "by-value parameter") && strings.contains(err.message, "local with let"), err.message)
            testing.expect(t, strings.has_prefix(source[err.span.start:], "p"), example.expr)
        }
    }
}

@(test)
returning_a_map_pipeline_cleans_the_owned_receiver_once :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:core" :refer [select-keys update-vals])
(defn active? [n: int] -> bool (> n 0))
(defn flags [m: map[string]int ks: []string] -> map[string]bool
  (-> m (select-keys ks) (update-vals active?)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "defer delete(kvist_thread_"), 1)
    testing.expect(t, strings.contains(output, "return core__update_vals(kvist_thread_"), output)
    for body in ([]string{
        "(defn pass [m: map[int]int] -> map[int]int m)",
        "(defn pass [m: map[int]int] -> map[int][]int (make map[int][]int))",
    }) {
        bad := fmt.tprintf(`(package main)
(import c "kvist:core")
%s
(defn use [m: map[int]int] -> %s (pass (c.select-keys m [1])))`, body,
            "map[int][]int" if strings.contains(body, "[]int") else "map[int]int")
        code, err, compiled := kvist.compile_source(bad)
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !compiled && strings.contains(err.message, "owned result"), err.message)
    }
}

@(test)
local_string_sequences_copy_descriptors_without_consuming_their_owner :: proc(t: ^testing.T) {
    for ty in ([]string{"[]string", "[2]string"}) {
        source := fmt.tprintf(`(package main)
(import text "core:strings")
(defn main [] (let [request (text.clone "one") :defer suites (%s [request "two"])]
  (println request suites[0])))`, ty)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expect_value(t, len(result.warnings), 0)
        testing.expect_value(t, strings.count(result.output, "delete(request)"), 1)
    }
}
