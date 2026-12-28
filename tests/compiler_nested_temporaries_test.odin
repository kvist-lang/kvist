package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

nested_temporary_fixture :: `(package main)
(import c "kvist:coll")
(defn cleanup [groups: (dynamic (dynamic $T))]
  (for [group groups] (delete group))
  (delete groups))
(defn batches [xs: (c.Reducible $C $T)] -> (dynamic (dynamic T))
  (experimental-result-cleanup cleanup)
  (make (dynamic (dynamic T))))
(defn shallow [xs: (c.Reducible $C $T)] -> (dynamic (dynamic T))
  (make (dynamic (dynamic T))))
(defn wrap [x: int] -> Data [x])
(defn text [x: int] -> string "ok")
(defn borrow [groups: (dynamic (dynamic int))] -> []int groups[0][:])
`

@(test)
nested_temporary_receivers_require_independent_storage :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct {body, diagnostic: string}{
        {`(defn ok [xs: []int] -> int (count (batches (map wrap xs))))`, ""},
        {`(defn bad [xs: []int] -> (dynamic (dynamic Data)) (shallow (map wrap xs)))`, "returns an owned result"},
        {`(defn bad [xs: []int] -> (dynamic (dynamic string)) (batches (map text xs)))`, "returns an owned result"},
        {`(defn bad [xs: []int] -> (dynamic (dynamic string))
            (let [groups (batches (map text xs))] groups))`, "returns an owned result"},
        {`(defn bad [xs: []int] -> []int (let [view (borrow (batches xs))] view))`, "returns an owned result"},
        {`(defn bad [xs: []int] -> [dynamic]int (let [[group] (batches xs)] group))`, "may borrow from a temporary array element"},
        {`(defn bad [xs: []int] -> [dynamic]int
            (for [group (batches xs)] (return group)) nil)`, "may borrow from a temporary array element"},
        {`(defn bad [xs: []int] -> [dynamic]int
            (for [group (batches xs) :transform (take 1)] (return group)) nil)`, "may borrow from a temporary array element"},
        {`(defn bad [xs: []int] -> []int
            (let [out: []int nil] (for [group (batches xs)] (set! out group[:])) out))`, "may borrow from a temporary array element"},
    }) {
        source := strings.concatenate({nested_temporary_fixture, sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (sample.diagnostic == ""), "%s: %s", sample.body, err.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer cleanup(kvist_thread_"), 1)
        } else {
            testing.expectf(t, strings.contains(err.message, sample.diagnostic), "%s: %s", sample.body, err.message)
        }
    }
}

@(test)
conditional_temporaries_require_one_cleanup :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: nested_cleanup_fixture + `
(defn other [groups: (dynamic (dynamic int))] (release groups))
(defn different [] -> (dynamic (dynamic int))
  (experimental-result-cleanup other) (make (dynamic (dynamic int))))
(defn trial [flag: bool borrowed: (dynamic (dynamic int))] -> int
  (let [rows `
    for sample in ([]struct{expr: string, valid: bool}{
        {`(if flag (owned) (owned))`, true},
        {`(if flag nil (owned))`, true},
        {`(if flag (owned) nil)`, true},
        {`(if flag (owned) (if flag (owned) nil))`, true},
        {`(if flag (owned) (different))`, false},
        {`(if flag borrowed (owned))`, false},
        {`(if flag (owned) borrowed)`, false},
        {`(if flag (make (dynamic (dynamic int))) (owned))`, false},
        {`(if flag nil (if flag (owned) borrowed))`, false},
    }) {
        source := strings.concatenate({prefix, sample.expr, "] (len rows)))"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == sample.valid, "%s: %s", sample.expr, err.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "release(kvist_place^)"), 1)
        } else {
            testing.expect(t, strings.contains(err.message, "same cleanup"), err.message)
        }
    }
}
