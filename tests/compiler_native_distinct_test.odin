package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
native_distinct_uses_map_per_transformation :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Row [sensor: int value: int])
(defn reading [x: int] -> Row (Row (/ x 2) x))
(def by-sensor (distinct-by .sensor))
(defn total [xs: []int] -> int
  (transduce (comp (map reading) by-sensor by-sensor (map .value)) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    when kvist.EXPERIMENTAL_EXTENSIONS {
        if !testing.expect(t, ok, err.message) { return }
        testing.expect_value(t, strings.count(output, "make(map[int]bool)"), 2)
        testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 2)
        testing.expect(t, !strings.contains(output, "kvist_data_slice_contains"), output)
    } else {
        testing.expect(t, !ok && strings.contains(err.message, "distinct-by transform currently expects Data items"), err.message)
    }
}

@(test)
native_distinct_rejects_borrowed_keys :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prelude :: `(package main)
(defstruct Nested [names: [2]string])
(defstruct Row [label: string values: []int ptr: ^int child: Nested])
(defn label [x: Row] -> string x.label)
(defn total [xs: []Row] -> int
  (transduce (comp (distinct-by `
    tail :: `) (map (fn [x: Row] -> int 1))) + 0 xs))`
    for key in ([]string{".label", ".values", ".ptr", ".child", "label", "(fn [x: Row] -> []int x.values)"}) {
        source := strings.concatenate({prelude, key, tail})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "distinct-by needs a plain value key"), err.message)
        testing.expect_value(t, err.span.start, len(prelude))
    }
}
