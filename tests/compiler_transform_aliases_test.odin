package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
transform_callbacks_accept_reexported_item_types :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-transform-alias-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"library", "child"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/library/main.kvist", dir),
        `(package library)
(defstruct Entry [n: int])`) == nil)
    // The backing array must outlive one. A slice literal in the return
    // expression would introduce a separate stack lifetime error in Odin.
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/child/main.kvist", dir),
        `(package child)
(import source "../library")
(def Item source.Entry)
(defvar rows: []source.Entry ([]source.Entry [(Item 1)]))
(defn one [] -> []source.Entry rows)`) == nil)
    entry := fmt.tprintf("%s/main.kvist", dir)
    for step in ([]string{
        "(map n)", "(map (fn [item: c.Item] -> int item.n))",
        "(map-indexed numbered)", "(keep read)", "(keep-indexed read-at)",
    }) {
        source := fmt.tprintf(`(package main)
(import c "child")
(defn n [item: c.Item] -> int item.n)
(defn sum [$project: (fn [x: c.Item] -> int)] -> int
  (transduce (map project) + 0 (c.one)))
(defn numbered [i: int item: c.Item] -> int (+ i item.n))
(defn read [item: c.Item] -> [value: int present: bool] (return item.n true))
(defn read-at [i: int item: c.Item] -> [value: int present: bool] (return (+ i item.n) true))
(defn main [] (println (transduce %s + 0 (c.one)) (sum n)))`, step)
        testing.expect(t, os.write_entire_file_from_string(entry, source) == nil)
        output, issue, ok := kvist.compile_path(entry)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", step, issue.message) { continue }
        testing.expect(t, strings.contains(output, "c__Item :: c__source__Entry"), output)
        testing.expect(t, strings.contains(output, "c__one :: proc() -> []c__source__Entry"), output)
    }
}

@(test)
transform_callbacks_keep_distinct_item_identity :: proc(t: ^testing.T) {
    for element in ([]string{"Invoice", "Payment", "int"}) {
        source := fmt.tprintf(`(package main)
(def Invoice (distinct int))
(def Payment (distinct int))
(def Id Invoice)
(defn size [ids: []Id] -> int (len ids))
(defn total [groups: [][]%s] -> int (transduce (map size) + 0 groups))`, element)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if element == "Invoice" {
            testing.expect(t, ok, issue.message)
        } else {
            testing.expect(t, !ok && strings.contains(issue.message, "transform callback expects []Id but pipeline has"), issue.message)
        }
    }
}
