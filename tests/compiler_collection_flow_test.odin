package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

FLOW_DECLS :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string :next read (Scan (string log.events)))
(defn view [x: string] -> string x)
(defn fixed [x: string] -> string "fixed")
(defn other-view [x: int] -> int x)
(def overloaded (overload other-view view))
(def independent (overload other-view fixed))
(defn choose [x: string] -> [v: string ok: bool] (return x true))
(defn check [x: string] -> [v: string ok: bool] (return "fixed" (> (len x) 0)))
(defn project [rows: (coll.Reducible $R $V) $f: (fn [v: V] -> $Out)] -> [dynamic]Out
  (coll.collect f rows))
(defn query [rows: (coll.Reducible $R $V) $f: (fn [v: V] -> [y: $Y ok: bool])] -> [y: Y ok: bool]
  (coll.some f rows))
(defn newest [old: string x: string] -> string x)
(defn initial [old: string x: string] -> string old)
(defn finish [rows: (coll.Reducible $R $V) $f: (fn [a: $A v: V] -> A) start: A] -> A
  (reduce f start rows))
`
FLOW_DEMO :: `(defn demo [a: Log b: Log] -> string (let [one a two b
  left (into [dynamic]string (take 1) (entries one))
  right (into [dynamic]string (take 1) (entries two)) `

FLOW_SOURCE :: FLOW_DECLS + FLOW_DEMO

@(test)
protocol_callback_borrows_follow_reordered_declarations :: proc(t: ^testing.T) {
    for sample in ([]struct{binding, result, owner: string}{
        {`xs (project left view)`, "xs[0]", "one.events"},
        {`xs (project left fixed)`, "xs[0]", ""},
        {`xs (project left overloaded)`, "xs[0]", "one.events"},
        {`xs (project left independent)`, "xs[0]", ""},
        {`[x ok] (query left choose)`, "x", "one.events"},
        {`[x ok] (query left check)`, "x", ""},
        {`[x ok] (some choose left)`, "x", "one.events"},
        {`[x ok] (some check left)`, "x", ""},
        {"", `(finish left newest "")`, "one.events"},
        {"", `(finish left initial "")`, ""},
    }) {
        body := fmt.aprintf(`%s] (defer (delete left)) (defer (delete right))
            (defer (delete one.events)) %s))`, sample.binding, sample.result)
        defer delete(body)
        check_reduction_borrow(t, FLOW_SOURCE, body, sample.owner)
    }
}

@(test)
protocol_fold_tracks_seed_and_items_separately :: proc(t: ^testing.T) {
    for call in ([]string{
        `(finish right newest start)`,
        `(reduce newest start right)`,
        `(transduce (take 1) newest start right)`,
        `(reduce (fn [old: string x: string] -> string (reduced x)) start right)`,
    }) {
        body := fmt.aprintf(`[start ok] (first left)]
            (defer (delete one.events)) (defer (delete two.events)) %s))`, call)
        defer delete(body)
        check_reduction_borrow(t, FLOW_SOURCE, body, "one.events", "two.events")
    }
    check_reduction_borrow(t, FLOW_SOURCE, `[start ok] (first left)]
        (defer (delete one.events)) (defer (delete two.events))
        (finish right initial start)))`, "one.events")
    check_reduction_borrow(t, FLOW_SOURCE, `history (reductions newest "" right)]
        (defer (delete two.events)) history[1]))`, "two.events")
}

@(test)
protocol_buffer_arguments_check_the_declared_item_slot :: proc(t: ^testing.T) {
    source :: INTO_SIGNAL_PREFIX + `(defn combine [rows: (c.Reducible $R $V), n: int, suffix: [dynamic]V] -> [dynamic]V
  (into suffix (take n) rows))
(defn bad [rows: Signal, before: Data] -> [dynamic]int (combine rows 1 before))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "argument 3 requires [dynamic]int, got Data"), issue.message)
    testing.expect_value(t, issue.span.start, strings.index(source, "before))"))
}
