package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
collection_overload_resolution_preserves_odin_choices :: proc(t: ^testing.T) {
    source := `(package main)
(defn on-int [xs: []int] -> int (count xs))
(defn on-bool [xs: []bool] -> int (count xs))
(defn on-data [xs: Data] -> Data xs)
(def choose (overload on-int on-data on-bool))
(defn native [xs: []int] -> int (choose xs))
(defn managed [xs: Data] -> int
  (let [result (choose xs)] (count result)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    // Two array members remain plausible. Only Data is unambiguous.
    testing.expect(t, strings.contains(output, "return choose(xs)"))
    testing.expect(t, strings.contains(output, "result := choose(xs)"))
    testing.expect(t, strings.contains(output, "kvist_data_count(result)"))
}

@(test)
collection_overload_resolution_respects_shadowed_data :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Data [n: int])
(defn on-int [xs: []int] -> int (count xs))
(defn on-data [xs: Data] -> int xs.n)
(def choose (overload on-int on-data))
(defn size [xs: Data] -> int (choose xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect(t, strings.contains(output, "return choose(xs)"))
    testing.expect(t, !strings.contains(output, "kvist_data_release"))
}

INTO_SIGNAL_PREFIX :: `(package main)
(import c "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct Signal [items: []int])
(defn pull [step: (fn [acc: $A x: int] -> [value: A done?: bool])
            init: A xs: Signal] -> A
  (c.reduce-slice step init xs.items))
(extend-type Signal c.Reducible (reduce-step pull))
`

@(test)
collection_into_rejects_reducible_source_for_data_target :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := INTO_SIGNAL_PREFIX + `(defn build [before: Data source: Signal]
  (discard (into before source)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(err.message, "into with a Data destination requires sequential Data"), err.message)
    testing.expect_value(t, err.span.start, strings.index(source, "source)))"))
}

@(test)
collection_into_preserves_data_array_and_user_generic_dispatch :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := INTO_SIGNAL_PREFIX + `(defn merge-data [before: Data xs: Data] -> Data (into before xs))
(defn collect [before: [dynamic]int xs: Signal] -> [dynamic]int (into before xs))
(defn client__into-array [before: Data xs: (c.Reducible $C $T)] -> int
  (reduce (fn [n: int x: T] -> int (+ n 1)) (count before) xs))
(defn custom [before: Data xs: Signal] -> int (client__into-array before xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "__data__into(before, xs)"))
    testing.expect(t, strings.contains(output, "return c__into_array__kvist_mapping_"))
    testing.expect(t, strings.contains(output, "return client__into_array__kvist_mapping_"))
}
