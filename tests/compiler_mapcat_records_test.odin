package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
mapcat_record_slots_require_independent_text :: proc(t: ^testing.T) {
    for sample in ([]struct{body: string, error: string}{
        {`([dynamic]Change [(Change id "Ada")])`, ""},
        {`([dynamic]Change [(Change :word "Ada" :id id)])`, ""},
        {`(if (= id 0) nil ([dynamic]Change [(Change id (if (> id 0) "A" "B"))]))`, ""},
        {`([dynamic]Change [(Change id (str "id" id))])`, "returns an owned result"},
        {`([dynamic]Change [(Change id "Ada") (Change id (allocate id))])`, "returns an owned result"},
        {`([dynamic]Change [(Change id (if (> id 0) "Ada" (allocate id)))])`, "returns an owned result"},
        {`(let [part (allocate id) :defer] ([dynamic]Change [(Change id part)]))`, "returned value depends"},
        {`(let [part "Ada"] (set! part (allocate id)) ([dynamic]Change [(Change id part)]))`, "mapcat"},
        {`(let [rows ([dynamic]Change [(Change id "Ada")])]
           (set! rows[0] (Change id (allocate id))) rows)`, "mapcat"},
        {`(make [dynamic]Change id)`, "mapcat"},
        {`(if (> id 0) ([dynamic]Change [(Change id "Ada")]) (make [dynamic]Change id))`, "mapcat"},
    }) {
        source := fmt.tprintf(`(package main)
(import fmt "core:fmt")
(defstruct Change [id: int word: string])
(defn allocate [n: int] -> string (fmt.aprintf "%%d" n))
(defn edits [id: int] -> [dynamic]Change %s)
(defn compose [ids: []int] -> [dynamic]Change
  (into [dynamic]Change (comp (mapcat edits) (take 1)) ids))`, sample.body)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (sample.error == ""), "%s: %s", sample.body, err.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
        } else {
            testing.expectf(t, strings.contains(err.message, sample.error), "%s: %s", sample.body, err.message)
        }
    }
}

@(test)
mapcat_record_slots_reject_nested_owners :: proc(t: ^testing.T) {
    for sample in ([][3]string{
        {"[dynamic]int", "(make [dynamic]int id)", "mapcat"},
        {"[]int", "(make []int id)", "mapcat"},
        {"string", `(str "x" id)`, "returns an owned result"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Payload [value: %s])
(defstruct Change [id: int payload: Payload])
(defn edits [id: int] -> [dynamic]Change ([dynamic]Change [(Change id (Payload %s))]))
(defn compose [ids: []int] -> [dynamic]Change (into [dynamic]Change (mapcat edits) ids))`, sample[0], sample[1])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, sample[2]), "%s: %s", sample[0], err.message)
    }
}

@(test)
mapcat_record_slots_keep_the_borrowed_input_live :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string
  :next read (Scan (string log.events)))
(coll.reducible-from entries)
(defstruct Change [text: string])
(defn borrow [s: string] -> [dynamic]Change ([dynamic]Change [(Change s)]))
(defn fixed [s: string] -> [dynamic]Change ([dynamic]Change [(Change "safe")]))
(defn pick [old: string change: Change] -> string change.text)
(defn demo [input: Log] -> string
  (let [log input] (defer (delete log.events)) `
    check_reduction_borrow(t, prefix, `(transduce (mapcat borrow) pick "" log)))`, "log.events")
    check_reduction_borrow(t, prefix, `(transduce (mapcat fixed) pick "" log)))`, "")
}

@(test)
mapcat_record_slots_follow_the_selected_constructor :: proc(t: ^testing.T) {
    for choice in ([]string{"key", "flag"}) {
        source := fmt.tprintf(`(package main)
(defstruct Key [name: string])
(defstruct Flag [name: string])
(defstruct Entry [word: string])
(defstruct Change [id: int item: Entry])
(def key (Key "word"))
(def flag (Flag "word"))
(defn from-key [k: Key] -> Entry (Entry k.name))
(defn from-flag [k: Flag] -> Entry (let [word (str k.name "!")] (Entry word)))
(def entry (overload from-key from-flag))
(defn edits [id: int] -> [dynamic]Change ([dynamic]Change [(Change id (entry %s))]))
(defn compose [ids: []int] -> [dynamic]Change (into [dynamic]Change (mapcat edits) ids))`, choice)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == (choice == "key"), "%s: %s", choice, err.message)
        if !ok { testing.expectf(t, strings.contains(err.message, "mapcat"), "%s", err.message) }
    }
}
