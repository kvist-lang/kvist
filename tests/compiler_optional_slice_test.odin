package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

OPTIONAL_VIEW :: `(package main)
(defn read [xs: []int hit: bool] -> [result: []int ok: bool]
  (return xs hit))
`

@(test)
optional_slice_tracks_both_return_paths :: proc(t: ^testing.T) {
    for expr in ([]string{
        "(or-else (read buf[:] hit) other)",
        "(or-else (read other hit) buf[:])",
        "(or-else (read :hit hit :xs buf[:]) other)",
    }) {
        source := strings.concatenate({OPTIONAL_VIEW,
            "(defn escape [hit: bool other: []int] -> []int (let [buf ([3]int [1 2 3])] ", expr, "))"})
        defer delete(source)
        check_local_escape(t, source, "buf", expr)
    }
    for expr in ([]string{
        "(or-else (read ([]int [1 2]) hit) other)",
        "(or-else (read other hit) ([]int [1 2]))",
    }) {
        source := strings.concatenate({OPTIONAL_VIEW, "(defn escape [hit: bool other: []int] -> []int (return ", expr, "))"})
        defer delete(source)
        out, err, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && err.code == .Ownership_Borrowed_Escape, err.message)
        if testing.expect(t, err.note != nil, source) {
            testing.expect_value(t, source[err.note.span.start:err.note.span.end], "([]int [1 2])")
        }
    }

    // Once a binding merges two different owners the audit preserves
    // the local source without treating the selected owner as certain.
    aliases :: OPTIONAL_VIEW + `
(defn via-reader [hit: bool other: []int] -> []int
  (let [buf ([3]int [1 2 3]) view (or-else (read buf[:] hit) other)] view))
(defn via-fallback [hit: bool other: []int] -> []int
  (let [buf ([3]int [1 2 3]) view (or-else (read other hit) buf[:])] view))`
    report, issue, valid := kvist.compile_source_with_map(aliases)
    defer kvist.compile_error_delete(&issue)
    defer delete(report.output)
    defer kvist.source_map_slice_delete(report.source_map)
    defer kvist.compile_warning_slice_delete(report.warnings)
    if !testing.expect(t, valid, issue.message) { return }
    testing.expect_value(t, len(report.warnings), 2)
    for warning in report.warnings {
        testing.expect(t, warning.code == .Ownership_Borrowed_Escape && warning.confidence == .Conservative)
    }
}

@(test)
optional_slice_requires_explicit_ownership :: proc(t: ^testing.T) {
    header :: OPTIONAL_VIEW + `
(defn fresh [hit: bool] -> [value: []int ok: bool] (return (make []int 3) hit))
(defn mixed [xs: []int hit: bool] -> [value: []int ok: bool]
  (if hit (return (make []int 3) true) (return xs false)))
(defn choose [xs: []int hit: bool] -> []int `
    for example in ([][3]string{
        {"(or-else (fresh hit) xs)", "owned slice result", "(fresh hit)"},
        {"(or-else (mixed xs hit) xs)", "owned slice result", "(mixed xs hit)"},
        {"(or-else (read xs hit) (make []int 2))", "owned fallback", "(make []int 2)"},
    }) {
        source := strings.concatenate({header, example[0], ")"})
        defer delete(source)
        out, err, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok && strings.contains(err.message, example[1]), example[0]) { continue }
        testing.expect_value(t, source[err.span.start:err.span.end], example[2])
    }
}

@(test)
optional_slice_allows_in_scope_views :: proc(t: ^testing.T) {
    source :: OPTIONAL_VIEW + `
(defn select [x: []int y: []int hit: bool] -> [v: []int ok: bool] (return y hit))
(defn choose [xs: []int other: []int hit: bool] -> []int
  (let [buf ([3]int [1 2 3])]
    (or-else (select buf[:] xs hit) other)))
(defn size [hit: bool] -> int
  (let [buf ([3]int [1 2 3]) view (or-else (read buf[:] hit) ([]int []))]
    (len view)))
(defn shadow [$read: (fn [n: int] -> [v: int ok: bool])] -> int
  (or-else (read 1) 7))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.count(result.output, " or_else "), 3)
}

@(test)
optional_managed_and_owned_results :: proc(t: ^testing.T) {
    for sample in ([][2]string{
        {`(defn read [ok: bool] -> [value: Data ok: bool] (return [1 2] ok))
(defn main [] (let [empty: Data [] x: Data (or-else (read false) empty)] (println x)))`, "managed result"},
        {`(import strings "core:strings")
(defn read [ok: bool] -> [value: string ok: bool] (return (strings.clone "abc") ok))
(defn main [] (let [x (or-else (read false) "")] (println x)))`, "owned string"},
    }) {
        source := strings.concatenate({"(package main)\n", sample[0]})
        defer delete(source)
        out, err, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, sample[1]), err.message)
    }
}
