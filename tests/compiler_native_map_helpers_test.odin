package tests

import "core:strings"
import "core:fmt"
import "core:os"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
native_map_functions_need_an_explicit_import :: proc(t: ^testing.T) {
    path, have_path := repo_temp_test_path(".tmp-map-functions.kvist")
    if !testing.expect(t, have_path) { return }
    defer delete(path)
    for source, i in ([]string{
        `(package main) (defn main [] (println 7))`,
        `(package main) (import m "kvist:core") (defn select-keys [] -> int 1)`,
        `(package main) (import "kvist:core" :refer [select-keys update-vals reduce-kv merge-with])`,
    }) {
        output, issue, ok := kvist.editor_symbols_source(path, source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer delete(output)
        testing.expect(t, strings.contains(output, "kvist helper\tget\t"))
        testing.expect(t, !strings.contains(output, "kvist helper\tcomp\t"))
        testing.expect(t, !strings.contains(output, "kvist helper\tselect-keys\t"))
        testing.expect(t, !strings.contains(output, "kvist helper\tupdate-vals\t"))
        testing.expect_value(t, strings.contains(output, "kvist package\tselect-keys\t"), i == 2)
        testing.expect_value(t, strings.contains(output, "kvist package\tupdate-vals\t"), i == 2)
        for label in ([]string{"merge-with", "reduce-kv"}) {
            testing.expect(t, !strings.contains(output, fmt.tprintf("kvist helper\t%s\t", label)))
            testing.expect_value(t, strings.contains(output, fmt.tprintf("kvist package\t%s\t", label)), i == 2)
            testing.expect_value(t, strings.contains(output, fmt.tprintf("kvist package\tm.%s\t", label)), i == 1)
        }
        if i == 1 {
            testing.expect(t, strings.contains(output, "proc\tselect-keys\t"))
            testing.expect(t, strings.contains(output, "kvist package\tm.select-keys\t"))
            testing.expect(t, strings.contains(output, "kvist package\tm.update-vals\t"))
        }
    }
}

@(test)
native_map_functions_keep_static_callbacks_and_local_shadowing :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:core" :as c :refer [select-keys update-vals])
(defn zero? [n: int] -> bool (= n 0))
(defn demo [m: map[int]int] -> bool
  (let [chosen (select-keys m ([]int [1]))
        flags (update-vals chosen zero?)
        select-keys 42
        other (c.select-keys m ([]int [select-keys]))]
    (and (get flags 1 false) (empty? other))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for text in ([]string{
        "$f: proc(x: V) -> $U", "chosen := c__select_keys(m, []int{1})",
        "flags := c__update_vals(chosen, zero_p)", "select_keys := 42",
        "other := c__select_keys(m, []int{select_keys})",
    }) {
        testing.expect(t, strings.contains(output, text), text)
    }
}

@(test)
fresh_plain_map_can_leave_a_deferred_source_scope :: proc(t: ^testing.T) {
    source :: `(package main)
(import c "kvist:core")
(defstruct Item [id: int])
(defn select-items [] -> map[int]Item
  (let [m (map[int]Item {1 (Item 4)}) :defer]
    (c.select-keys m ([]int [1]))))
(defn zero? [n: int] -> bool (= n 0))
(defn flags [] -> map[int]bool
  (let [m (map[int]int {1 0}) :defer]
    (c.update-vals m zero?)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "defer delete(m)"), 2)
    for invalid in ([]string{
        `(package main)
(defn pass [m: map[int]int] -> map[int]int m)
(defn result [] -> map[int]int (let [m (map[int]int {1 2}) :defer] (pass m)))`,
        `(package main)
(import c "kvist:core")
(import text "core:strings")
(defn result [m: map[string]int] -> map[string]int
  (let [name (text.clone "key") :defer] (c.select-keys m ([]string [name]))))`,
        `(package main)
(defn wrap [xs: []int] -> map[int][]int (map[int][]int {1 xs}))
(defn result [] -> map[int][]int (let [xs (make []int 2) :defer] (wrap xs)))`,
    }) {
        code, err, accepted := kvist.compile_source(invalid)
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !accepted && strings.contains(err.message, "returned value depends"), "%s %s", invalid, err.message)
    }
}

@(test)
compact_map_values_preserve_slice_and_array_types :: proc(t: ^testing.T) {
    for spelling in ([]string{"map[int][]byte", "^map[int][dynamic]int", "map[string][2]int", "map[int][][]byte"}) {
        end, valid := kvist.scan_compact_map_type(spelling, 0)
        testing.expect(t, valid && end == len(spelling), spelling)
    }
    for expression in ([]string{"map[k][i]", "map[k][i].field", "map[k][i] 3"}) {
        _, valid := kvist.scan_compact_map_type(expression, 0)
        testing.expect(t, !valid, expression)
    }
    source :: `(package main)
(defn read [bytes: []byte] -> int
  (let [m (map[int][]byte {1 bytes}) :defer] (count m)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "m := map[int][]byte{1 = bytes}"), output)
}

@(test)
temporary_table_requires_an_observing_consumer :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:core" :refer [merge-with reduce-kv])
(defn join [a: int b: int] -> int (+ a b))
(defn step [a: int k: int v: int] -> int (+ a k v))
(defn fold [left: map[int]int right: map[int]int] -> int
  (->> (merge-with join left right) (reduce-kv step 0)))`
    code, issue, compiled := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, compiled, issue.message) { return }
    testing.expect_value(t, strings.count(code, "defer delete(kvist_thread_"), 1)
    testing.expect_value(t, strings.count(code, "core__merge_with(join, left, right)"), 1)
    for extra in ([]string{
        "(opaque m)", "(opaque m) (for [k v m] (println k))",
        "(let [alias m] (opaque alias))", "(set! (get m 0) 9)",
        "(odin \"delete(m)\")", "(let [p (addr m)] (println p))",
    }) {
        bad := fmt.tprintf(`(package main)
(import c "kvist:core")
(defn opaque [m: map[int]int] (println m))
(defn walk [n: int m: map[int]int] -> int
  (for [k v m] (println v)) %s n)
(defn run [m: map[int]int] -> int (walk 5 (c.select-keys m [1])))`, extra)
        output, err, ok := kvist.compile_source(bad)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "owned result"), "%s %s", extra, err.message)
    }
    for args in ([]string{"m local", "local m"}) {
        bad := fmt.tprintf(`(package main)
(import c "kvist:core")
(import text "core:strings")
(defn join [a: int b: int] -> int (+ a b))
(defn result [m: map[string]int] -> map[string]int
  (let [label (text.clone "key") :defer local (map[string]int %s) :defer]
    (c.merge-with join %s)))`, "{label 0}", args)
        output, err, ok := kvist.compile_source(bad)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "returned value depends"), "%s %s", bad, err.message)
    }
}

@(test)
temporary_table_rechecks_imported_iteration :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-fold-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(lib) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import c "kvist:core")
(import lib "./lib")
(defn run [m: map[int]int] -> int (lib.sum 4 (c.select-keys m [1])))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for observes, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn sum [n: int m: map[int]int] -> int
  (let [s n] (for [k v m] (set! s (+ s v))) (println %s) s))`, observes ? "n" : "m")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        defer kvist.package_emit_result_delete(&graph)
        if !testing.expect(t, ok == observes, issue.message) { continue }
        if !observes {
            testing.expect(t, strings.contains(issue.message, "owned result"), issue.message)
            continue
        }
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expect_value(t, strings.count(graph.root.output, "defer delete(kvist_thread_"), 1)
    }
}
