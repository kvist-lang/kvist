package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

write_transform_alias_packages :: proc(t: ^testing.T, dir: string) {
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
(import "kvist:coll" :as coll)
(import "kvist:protocols" :refer [extend-type])
(def Item source.Entry)
(defvar rows: []source.Entry ([]source.Entry [(Item 1)]))
(defn one [] -> []source.Entry rows)
(defstruct Batch [item: source.Entry])
(defn offer [step: (fn [a: $A item: source.Entry] -> [v: A done: bool]) init: A batch: Batch] -> A
  (let [[v _] (step init batch.item)] v))
(extend-type Batch coll.Reducible (reduce-step offer))`) == nil)
}

@(test)
transform_callbacks_accept_reexported_item_types :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-transform-alias-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    write_transform_alias_packages(t, dir)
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

@(test)
transform_destinations_accept_reexported_item_types :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-into-alias-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    write_transform_alias_packages(t, dir)
    entry := fmt.tprintf("%s/main.kvist", dir)
    for input in ([]string{"(c.one)", "(c.Batch (c.Item 1))"}) {
        source := fmt.tprintf(`(package main)
(import c "child")
(import arr "kvist:arr")
(defn main []
  (let [all (into [dynamic]c.Item (take 4) %s) :defer]
    (println (len all))
    (arr.into! all (take 1) %s)))`, input, input)
        testing.expect(t, os.write_entire_file_from_string(entry, source) == nil)
        output, issue, ok := kvist.compile_path(entry)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", input, issue.message) { continue }
        testing.expect(t, strings.contains(output, "[dynamic]c__Item"), output)
    }
}

@(test)
transform_destinations_preserve_nominal_types_and_entry_fields :: proc(t: ^testing.T) {
    for sample in ([]struct{target, input: string, valid: bool}{
        {"[dynamic]Id", "ids", true},
        {"[dynamic]Payment", "ids", false},
        {"map[Id]Label", "(map.entries lookup)", true},
        {"map[Payment]Label", "(map.entries lookup)", false},
        {"map[Id]Payment", "(map.entries lookup)", false},
    }) {
        source := fmt.tprintf(`(package main)
(import map "kvist:map")
(def Invoice (distinct int))
(def Payment (distinct int))
(def Id Invoice)
(def Label string)
(defn collect [ids: []Invoice lookup: map[Invoice]string] -> %s
  (into %s (take 4) %s))`, sample.target, sample.target, sample.input)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, ok == sample.valid && (ok || strings.contains(issue.message, "but pipeline produces")),
                        "%s: %s", sample.target, issue.message)
    }
}

@(test)
transform_destinations_retain_aliased_data :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")
(import data "kvist:data")
(def Value Data)
(defn collect [xs: []Data] -> [dynamic]Value
  (let [out (into [dynamic]Value (take 1) xs)]
    (arr.into! out (take 1) xs)
    out))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "kvist_data_append_retained(&kvist_out, kvist_item)"), output)
    testing.expect(t, strings.contains(output, "kvist_data_append_retained(kvist_out, kvist_item)"), output)
}
