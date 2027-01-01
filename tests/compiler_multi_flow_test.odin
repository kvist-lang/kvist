package tests

import "core:fmt"
import "core:testing"

@(test)
protocol_chains_trace_each_join_input_and_stop_at_copies :: proc(t: ^testing.T) {
    prefix :: FLOW_DECLS + `
(defn paired [left: (coll.Reducible $L $X) right: (coll.Reducible $R $Y)
              $join: (fn [x: X y: Y] -> $M) $finish: (fn [m: M] -> $U)] -> [dynamic]U
  (let [out (make [dynamic]U 0)]
    (discard (reduce (fn [dst: (ptr (dynamic U)) x: X] -> (ptr (dynamic U))
                       (reduce (fn [acc: (ptr (dynamic U)) y: Y] -> (ptr (dynamic U))
                                 (append acc (finish (join x y)))
                                 acc) dst right))
               (addr out) left))
    out))
(defn either [a: string b: string] -> string (if (> (len a) 0) a b))
(defn int-pair [a: int b: int] -> int b)
(def pick (overload int-pair initial))
` + FLOW_DEMO
    for sample in ([]struct{callbacks, owner, other: string}{
        {"initial view", "one.events", ""},
        {"newest view", "two.events", ""},
        {"either view", "one.events", "two.events"},
        {"pick overloaded", "one.events", ""},
        {"pick independent", "", ""},
        {"either fixed", "", ""},
        {`(fn [x: string y: string] -> string "fresh") view`, "", ""},
    }) {
        body := fmt.aprintf(`xs (paired left right %s)]
          (defer (delete left)) (defer (delete right)) (defer (delete one.events))
          (defer (delete two.events)) xs[0]))`, sample.callbacks)
        defer delete(body)
        check_reduction_borrow(t, prefix, body, sample.owner, sample.other)
    }
}

@(test)
protocol_chains_merge_shared_intermediates_by_input :: proc(t: ^testing.T) {
    prefix :: FLOW_DECLS + `
(defn merge-heads [a: (coll.Reducible $A $X) b: (coll.Reducible $B $Y)
                   $one: (fn [x: X] -> $M) $two: (fn [y: Y] -> M)
                   $join: (fn [a: M b: M] -> $U)] -> [value: U ok: bool]
  (let [[x has-x] (first a) [y has-y] (first b)]
    (when (and has-x has-y) (return (join (one x) (two y)) true))
    (return (zero U) false)))
(defn both [x: string y: string] -> string (if (> (len x) 0) x y))
(defn neither [x: string y: string] -> string "fixed")
` + FLOW_DEMO
    for sample in ([]struct{callbacks, owner, other: string}{
        {"view fixed both", "one.events", ""},
        {"fixed view both", "two.events", ""},
        {"view view both", "one.events", "two.events"},
        {"view view neither", "", ""},
    }) {
        body := fmt.aprintf(`[v ok] (merge-heads left right %s)]
          (defer (delete one.events)) (defer (delete two.events)) v))`, sample.callbacks)
        defer delete(body)
        check_reduction_borrow(t, prefix, body, sample.owner, sample.other)
    }
}
