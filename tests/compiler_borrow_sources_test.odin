package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Only compile these examples. The rejected paths read freed memory.
@(test)
native_borrow_follows_storage_across_call_boundaries :: proc(t: ^testing.T) {
    for example in ([]struct {call, owner: string}{
        {"(suffix x[:] y[:])", "y"},
        {"(suffix :b x[:] :a y[:])", "x"},
        {"(bounded x[:] y[:])", "y"},
        {"(forward x[:] y[:])", "x"},
        {"(pick x[:] y[:] flag)", "xy"},
        {"(pick x[:] x[:] flag)", "x"},
        {"(dynamic-view x y)", "y"},
        {"(unbox x[:] box)", "y"},
        {"(suffix x[:] (if flag x[:] y[:]))", "xy"},
        {"(suffix x[:] (let [a y[:]] a))", "y"},
        {"(suffix x[:] (let [a x[:] b y[:]] b[:(len a)]))", "y"},
    }) {
        for owner in ([]string{"x", "y"}) {
            other := "x" if owner == "y" else "y"
            source := fmt.tprintf(`(package main)
(defstruct Box [items: []int])
(defn unbox [a: []int b: Box] -> []int b.items[:])
(defn suffix [a: []int b: []int] -> []int b[:])
(defn bounded [a: []int b: []int] -> []int b[:(len a)])
(defn forward [a: []int b: []int] -> []int (suffix b a))
(defn pick [a: []int b: []int choose?: bool] -> []int (if choose? a[:] b[:]))
(defn dynamic-view [a: [dynamic]int b: [dynamic]int] -> []int b[:])
(defn demo [flag: bool]
  (let [x ([dynamic]int [4])
        y ([dynamic]int [8])
        box (Box y[:])
        view %s]
    (delete %s)
    (println view[0])
    (delete %s)))`, example.call, owner, other)
            result, err, ok := kvist.compile_source_with_map(source)
            defer kvist.compile_error_delete(&err)
            if !testing.expect(t, ok, err.message) { continue }
            defer delete(result.output)
            defer kvist.source_map_slice_delete(result.source_map)
            defer kvist.compile_warning_slice_delete(result.warnings)
            expected := 1 if strings.contains(example.owner, owner) else 0
            testing.expectf(t, len(result.warnings) == expected, "%s after deleting %s: %v", example.call, owner, result.warnings)
            for warning in result.warnings {
                testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
                testing.expect(t, strings.contains(warning.message, fmt.tprintf("after owner `%s`", owner)), warning.message)
            }
        }
    }
}

@(test)
borrowed_source_changes_in_cached_package :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-borrowed-import-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(cache) == nil)
    testing.expect(t, os.make_directory(lib) == nil)
    source :: `(package main)
(import lib "lib")
(defn main []
  (let [x ([dynamic]int [4]) y ([dynamic]int [8])
        view (lib.choose x[:] y[:])]
    (delete y)
    (println view[0])
    (delete x)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for input, i in ([]string{"b", "b", "a", "a", "b"}) {
        code := fmt.tprintf(`(package lib)
(defn- select-view [a: []int b: []int] -> []int %s[:])
(defn choose [a: []int b: []int] -> []int (select-view a b))`, input)
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/views.kvist", lib), code) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&failure)
        if !testing.expect(t, ok, failure.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 || i == 3 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expect_value(t, len(graph.root.warnings), 1 if input == "b" else 0)
        calls, issue, valid := kvist.lifetimes_calls_path(path)
        defer delete(calls)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, valid, issue.message) { return }
        testing.expect_value(t, strings.count(calls, "\tborrow\tchoose\t"), 1)
        owner := "2 (y)" if input == "b" else "1 (x)"
        testing.expect(t, strings.contains(calls, fmt.tprintf("result may borrow argument %s", owner)), calls)
    }
}

@(test)
borrowed_result_slots_track_separate_owners :: proc(t: ^testing.T) {
    for example in ([]struct {binding, owner: string}{
        {"[view _] (pair x[:] y[:])", "y"},
        {"[_ view] (pair x[:] y[:])", "x"},
        {"[view _] (checked x[:] y[:])", "y"},
        {"[_ view] (pair :b x[:] :a y[:])", "y"},
    }) {
        for owner in ([]string{"x", "y"}) {
            other := "x" if owner == "y" else "y"
            source := fmt.tprintf(`(package main)
(defn pair [a: []int b: []int] -> [left: []int right: []int] (return b[:] a[:]))
(defn checked [a: []int b: []int] -> [items: []int ok: bool] (return b[:] true))
(defn demo []
  (let [x ([dynamic]int [4]) y ([dynamic]int [8]) %s]
    (delete %s)
    (println view[0])
    (delete %s)))`, example.binding, owner, other)
            result, err, ok := kvist.compile_source_with_map(source)
            defer kvist.compile_error_delete(&err)
            if !testing.expect(t, ok, err.message) { continue }
            defer delete(result.output)
            defer kvist.source_map_slice_delete(result.source_map)
            defer kvist.compile_warning_slice_delete(result.warnings)
            expected := 1 if owner == example.owner else 0
            testing.expectf(t, len(result.warnings) == expected, "%s after deleting %s: %v", example.binding, owner, result.warnings)
            for warning in result.warnings {
                testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
                testing.expect(t, strings.contains(warning.message, fmt.tprintf("after owner `%s`", owner)), warning.message)
            }
        }
    }
}

@(test)
whole_record_transfer_does_not_hide_stale_or_partial_views :: proc(t: ^testing.T) {
    for example in ([]struct {body: string, stale: bool}{
        {`(let [w (Window buf[:])] w)`, false},
        {`(let [w (Window buf[:]) copy w] copy)`, false},
        {`(let [w (Window buf[:])] (delete buf) w)`, true},
        {`(let [w (Window buf[:])] (set! w.items buf[1:]) w)`, true},
        {`(let [w (if flag (Window buf[:]) (Window buf[1:]))] w)`, true},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Window [items: []int])
(defn make-window [flag: bool] -> Window
  (let [buf ([dynamic]int [1 2 3])] %s))`, example.body)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        stale := false
        for warning in result.warnings {
            if warning.code == .Ownership_Borrowed_Escape { stale = true }
        }
        testing.expectf(t, stale == example.stale, "%s: %v", example.body, result.warnings)
    }
}
