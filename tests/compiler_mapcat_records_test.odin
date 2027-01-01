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

// A copied slot can borrow its input text while a helper fills in plain
// metadata. Every helper between the literal and its return must preserve
// the backing of that text and leave the descriptor with its caller.
@(test)
mapcat_record_locals_check_mutations_through_helpers :: proc(t: ^testing.T) {
    Case :: struct { update, use: string, accepted: bool }
    for c in ([]Case{
        {"(set! part^.position pos)", "(edit rows 1)", true},
        {"(set! part^.position pos)", "(edit rows false)", false},
        {"(set! part^.text (allocate pos))", "(edit rows 1)", false},
        {"(overwrite part pos)", "(edit rows 1)", false},
        {`(odin "part^.position = pos")`, "(edit rows 1)", false},
        {"(set! part^ (Part (allocate pos) pos))", "(edit rows 1)", false},
        {"(set! part^.position pos)", "(let [alias rows] (edit alias false))", false},
        {"(set! part^.position pos)", "(set! rows[0] (Row (Part (allocate 1) 0)))", false},
        {"(set! part^.position pos)", "(delete rows)", false},
    }) {
        source := fmt.tprintf(`(package main)
(import fmt "core:fmt")
(defstruct Part [text: string position: int])
(defstruct Row [part: Part])
(def Rows (dynamic Row))
(defn allocate [n: int] -> string (fmt.aprintf "%%d" n))
(defn overwrite [part: ^Part pos: int] (set! part^.text (allocate pos)))
(defn update-part [part: ^Part pos: int]
  (when (= part^.position 0) %s))
(defn update-rows [rows: Rows start: int]
  (for [_ i rows] (update-part (addr rows[i].part) (+ start i))))
(defn replace-rows [rows: Rows flag: bool]
  (when flag (set! rows[0] (Row (Part (allocate 1) 0)))))
(def edit (overload update-rows replace-rows))
(defn make-rows [text: string] -> Rows
  (let [rows (Rows [(Row (Part text 0))])]
    %s
    rows))
(defn collect [names: []string] -> [dynamic]Row
  (into [dynamic]Row (mapcat make-rows) names))`, c.update, c.use)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == c.accepted, "%s %s: %s", c.update, c.use, issue.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
        } else {
            testing.expectf(t, strings.contains(issue.message, "mapcat"), "%s %s: %s", c.update, c.use, issue.message)
        }
    }
}

@(test)
mapcat_record_overloads_see_the_loop_index :: proc(t: ^testing.T) {
    for safe in ([]bool{false, true}) {
        scalar :: "(set! part^.position 1)"
        text :: `(set! part^.text (fmt.aprintf "fresh"))`
        source := fmt.tprintf(`(package main)
(import fmt "core:fmt")
(defstruct Part [text: string position: int])
(defstruct Row [part: Part])
(def Rows (dynamic Row))
(defn by-index [part: ^Part n: int] %s)
(defn by-flag [part: ^Part flag: bool] %s)
(def edit (overload by-flag by-index))
(defn update-rows [rows: Rows i: bool]
  (for [_ i rows] (edit (addr rows[i].part) i)))
(defn make-rows [text: string] -> Rows
  (let [rows (Rows [(Row (Part text 0))])]
    (update-rows rows true)
    rows))
(defn collect [names: []string] -> [dynamic]Row
  (into [dynamic]Row (mapcat make-rows) names))`, scalar if safe else text, text if safe else scalar)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if safe {
            testing.expect(t, ok && strings.count(output, "defer delete(kvist_xform_") == 1, issue.message)
        } else {
            testing.expect(t, !ok && strings.contains(issue.message, "mapcat"), issue.message)
        }
    }
}
