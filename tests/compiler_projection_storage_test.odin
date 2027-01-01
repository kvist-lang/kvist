package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

PROJECTION_STORAGE :: `(package main)
(defstruct Row [text: string])
(defstruct Node [item: Row left: ^Node right: ^Node])
(defstruct Index [root: ^Node rows: []Row])
(def Handle (distinct rawptr))
(def Ptr ^Index)
(defn open-index [h: Handle] -> ^Index (Ptr (rawptr h)))
(defn overwrite [p: ^Node replacement: Row] (set! p^.item replacement))
(defn walk [tree: ^Node other: ^Node key: Row] -> [item: Row ok: bool]
  (let [cursor tree]
    (while (!= cursor nil)
      (let [row cursor^.item]
        (when (= row.text key.text) (return row true))
        %s))
    (return (Row) false)))
(defn find-row [key: Row h: Handle other: ^Node] -> [value: Row ok: bool]
  (let [p (open-index h)]
    (when (= (len p^.rows) 0) (return (walk p^.root other key)))
    (return p^.rows[0] true)))
(defn read [source: Handle key: Row other: ^Node] -> [text: string ok: bool]
  (let [[row ok] (find-row key source other)] (return row.text ok)))
(defn relay [item: Row index: Handle alt: ^Node] -> [label: string found: bool]
  (return (read index item alt)))
(defn consume [h: Handle item: Row alt: ^Node] -> [size: int ok: bool]
  (let [s (try (relay item h alt))] (return (len s) true)))`

@(test)
projection_storage_tracks_only_the_returned_root :: proc(t: ^testing.T) {
    source := fmt.tprintf(PROJECTION_STORAGE, "(set! cursor (if (< row.text key.text) cursor^.left cursor^.right))")
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, !strings.contains(output, "delete(s)"), output)
    rows, issue, inspected := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, inspected, issue.message) { return }
    testing.expect(t, strings.contains(rows, "\tread\tresult text may borrow argument 1 (index)\n"), rows)
    testing.expect(t, strings.contains(rows, "\trelay\tresult label may borrow argument 2 (h)\n"), rows)
}

@(test)
projection_storage_rejects_unproven_cursor_updates :: proc(t: ^testing.T) {
    for step in ([]string{
        "(set! cursor (if (= row.text key.text) cursor^.left other))",
        "(set! cursor^.item key)",
        "(let [alias cursor] (overwrite alias key))",
        "(defer (delete row.text))",
        "(set! cursor (alloc Node))",
    }) {
        source := fmt.tprintf(PROJECTION_STORAGE, step)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "try cannot prove cleanup"), "%s: %s", step, issue.message)
    }
}

@(test)
projection_storage_rejects_owned_argument_temporaries :: proc(t: ^testing.T) {
    source := fmt.tprintf(PROJECTION_CALLS + `
(defn consume [present: bool] -> [n: int ok: bool]
  (let [s (try (read present (Row (strings.clone "abc"))))] (return (len s) true)))`,
        "main", "(if present (return item true) (return (Row) false))")
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "owned reader argument"), issue.message)
}

@(test)
projection_storage_joins_conditional_inputs :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Row [text: string])
(defn read [a: ^Row b: ^Row flag: bool] -> [value: string ok: bool]
  (let [p (if flag a b)]
    (return p^.text true)))
(defn consume [x: ^Row y: ^Row flag: bool] -> [n: int ok: bool]
  (let [s (try (read x y flag))] (return (len s) true)))`
    rows, issue, inspected := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, inspected, issue.message) { return }
    for arg in ([]string{"1 (x)", "2 (y)"}) {
        testing.expect(t, strings.contains(rows, fmt.tprintf("result value may borrow argument %s\n", arg)), rows)
    }
}
