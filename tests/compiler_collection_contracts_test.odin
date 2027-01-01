package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

COLLECTION_HEADER :: `(package main)
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
`

@(test)
standard_collection_projections :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    source :: COLLECTION_HEADER + `
(def Handle (distinct rawptr))
(defstruct Ref [handle: Handle id: int])
(defstruct Account [ref: Ref])
(defprotocol View (entity [v: $Self] -> Ref))
(defn as-ref [v: Ref] -> Ref v)
(defn account-ref [v: Account] -> Ref (return v.ref))
(extend-type Ref View (entity as-ref))
(extend-type Account View (entity account-ref))
(defn read-ref [v: (View $T)] -> Ref (entity v))
(defn main [] (println (read-ref (zero Ref)) (read-ref (zero Account))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "as_ref(v)"))
    testing.expect(t, strings.contains(output, "account_ref(v)"))
}

@(test)
standard_collection_boundaries :: proc(t: ^testing.T) {
    when !kvist.STANDARD_PROTOCOLS { return }
    lookup :: `(defprotocol Lookup (lookup [v: $Self k: int] -> [item: (result Self) found: bool]))
`
    view :: `(defstruct Ref [id: int])
(defstruct Account [ref: Ref])
(defprotocol View (entity [v: $Self] -> Ref))
(extend-type Account View (entity get-ref))
`
    for example in ([][2]string{
        {"(defprotocol A (a [v: $Self] -> [found: bool item: (result Self)]))", "ok: bool"},
        {"(defprotocol A (a [v: $Self] -> [item: (result Self) n: int]))", "ok: bool"},
        {"(defprotocol A (a [v: $Self] -> [item: (result Self) ok: bool n: int]))", "ok: bool"},
        {lookup + `(defstruct Table [name: string])
(defn at [v: Table k: int] -> [s: string ok: bool] (set! v.name "") (return v.name true))
(extend-type Table Lookup (lookup at))`, "associated text needs"},
        {lookup + `(defstruct Table [items: []int])
(defn at [v: Table k: int] -> [s: []int ok: bool] (return v.items true))
(extend-type Table Lookup (lookup at))`, "concrete plain value"},
        {`(defstruct Table [name: string])
(defn at [v: Table i: int] -> string v.name)
(extend-type Table coll.Indexed (nth at))`, "concrete plain indexed item"},
        {view + "(defn get-ref [v: Account] -> Ref (Ref 5))", "return the receiver"},
        {view + "(defn get-ref [v: Account] -> Ref (println 1) v.ref)", "return the receiver"},
        {`(defstruct Ref [text: string])
(defprotocol View (entity [v: $Self] -> Ref))`, "projected record"},
        {`(defstruct Ref [data: rawptr])
(defprotocol View (entity [v: $Self] -> Ref))`, "projected record"},
    }) {
        source := strings.concatenate({COLLECTION_HEADER, example[0]})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, example[1]), "%s: %s", example[0], err.message)
        testing.expect(t, err.span.start >= len(COLLECTION_HEADER))
    }
}
