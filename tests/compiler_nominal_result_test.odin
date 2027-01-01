package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
distinct_keys_select_plain_and_borrowed_results_before_try :: proc(t: ^testing.T) {
    for members in ([]string{"title cost", "cost title"}) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(def Title (distinct int))
(def Cost (distinct int))
(def Caption Title)
(defn title [s: string k: Title] -> [v: string ok: bool] (return s true))
(defn cost [s: string k: Cost] -> [v: int ok: bool] (return (int k) true))
(def field (overload %s))
(defn number [key: Cost] -> [n: int ok: bool]
  (let [n (try (field "" key))] (return n true)))
(defn text [key: Caption] -> [n: int ok: bool]
  (let [s (strings.clone "abc") v (try (field s key))]
    (delete s)
    (return (len v) true)))`, members)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.count(result.output, " := field("), 2)
        if !testing.expect_value(t, len(result.warnings), 1) { continue }
        warning := result.warnings[0]
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, source[warning.span.start:warning.span.end], "v")
        rows, error, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(rows)
        defer kvist.compile_error_delete(&error)
        if !testing.expect(t, inspected, error.message) { continue }
        testing.expect(t, strings.contains(rows, "\tfield\tgroup\tfield\t"), rows)
        testing.expect(t, strings.contains(rows, "\tfield\tborrow\ttitle\t"), rows)
        testing.expect(t, strings.contains(rows, "result v borrows argument 1 (s)"), rows)
    }
}

@(test)
distinct_keys_require_a_unique_member_and_proven_storage :: proc(t: ^testing.T) {
    for sample in ([]struct{other, key, body, message: string}{
        {"Title", "Title", "(return s true)", "known result signature"},
        {"Cost", "int", "(return s true)", "known result signature"},
        {"$T", "Title", "(return s true)", "known result signature"},
        {"Cost", "Title", "(if (= s \"\") (return (strings.clone s) false) (return s true))", "cannot prove cleanup"},
    }) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(def Title (distinct int))
(def Cost (distinct int))
(defn title [s: string k: Title] -> [v: string ok: bool] %s)
(defn cost [s: string k: %s] -> [v: int ok: bool] (return 1 true))
(def field (overload cost title))
(defn text [s: string key: %s] -> [v: string ok: bool]
  (let [x (try (field s key))] (return x true)))`, sample.body, sample.other, sample.key)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, sample.message), "%s/%s: %s", sample.other, sample.key, issue.message)
    }
}
