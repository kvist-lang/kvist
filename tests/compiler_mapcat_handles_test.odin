package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
mapcat_record_slots_only_copy_scalars_from_handles :: proc(t: ^testing.T) {
    for sample in ([]struct{extra, result: string, accepts: bool}{
        {"", `(Address :id item.id :source (source item.db))`, true},
        {"", `(Address :id item.id :word "fixed")`, true},
        {"", `(Address :id item.id :word (read-label item.db))`, false},
        {"", `(if (= item.id 0) (Address) (Address :word (str "id" item.id)))`, false},
        {"handle: DB", `(Address :id item.id :handle item.db)`, false},
    }) {
        source := fmt.tprintf(`(package main)
(def DB (distinct rawptr))
(def Source (distinct u64))
(defstruct Entity [db: DB id: int])
(defstruct Address [id: int source: Source word: string %s])
(defstruct Change [subject: Address])
(def Tx (dynamic Change))
(defn source [db: DB] -> Source (Source 7))
(defn read-label [db: DB] -> string (str "db" db))
(defn numeric [id: int] -> Address (Address :id id))
(defn bound [item: Entity] -> Address
  (when (= item.db (zero DB)) (return (Address)))
  %s)
(def address (overload numeric bound))
(defn edits [member: Entity] -> Tx (Tx [(Change (address member))]))
(defn select [members: []Entity] -> Tx (into Tx (mapcat edits) members))`, sample.extra, sample.result)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == sample.accepts, "%s: %s", sample.result, issue.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
        } else {
            testing.expect(t, strings.contains(issue.message, "mapcat"), issue.message)
        }
    }
}

@(test)
mapcat_tracks_observed_inputs_across_helper_slots :: proc(t: ^testing.T) {
    for sample in ([]struct{body: string, accepts: bool}{
        {`(Row packet.meta.id "static")`, true},
        {`(Row offset packet.text)`, false},
        {`(if (= offset 0) (Row) (Row offset (string packet.bytes)))`, false},
        {`(do (delete packet.bytes) (Row))`, false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Meta [id: int])
(defstruct Packet [meta: Meta bytes: []byte text: string])
(defstruct Row [id: int text: string])
(defn project [packet: Packet offset: int] -> Row %s)
(defn forward [key: int input: Packet] -> Row (project input key))
(defn emit [value: Packet] -> [dynamic]Row ([dynamic]Row [(forward 3 value)]))
(defn select [xs: []Packet] -> [dynamic]Row (into [dynamic]Row (mapcat emit) xs))`, sample.body)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == sample.accepts, "%s: %s", sample.body, issue.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
        } else {
            testing.expect(t, strings.contains(issue.message, "mapcat"), issue.message)
        }
    }
}

@(test)
mapcat_observes_promoted_record_arguments :: proc(t: ^testing.T) {
    // The descriptor in Packet is never evidence for a returned view.
    // Implicit and explicit access to the same subrecord must agree.
    for sample in ([]struct{arg, body, extra: string, accepts: bool}{
        {"input", `(Row item.id "fixed")`, "", true},
        {"input.packet", `(Row item.id "fixed")`, "", true},
        {"input.id", `(Row 0 item.text)`, "", true},
        {"input.packet.id", `(Row 0 item.text)`, "", true},
        {"input", `(Row item.id item.text)`, "", false},
        {"input.packet", `(Row 0 (string item.bytes))`, "", false},
        {"input", `(do (delete item.bytes) (Row))`, "", false},
        // The exact member wins even if the promoted member is safe.
        {"input", `(Row)`, "from-envelope", false},
        // Both promoted members compete. Neither body proves selection.
        {"input", `(Row)`, "from-other", false},
        // A generic member could take the wrapper as-is.
        {"input", `(Row)`, "from-any", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Packet [bytes: []byte id: int text: string])
(defstruct Other [tag: int])
(defstruct Envelope [packet: Packet :using other: Other :using])
(defstruct Row [id: int text: string])
(def Batch (dynamic Row))
(defn from-int [id: int] -> Row (Row id "number"))
(defn from-packet [item: Packet] -> Row %s)
(defn from-envelope [x: Envelope] -> Row (Row 0 x.packet.text))
(defn from-other [x: Other] -> Row (Row x.tag "other"))
(defn from-any [x: $T] -> Row (Row 0 (str x)))
(def project (overload from-int from-packet %s))
(defn emit [input: Envelope] -> Batch (Batch [(project %s)]))
(defn select [xs: []Envelope] -> Batch (into Batch (mapcat emit) xs))`, sample.body, sample.extra, sample.arg)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == sample.accepts, "%v: %s", sample, issue.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
        } else {
            testing.expect(t, strings.contains(issue.message, "mapcat"), issue.message)
        }
    }
}

@(test)
mapcat_checks_promoted_constructor_arguments :: proc(t: ^testing.T) {
    // Both arguments are wrappers. The first can only be observed, the
    // second supplies the text copied into the returned record.
    for sample in ([]struct{field, extra: string, accepts: bool}{
        {"title", "unrelated", true},
        {`(Title (Label "literal"))`, "other-first", true},
        {"title", "competing", false},
        {`(Title (Label (string input.ref.bytes)))`, "unrelated", false},
        {`(Title (Label input.ref.text))`, "unrelated", false},
        {`(Ambiguous label label)`, "unrelated", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Entity [id: int text: string bytes: []byte])
(defstruct Member [ref: Entity :using])
(defstruct Label [text: string])
(defstruct Title [field: Label :using])
(defstruct Ambiguous [a: Label :using b: Label :using])
(defstruct Other [tag: int])
(def label (Label "static"))
(def title (Title label))
(defstruct Row [id: int text: string])
(def Batch (dynamic Row))
(defn render [item: Entity field: Label enabled: bool] -> Row (Row item.id field.text))
(defn unrelated [item: Entity field: Other enabled: $T] -> Row (Row))
(defn other-first [item: $T field: Other enabled: bool] -> Row (Row))
(defn competing [item: Entity field: Label enabled: $T] -> Row (Row))
(def project (overload render %s))
(defn emit [input: Member] -> Batch (Batch [(project input %s true)]))
(defn select [xs: []Member] -> Batch (into Batch (mapcat emit) xs))`, sample.extra, sample.field)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == sample.accepts, "%v: %s", sample, issue.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
        } else {
            testing.expect(t, strings.contains(issue.message, "mapcat"), issue.message)
        }
    }
}
