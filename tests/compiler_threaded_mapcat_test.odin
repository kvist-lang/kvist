package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
thread_last_mapcat_uses_into_transform :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := `(package main)
(defstruct Row [id: int])
(def Tx (dynamic int))
(defn pair [id: int] -> Tx (Tx [id id]))
(defn close [ids: []int] -> Tx (->> ids (mapcat pair) (into Tx)))
(defn selected [rows: []Row] -> Tx
  (->> rows (map .id) (mapcat pair) (take 3) (into Tx)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 2)
    testing.expect_value(t, strings.count(output, "for kvist_item in kvist_source"), 2)
    testing.expect(t, !strings.contains(output, "into_array__kvist_mapping"))
}

@(test)
thread_last_mapcat_preserves_ordinary_calls :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, err := os.make_directory_temp("", "kvist-threaded-mapcat-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(main, "(package main)") == nil) { return }
    for sample in ([]struct{query, expected, declaration: string}{
        {`(->> ids (mapcat f) (into (seed)) (count))`, `(odin-call "len" (into (seed) (mapcat f) ids))`, ""},
        {`(->> ids (mapcat f) (into seed (map g)))`, "(mapcat f ids)", ""},
        {`(->> ids (mapcat f) (into seed))`, "(mapcat f ids)", "(defn mapcat [x: int xs: []int] -> []int xs)"},
        {`(let [mapcat alt] (->> ids (mapcat f) (into seed)))`, "(mapcat f ids)", ""},
        {`(let [into alt] (->> ids (mapcat f) (into seed)))`, "(into seed (mapcat f ids))", ""},
        {`(->> ids (map f) (into seed))`, "__map f ids)", ""},
        {`(->> ids (other.mapcat f) (into seed))`, "(other.mapcat f ids)", ""},
    }) {
        result, issue, ok := kvist.macroexpand_eval_path_with_map(main, sample.query, sample.declaration)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expectf(t, strings.contains(result.output, sample.expected), "%s: %s", sample.query, result.output)
    }
}

@(test)
thread_last_uses_transform_grammar_and_consumer_slots :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for sample in ([]struct{query, expected: string}{
        {`(->> ids (distinct-by f) (into seed))`, `(into seed (distinct-by f) ids)`},
        {`(->> ids (take 2) (transduce + 0))`, `(transduce (take 2) + 0 ids)`},
        {`(->> ids (distinct) (mapcat f) (transduce + 0))`, `(transduce (comp (distinct) (mapcat f)) + 0 ids)`},
        {`(->> ids xf (take 2) (into seed))`, `(into seed (comp xf (take 2)) ids)`},
        {`(->> ids xf (transduce + 0))`, `(transduce xf + 0 ids)`},
        {`(->> ids xf (transform-into! dst))`, `(transform-into! dst xf ids)`},
        {`(->> ids (mapcat f) (into seed) xf (transduce + 0))`, `(transduce xf + 0 (into seed (mapcat f) ids))`},
        {`(->> ids (take 2) (into seed))`, `(into seed (take 2 ids))`},
        {`(->> ids (map f) (transduce xf + 0))`, `(transduce xf + 0 (map f ids))`},
        {`(->> ids (mapcat f) (other.into seed))`, `(other.into seed (mapcat f ids))`},
        {`(->> ids (distinct-by f g) (into seed))`, `(into seed (distinct-by f g ids))`},
        {`(->> ids (mapcat f) custom (take 2) (transduce + 0))`, `(transduce (take 2) + 0 (custom (mapcat f ids)))`},
        {`(let [xf alt] (->> ids xf (into seed)))`, `(into seed (xf ids))`},
        {`(let [transduce alt] (->> ids (take 2) (transduce + 0)))`, `(transduce + 0 (take 2 ids))`},
    }) {
        result, issue, ok := kvist.macroexpand_eval_source_with_map("(package main) (deftransform xf (take 2))", sample.query)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expectf(t, strings.contains(result.output, sample.expected), "%s: %s", sample.query, result.output)
    }
}

@(test)
thread_last_declared_transform_compiles_in_package_and_eval :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := `(package main)
(defn twice [x: int] -> int (* x 2))
(deftransform- scaled (map twice) (take 2))
(defn subtotal [ids: []int] -> int (->> ids scaled (transduce + 0)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "for kvist_item in kvist_source"), 1)
    eval, failure, valid := kvist.compile_eval_source(source, `(->> ([]int [1 2 3]) scaled (transduce + 0))`)
    defer delete(eval)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, valid, failure.message) { return }
    testing.expect_value(t, strings.count(eval, "for kvist_item in kvist_source"), 2)
}
