package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Compile only. Each fixture deliberately reads a view after deletion.
check_result_reports :: proc(t: ^testing.T, source, read: string, details, rows: []string, owns_text := true) {
    dir, problem := os.make_directory_temp("", "kvist-generic-origins-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    result, issue, compiled := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, compiled, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, strings.count(result.output, "delete(s)"), 1 if owns_text else 0)
    testing.expect(t, !strings.contains(result.output, "delete(view)") && !strings.contains(result.output, "delete(v)"), result.output)
    if testing.expect_value(t, len(result.warnings), 1) {
        warning := result.warnings[0]
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, warning.span.start, strings.index(source, read))
    }
    editor, err, ok := kvist.editor_symbols_source(path, source)
    defer delete(editor)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for detail in details { testing.expect(t, strings.contains(editor, detail), editor) }
    calls, failure, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, valid, failure.message) { return }
    for row in rows { testing.expect(t, strings.contains(calls, row), calls) }
}

@(test)
generic_slice_origins_survive_type_parameter_renaming :: proc(t: ^testing.T) {
    source :: `(package main)
(import text "core:strings")
(defn parts [a: []$T b: []T flag: bool] -> [label: string view: []T ok: bool]
  (return (text.clone "row") b[1:] flag))
(defn relay [x: []$U y: []U flag: bool] -> [copy: string window: []U ok: bool]
  (parts :flag flag :a y :b x))
(defn test [good: bool] -> [n: int ok: bool]
  (let [xs ([dynamic]int [4 5]) ys ([dynamic]int [1 2])
        [s view] (try (relay xs[:] ys[:] good))]
    (delete xs)
    (println view[0])
    (delete ys)
    (return (count s) true)))`
    check_result_reports(t, source, "view[0]",
        []string{"result-owned=0;result-borrowed=1:1", "result-owned=0;result-borrowed=1:0"},
        []string{"result copy requires delete", "result window borrows argument 1 (xs)", "result view borrows argument 3 (x)"})
}

@(test)
constraint_selection_keeps_per_result_facts :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:protocols" :refer [extend-type])
(import text "core:strings")
(defprotocol Policy
  (left? [x: $Self] -> bool))
(defstruct Choice [first: bool])
(defn- pick [c: Choice] -> bool c.first)
(extend-type Choice Policy (left? pick))
(defn route [p: (Policy $P) a: []int b: []int good: bool] -> [label: string view: []int ok: bool]
  (if (left? p)
    (return (text.clone "a") a[:] good)
    (return (text.clone "b") b[:] good)))
(defn test [good: bool] -> [n: int ok: bool]
  (let [xs ([dynamic]int [4 5]) ys ([dynamic]int [1 2])
        [s view] (try (route (Choice true) xs[:] ys[:] good))]
    (delete xs)
    (println view[0])
    (delete ys)
    (return (count s) true)))`
    check_result_reports(t, source, "view[0]",
        []string{"result-owned=0;result-may-borrow=1:1;result-may-borrow=1:2"},
        []string{"route -> Policy.left?", "result view may borrow argument 2 (xs)", "result view may borrow argument 3 (ys)"})
}

@(test)
reassignment_retains_possible_sources_without_choosing_cleanup :: proc(t: ^testing.T) {
    header :: `(package main)
(import text "core:strings")
(defn swap [x: []int y: []int good: bool] -> [label: string view: []int ok: bool]
  (let [tmp x]
    (when good (set! tmp y))
    (return (text.clone "a") tmp good)))`
    source := header + `
(defn test [good: bool] -> [n: int ok: bool]
  (let [xs ([dynamic]int [4 5]) ys ([dynamic]int [1 2])
        [s view ok] (swap xs[:] ys[:] good)]
    (delete xs)
    (println view[0])
    (delete ys)
    (return (count s) ok)))`
    check_result_reports(t, source, "view[0]",
        []string{"result-owned=0;result-uncertain=1;result-reassigned=1:tmp"},
        []string{"result view has no fixed origin after set! on tmp", "result view may borrow argument 1 (xs)", "result view may borrow argument 2 (ys)"})
    invalid := header + `
(defn use [a: []int b: []int good: bool] -> [n: int ok: bool]
  (let [[s view] (try (swap a b good))]
    (return (+ (count s) (len view)) true)))`
    output, issue, ok := kvist.compile_source(invalid)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "result 2 of swap after set! on tmp"), issue.message)
}

@(test)
protocol_view_tracks_the_selected_receiver_through_a_wrapper :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defstruct Row [items: []int])
(defn from-row [row: Row] -> [part: []int valid: bool] (return row.items true))
(defprotocol Reader (read [row: $Self] -> [view: []int ok: bool] (overload from-row)))
(defn relay [x: (Reader $T)] -> [window: []int ok: bool] (read x))
(defn demo []
  (let [xs ([dynamic]int [5 8]) row (Row xs[:])
        [v ok] (relay row)]
    (delete xs)
    (println v[0] ok)))`
    check_result_reports(t, source, "v[0]", []string{"result-borrowed=0:0"},
        []string{"relay -> Reader.read", "result part borrows argument 1 (x)", "result window borrows argument 1 (row)"}, false)
}
