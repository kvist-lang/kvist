package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
core_traversals_discovered_without_other_collection_calls :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for directive in ([]string{"", `(import "kvist:core" :refer [reductions run!])`}) {
        source := strings.concatenate({"(package main)\n", directive, `
(defn show! [x: int] (discard x))
(defn check [xs: []int]
  (let [totals (reductions + 0 xs)]
    (run! show! totals)))`})
        defer delete(source)
        testing.expect(t, kvist.source_may_use_core_collections(source, false))
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect(t, !strings.contains(output, "kvist_data_"))
        testing.expect(t, strings.contains(output, "kvist_core_coll__running_sum"))
        testing.expect(t, strings.contains(output, "kvist_core_coll__run_bang"))
    }
}

@(test)
core_traversals_leave_application_names_alone :: proc(t: ^testing.T) {
    source :: `(package main)
(defn- run! [x: int] -> int (+ x 1))
(defn reductions [x: int] -> int (run! x))
(defn check [] -> int (reductions 10))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, !strings.contains(output, "kvist_core_coll__"))
    testing.expect(t, strings.contains(output, "return run_bang(x)"))
    testing.expect(t, strings.contains(output, "return reductions(10)"))
}
