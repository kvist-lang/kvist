package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
guarded_named_result_requires_the_same_owned_fields_on_every_exit :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Pair [left: [dynamic]int right: [dynamic]int])
(defn choose [input: [dynamic]int ok: bool] -> Pair
  (let [[hit? row] (attempt input ok)]
    (when hit? (return row))
    (delete row.left))
  (fresh input))
(defn different [input: [dynamic]int ok: bool] -> Pair
  (let [[hit? row] (attempt input ok)]
    (when hit? (return row))
    (delete row.left))
  (Pair :left input :right (make [dynamic]int 2)))
(defn discard-left [row: ^Pair] -> bool
  (delete row^.left)
  true)
(defn computed [input: [dynamic]int ok: bool] -> Pair
  (let [[hit? row] (attempt input ok)]
    (when (and hit? (discard-left &row)) (return row))
    (delete row.left))
  (fresh input))
(defn attempt [input: [dynamic]int ok: bool] -> [hit?: bool row: Pair]
  (return ok (fresh input)))
(defn fresh [input: [dynamic]int] -> Pair
  (Pair :left (make [dynamic]int 1) :right input))
(defn inspect [input: [dynamic]int ok: bool] -> int
  (let [a (choose input ok)
        b (different input ok)
        c (computed input ok)]
    (+ (count a.left) (count b.right) (count c.left))))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    caller := aggregate_handoff_proc_body(result.output, "inspect")
    testing.expect_value(t, strings.count(caller, "defer delete(a.left)"), 1)
    testing.expect_value(t, strings.count(caller, "delete("), 1)
    if testing.expect_value(t, len(result.warnings), 2) {
        testing.expect(t, strings.contains(result.warnings[0].message, "fields in result from different"))
        testing.expect(t, strings.contains(result.warnings[1].message, "fields in result from computed"))
    }
}

@(test)
zero_and_borrowed_struct_exits_need_no_native_cleanup :: proc(t: ^testing.T) {
    source :: `(package main)
(import text "core:strings")
(defstruct Job [title: string])
(defn job [name: string found: bool] -> Job
  (when (not found) (return (Job)))
  (Job name))
(defn mixed [name: string found: bool] -> Job
  (when (not found) (return (Job :title (text.clone name))))
  (Job :title name))
(defn other [name: string found: bool] -> Job
  (when (not found) (return (Job)))
  (Job (text.clone name)))
(defn main []
  (let [result (job "Hei" true)
        a (mixed "Hei" false)
        b (other "Hei" false)]
    (println result.title a.title b.title)))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect(t, !strings.contains(result.output, "delete("))
    if testing.expect_value(t, len(result.warnings), 2) {
        for name, i in ([]string{"mixed", "other"}) {
            testing.expect(t, strings.contains(result.warnings[i].message, fmt.tprintf("fields in result from %s", name)))
        }
    }
}

@(test)
guarded_result_cleanup_tracks_imported_producer_edits :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-exits-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(lib) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(defn inspect [input: [dynamic]int ok: bool] -> int
  (let [row (lib.step input ok)] (count row.items)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for owned, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defstruct Row [items: []int])
(defn- fresh [] -> Row (Row :items (make []int 1)))
(defn- attempt [input: [dynamic]int ok: bool] -> [row: Row hit?: bool]
  (return %s ok))
(defn step [input: [dynamic]int ok: bool] -> Row
  (let [[row hit?] (attempt input ok)]
    (when hit? (return row)))
  (fresh))`, owned ? "(fresh)" : "(Row :items (slice input 0))")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&failure)
        if !testing.expectf(t, ok, "step %d: %s", i, failure.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        caller := aggregate_handoff_proc_body(graph.root.output, "inspect")
        testing.expectf(t, strings.count(caller, "delete(row.items)") == (owned ? 1 : 0), "step %d: %s", i, caller)
    }
}

@(test)
callbacks_capture_elements_of_imported_string_splits :: proc(t: ^testing.T) {
    source :: `(package main)
(import text "core:strings")
(defn main []
  (let [parts (text.split "a:b" ":") :defer
        component (get parts 0)
        n (find-index (fn [x: string] -> bool (= x component)) ([]string ["b" "a"]))]
    (println n))
  (let [key "a:b"
        [part valid] (text.split_iterator (addr key) ":")
        n (find-index (fn [x: string] -> bool (and valid (= x part))) ([]string ["b" "a"]))]
    (println n))
  (let [[lines split-err] (text.split "a:b" ":")]
    (when (= split-err nil)
      (let [[first-line _] lines
            n (find-index (fn [x: string] -> bool (= x first-line)) lines)]
        (println n))
      (delete lines))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "proc(component: string, x: string)"), output)
    testing.expect(t, strings.contains(output, "valid: bool") && strings.contains(output, "part: string"), output)
    testing.expect(t, strings.contains(output, "lines, split_err := text.split("), output)
    testing.expect(t, strings.contains(output, "proc(first_line: string, x: string)"), output)
    testing.expect_value(t, strings.count(output, "delete(lines)"), 1)
    testing.expect_value(t, strings.count(output, "delete(parts)"), 1)
    testing.expect(t, !strings.contains(output, "delete(part)"))
    testing.expect(t, !strings.contains(output, "delete(component)"))
}
