package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
array_reader_uses_selected_parameter_effects :: proc(t: ^testing.T) {
    source :: `(package main)
(def Events (dynamic int))
(defn positive? [x: int] -> bool (> x 0))
(defn tally [xs: [dynamic]int skip: int] -> int
  (transduce (comp (drop skip) (filter positive?)) + 0 xs))
(defn inspect [vals: Events] -> int (tally :skip 0 :xs vals))
(defn close-period [rows: Events] -> int
  (let [n (count rows)] (+ n (inspect rows))))
(defn release-list [rows: Events] -> Events
  (let [n (count rows) result (make Events 0 n)]
    (for [x rows] (append (addr result) x))
    result))
(defn close-batch [prefix: Events rows: []int] -> Events
  (let [n (count prefix)] (into prefix (take n) rows)))
(defn main []
  (let [items (Events [3 4 5])
        sum (close-period items)
        clone (release-list items)
        more (close-batch items ([]int [1 2]))]
    (println sum items[0] clone more)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expectf(t, len(result.warnings) == 0, "%v", result.warnings)
    for name in ([]string{"items", "clone", "more"}) {
        testing.expect_value(t, strings.count(result.output, fmt.tprintf("(&%s, &kvist_owner_", name)), 1)
    }
}

@(test)
array_reader_preserves_unknown_and_destructive_calls :: proc(t: ^testing.T) {
    for body in ([]string{
        "(delete xs) 1",
        "(let [alias xs] (delete alias)) 1",
        "(when (= (len xs) 0) (delete xs)) 1",
        "(discard (read-length xs)) (consume xs)",
        "(consume :ys xs)",
        "(let [read-length consume] (read-length xs))",
        "(let [len consume] (len xs))",
        "(cycle xs)",
        `(odin "delete(xs)") 1`,
        "(transduce (map (fn [x: int] -> int (+ x (count xs)))) + 0 xs)",
    }) {
        source := fmt.tprintf(`(package main)
(def Events (dynamic int))
(defn consume [ys: Events] -> int (delete ys) 1)
(defn read-length [ys: Events] -> int (count ys))
(defn cycle [ys: Events] -> int (if (= (len ys) 1) 1 (cycle ys)))
(defn close-period [xs: Events] -> int %s)
(defn main []
  (let [values (Events [2 3 4]) n (close-period values)]
    (println n values[0])))`, body)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", body, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expectf(t, !strings.contains(result.output, "(&values, &kvist_owner_"), "%s: %s", body, result.output)
        warned := false
        for warning in result.warnings {
            if warning.code == .Ownership_Use_After_Transfer { warned = true }
        }
        testing.expectf(t, warned, "%s: %v", body, result.warnings)
    }
}

@(test)
array_reader_rechecks_transitive_imports :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-array-read-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    if !testing.expect(t, os.make_directory(lib) == nil && os.make_directory(cache) == nil) { return }
    source :: `(package main)
(import lib "./lib")
(defn report []
  (let [rows ([dynamic]int [2 3]) n (lib.close-summary rows)]
    (println n)))`
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for reads, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn- count-rows [xs: [dynamic]int] -> int %s)
(defn- total [items: [dynamic]int] -> int (count-rows items))
(defn close-summary [rows: [dynamic]int] -> int (total rows))`, reads ? "(len xs)" : "(delete xs) 1")
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil) { return }
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expectf(t, strings.count(graph.root.output, "(&rows, &kvist_owner_") == (reads ? 1 : 0), "%d: %s", i, graph.root.output)
    }
}
