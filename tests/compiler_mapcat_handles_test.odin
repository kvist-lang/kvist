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
