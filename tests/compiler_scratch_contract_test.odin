package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

check_scratch_contract :: proc(t: ^testing.T, prefix, body: string, escapes: bool) {
    source := strings.concatenate({prefix, body})
    defer delete(source)
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expectf(t, ok != escapes && (ok || strings.contains(err.message, "borrowed reduction item")),
                    "%s: %s", body, err.message)
}

@(test)
scratch_follows_declared_receiver_and_projection :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn display [src: (coll.Reducible $C $T), $convert: (fn [x: T] -> $U)] -> [dynamic]U
  (coll.collect convert src))
(defn first-hit [src: (coll.Reducible $C $T), $read: (fn [x: T] -> [v: $U ok: bool])] -> [v: U ok: bool]
  (coll.some read src))
(defn select [src: (coll.Reducible $C $T), n: int] -> [dynamic]T
  (coll.take n src))
(defn read [x: []int] -> []int x[:])
(defn detached [x: []int] -> []int (zero []int))
(defn count-one [x: int] -> int x)
(def projecting (overload count-one read))
(def safe (overload count-one detached))
(defn hit [x: []int] -> [v: []int ok: bool] (return x true))
(defn miss [x: []int] -> [v: []int ok: bool] (return (zero []int) (> (len x) 0)))
`
    for sample in ([]struct{body: string, escapes: bool}{
        {`(defn test [] -> [dynamic][]int (display (Scratch 1) read))`, true},
        {`(defn test [] -> [dynamic][]int (display (Scratch 1) detached))`, false},
        {`(defn test [] -> [dynamic][]int (display (Scratch 1) projecting))`, true},
        {`(defn test [] -> [dynamic][]int (display (Scratch 1) safe))`, false},
        {`(defn test [] -> [dynamic][]int (select (Scratch 1) 1))`, true},
        {`(defn test [] -> []int (let [[x _] (first-hit (Scratch 1) hit)] x))`, true},
        {`(defn test [] -> []int (let [[x _] (first-hit (Scratch 1) miss)] x))`, false},
        {`(defn test [] -> []int (let [[x _] (some hit (Scratch 1))] x))`, true},
        {`(defn test [] -> []int (let [[x _] (some miss (Scratch 1))] x))`, false},
    }) {
        check_scratch_contract(t, prefix, sample.body, sample.escapes)
    }
}

@(test)
scratch_tracks_accumulators_and_grouped_items :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn newest [previous: []int, x: []int] -> []int x)
(defn previous [prior: []int, x: []int] -> []int prior)
(defn width [x: []int] -> int (len x))
(defn buckets [src: (coll.Reducible $C $T), $key: (fn [x: T] -> $K)] -> (map K (dynamic T))
  (coll.group-by key src))
(defn summarize [src: (coll.Reducible $C $T), $step: (fn [acc: $A, x: T] -> A), start: A] -> A
  (reduce step start src))
`
    for sample in ([]struct{body: string, escapes: bool}{
        {`(defn test [] -> []int (summarize (Scratch 1) newest (zero []int)))`, true},
        {`(defn test [] -> []int (summarize (Scratch 1) previous (zero []int)))`, false},
        {`(defn test [] -> [dynamic][]int (reductions newest (zero []int) (Scratch 1)))`, true},
        {`(defn test [] -> [dynamic][]int (reductions previous (zero []int) (Scratch 1)))`, false},
        {`(defn test [] -> (map int (dynamic []int)) (buckets (Scratch 1) width))`, true},
        {`(defn test [xs: [][]int] -> (map int (dynamic []int)) (buckets xs width))`, false},
    }) {
        check_scratch_contract(t, prefix, sample.body, sample.escapes)
    }
}

@(test)
scratch_rechecks_imported_projection_bodies :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, problem := os.make_directory_temp("", "kvist-scratch-projection-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    if !testing.expect(t, os.make_directory(lib) == nil && os.make_directory(cache) == nil) { return }
    source, _ := strings.replace_all(scratch_adapter, "(package main)", "(package main)\n(import lib \"./lib\")", context.temp_allocator)
    source = strings.concatenate({source, `
(defn select [] -> []int
  (let [[value ok] (some lib.pick (Scratch 1))] value))`}, context.temp_allocator)
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for borrowed, i in ([]bool{false, false, true, false}) {
        code := fmt.tprintf(`(package lib)
(defn pick [x: []int] -> [v: []int ok: bool] (return %s true))`, borrowed ? "x" : "(zero []int)")
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil) { return }
        graph, err, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&err)
        if ok {
            defer kvist.package_emit_result_delete(&graph)
            if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        }
        testing.expectf(t, ok != borrowed && (ok || strings.contains(err.message, "borrowed reduction item")),
                        "revision %d: %s", i, err.message)
    }
}
