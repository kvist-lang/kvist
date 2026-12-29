package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
core_identity_is_one_ordinary_function :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for directive in ([]string{`(import k "kvist:core")`, `(import "kvist:core" :as k :refer [identity])`}) {
        source := strings.concatenate({"(package main)\n", directive, `
(defn check [xs: []int] -> int
  (let [ys (map identity xs)] (+ (identity ys[0]) (k.identity 2))))`})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect_value(t, strings.count(output, "kvist_core_coll__identity :: proc("), 1)
        testing.expect(t, strings.contains(output, "return kvist_core_coll__identity(kvist_arg)"))
        testing.expect(t, strings.contains(output, "kvist_core_coll__identity((ys)[0])"))
        testing.expect(t, strings.contains(output, "kvist_core_coll__identity(2)"))
    }
}

@(test)
core_identity_discovered_in_saved_steps_alone :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for declaration in ([]string{"def", "deftransform"}) {
        source := strings.concatenate({"(package main)\n(", declaration, ` saved (map identity))
(defn check [xs: []int] -> int (transduce saved + 0 xs))`})
        defer delete(source)
        testing.expect(t, kvist.source_may_use_core_collections(source, false))
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect(t, strings.contains(output, " := kvist_core_coll__identity(kvist_item)"))
    }
}

@(test)
core_identity_is_weak_and_does_not_load_for_shadowed_values :: proc(t: ^testing.T) {
    for source in ([]string{
        `(package main)
(defn check [identity: int] -> int (+ identity 3))`,
        `(package main)
(defn identity [x: int] -> int (+ x 1))
(defn check [xs: []int] -> int (transduce (map identity) + 0 xs))`,
    }) {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect(t, !strings.contains(output, "kvist_core_coll__"))
    }
}

@(test)
core_identity_eager_inference_also_works_for_user_functions :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(defn twice [x: $Item] -> Item (+ x x))
(defn check [xs: []int] -> [dynamic]int (map twice xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "return twice(kvist_arg)"))
}
