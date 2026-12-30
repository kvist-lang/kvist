package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
empty_buffer_evidence_stops_at_growth_aliases_and_joins :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import arr "kvist:arr")
(defn fill [p: ^[dynamic]int] (arr.push! p^ 1))
(defn run [flag: bool]
  (let [xs `
    for sample in ([][2]string{
        {"(arr.empty int)]", ""},
        {"(make [dynamic]int 0)]", ""},
        {"(make [dynamic]int 0 0)]", ""},
        {"(arr.empty int 1)]", "definite"},
        {"(make [dynamic]int 1)]", "definite"},
        {"(arr.empty int)] (arr.push! xs 1)", "definite"},
        {"(arr.empty int)] (reserve &xs 8)", "definite"},
        {"(arr.empty int)] (fill &xs)", "definite"},
        {"(arr.empty int) p (addr xs)] (delete xs) (set! xs (arr.empty int)) (fill p)", "definite"},
        {"(arr.empty int)] (when flag (arr.push! xs 42))", "conservative"},
        {"(arr.empty int)] (when flag (set! xs (arr.empty int 1)))", "conservative"},
        {"(arr.empty int)] (if flag (set! xs (arr.empty int)) (set! xs (arr.empty int 0)))", ""},
    }) {
        source := strings.concatenate({prefix, sample[0], "\n    (set! xs (arr.empty int)) (delete xs)))"}, context.temp_allocator)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        found := ""
        for w in result.warnings {
            testing.expect(t, w.code == .Ownership_Overwrite && found == "", w.message)
            found = "conservative" if w.confidence == .Conservative else "definite"
        }
        testing.expectf(t, found == sample[1], "%s: expected '%s', got '%s'", sample[0], sample[1], found)
    }
}

@(test)
deferred_cleanup_follows_the_selected_array_parameter :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn finish [xs: [dynamic]int other: [dynamic]int]
  `
    suffix :: `)
(defn example []
  (let [a (make [dynamic]int) b (make [dynamic]int)]
    (delete a)
    (delete b)
    (set! a (make [dynamic]int 2))
    (set! b (make [dynamic]int 2))
    (defer (finish :other b :xs a))))`
    for sample in ([][2]string{
        {"(delete xs) (delete other)", ""},
        {"(delete xs)", "b"},
        {"(delete other)", "a"},
        {"(when (> (count xs) 0) (delete xs))", "ab"},
        {"(for [v xs] (when (= v 0) (return))) (delete xs)", "ab"},
    }) {
        source := strings.concatenate({prefix, sample[0], suffix}, context.temp_allocator)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expectf(t, len(result.warnings) == len(sample[1]), "%s: %v", sample[0], result.warnings)
        for w in result.warnings {
            testing.expect(t, w.code == .Ownership_Unreleased_Local, w.message)
            for name in ([]string{"a", "b"}) {
                if !strings.contains(sample[1], name) {
                    fragment := strings.concatenate({"local ", name, " "}, context.temp_allocator)
                    testing.expect(t, !strings.contains(w.message, fragment), w.message)
                }
            }
        }
    }
}
