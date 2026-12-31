package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
mapcat_checks_inner_source_contract :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct Rows [items: [dynamic]int])
(defstruct Unregistered [x: int])
(defn fresh [n: int] -> Rows (Rows (make [dynamic]int n)))
(defn values [step: (fn [a: $A x: int] -> [v: A done: bool]) init: A rows: Rows] -> A
  (let [acc init]
    (for [x rows.items]
      (let [[v done] (step acc x)] (set! acc v) (when done (break))))
    acc))
(extend-type Rows coll.Reducible (reduce-step values))
`
    for example in ([][2]string{
        {`(defn bad [ns: []int] -> int (transduce (mapcat fresh) + 0 ns))`, "borrowed Reducible source"},
        {`(defn bad [ns: []int] -> int
  (transduce (mapcat (fn [n: int] -> Rows (Rows (make [dynamic]int n)))) + 0 ns))`, "borrowed Reducible source"},
        {`(defn bad [ns: []int] -> int
  (transduce (mapcat (fn [n: int] -> Rows (fresh n))) + 0 ns))`, "borrowed Reducible source"},
        {`(defn bad [ns: []int] -> int
  (transduce (mapcat (fn [n: int] -> Unregistered (Unregistered n))) + 0 ns))`, "Reducible source, got Unregistered"},
        {`(defn bad [ns: []Rows]
  (for [x ns :transform (mapcat (fn [r: Rows] -> Rows r))] (println x)))`, "requires into, arr.into! or transduce"},
        {`(defn total [ns: []Rows] -> int
  (transduce (mapcat (fn [r: Rows] -> Rows r)) + 0 ns))`, ""},
    }) {
        source := strings.concatenate({prefix, example[0]})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, ok == (example[1] == "") && (ok || strings.contains(issue.message, example[1])),
                        "%s: %s", example[0], issue.message)
    }
}
