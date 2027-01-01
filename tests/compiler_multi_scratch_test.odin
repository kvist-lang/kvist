package tests

import "core:testing"
import kvist "../src/odin/kvist"

@(test)
scratch_checks_each_combining_input :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn pairs [left: (coll.Reducible $L $X), right: (coll.Reducible $R $Y),
             $join: (fn [x: X y: Y] -> $U)] -> [dynamic]U
  (let [out (make [dynamic]U 0)]
    (discard (reduce (fn [dst: (ptr (dynamic U)) x: X] -> (ptr (dynamic U))
                       (reduce (fn [acc: (ptr (dynamic U)) y: Y] -> (ptr (dynamic U))
                                 (append acc (join x y))
                                 acc) dst right))
               (addr out) left))
    out))
(defn left-view [x: []int y: []int] -> []int x[:])
(defn right-view [x: []int y: []int] -> []int y)
(defn copy-left [x: []int y: []int] -> []int (slice.clone x))
(defvar saved: []int nil)
(defn store-left [x: []int y: []int] -> []int (set! saved x) (zero []int))
`
    for sample in ([]struct{body: string, escapes: bool}{
        {`(defn test [xs: [][]int] -> [dynamic][]int (pairs (Scratch 1) xs left-view))`, true},
        {`(defn test [xs: [][]int] -> [dynamic][]int (pairs (Scratch 1) xs right-view))`, false},
        {`(defn test [xs: [][]int] -> [dynamic][]int (pairs xs (Scratch 1) left-view))`, false},
        {`(defn test [xs: [][]int] -> [dynamic][]int (pairs xs (Scratch 1) right-view))`, true},
        {`(defn test [] -> [dynamic][]int (pairs (Scratch 1) (Scratch 2) copy-left))`, false},
        {`(defn test [xs: [][]int] -> [dynamic][]int (pairs (Scratch 1) xs store-left))`, true},
        {`(defn test [xs: [][]int] -> [dynamic][]int (pairs xs (Scratch 1) store-left))`, false},
    }) {
        check_scratch_contract(t, prefix, sample.body, sample.escapes)
    }
}

@(test)
scratch_stops_at_independent_callback_results :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn chain [src: (coll.Reducible $C $T),
             $start: (fn [x: T] -> $U), $finish: (fn [y: U] -> $V)] -> [dynamic]V
  (coll.collect (fn [x: T] -> V (finish (start x))) src))
(defn visit [src: (coll.Reducible $C $T),
             $start: (fn [x: T] -> $U), $emit: (fn [y: U])]
  (discard (reduce (fn [n: int x: T] -> int (emit (start x)) n) 0 src)))
(defvar saved: []int nil)
(defn remember [x: []int] (set! saved x))
(defn view [x: []int] -> []int x[:])
(defn scalar [x: int] -> int x)
(def project (overload scalar view))
(defn detach [x: []int] -> []int (slice.clone x))
(defn store [x: []int] -> []int (set! saved x) (zero []int))
`
    for sample in ([]struct{body: string, escapes: bool}{
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) view view))`, true},
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) view project))`, true},
        {`(defn test [] (visit (Scratch 1) view remember))`, true},
        {`(defn test [] (visit (Scratch 1) detach remember))`, false},
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) view detach))`, false},
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) detach view))`, false},
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) store detach))`, true},
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) view store))`, true},
        {`(defn test [] -> [dynamic][]int (chain (Scratch 1) detach store))`, false},
    }) {
        check_scratch_contract(t, prefix, sample.body, sample.escapes)
    }
}

@(test)
scratch_separates_receivers_with_equal_item_types :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn read-right [left: (coll.Reducible $L $X), right: (coll.Reducible $R $Y)] -> [value: Y ok: bool]
  (discard (reduce (fn [n: int x: X] -> int (+ n 1)) 0 left))
  (coll.first right))
(defn gather [left: (coll.Reducible $L $X), $f: (fn [x: X] -> $W),
              right: (coll.Reducible $R $Y), $g: (fn [y: Y] -> $U)] -> [dynamic]U
  (discard (reduce (fn [n: int x: X] -> int (discard (f x)) n) 0 left))
  (coll.collect g right))
(defvar saved: []int nil)
(defn store [x: []int] -> []int (set! saved x) (zero []int))
(defn view [x: []int] -> []int x)
(defn detach [x: []int] -> []int (slice.clone x))
`
    for sample in ([]struct{body: string, escapes: bool}{
        {`(defn test [xs: [][]int] -> []int (let [[x _] (read-right (Scratch 1) xs)] x))`, false},
        {`(defn test [xs: [][]int] -> []int (let [[x _] (read-right xs (Scratch 1))] x))`, true},
        {`(defn test [xs: [][]int] -> [dynamic][]int (gather (Scratch 1) view xs view))`, false},
        {`(defn test [xs: [][]int] -> [dynamic][]int (gather (Scratch 1) store xs view))`, true},
        {`(defn test [xs: [][]int] -> [dynamic][]int (gather xs store (Scratch 1) detach))`, false},
        {`(defn test [xs: [][]int] -> [dynamic][]int (gather xs view (Scratch 1) view))`, true},
    }) {
        check_scratch_contract(t, prefix, sample.body, sample.escapes)
    }
}
