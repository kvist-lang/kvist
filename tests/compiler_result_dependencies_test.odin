package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
reader_multi_results_are_independent_of_deferred_input :: proc(t: ^testing.T) {
    source := `(package main)
(import edn "kvist:edn")
(defn read-buffer [] -> [value: Data, error: edn.Read-Error, ok: bool]
  (let [bytes ([dynamic]byte [49]) :defer]
    (edn.try-read (string bytes[:]))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    testing.expect_value(t, strings.contains(output, "defer delete(bytes)"), true)
    testing.expect_value(t, strings.contains(output, "return edn__try_read("), true)
}

@(test)
native_scalar_array_copy_is_independent_of_deferred_input :: proc(t: ^testing.T) {
    source := `(package main)
(defn copy-items [source: []int] -> [items: [dynamic]int, ok: bool]
  (let [out (make [dynamic]int 0 (count source))]
    (for [item source] (append (addr out) item))
    (return out true)))
(defn use [] -> [items: [dynamic]int, ok: bool]
  (let [source ([dynamic]int [1 2 3]) :defer]
    (copy-items (slice source 0))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, "") }
}

@(test)
multi_results_do_not_hide_borrowed_native_storage :: proc(t: ^testing.T) {
    cases := []string{
        `(defstruct Result [text: string, value: Data])
(defn parse [bytes: []byte] -> [value: Result, ok: bool]
  (return (Result :text (string bytes[:]) :value {:ok true}) true))`,
        `(defn parse [bytes: []byte] -> [value: Data, text: string, ok: bool]
  (return {:ok true} (string bytes[:]) true))`,
        `(defstruct Result [borrowed-text: string, value: Data])
(defn parse [bytes: []byte] -> [value: Result, ok: bool]
  (let [view (string bytes[:])]
    (return (Result :borrowed-text view :value {:ok true}) true)))`,
        `(defstruct Result [text: string, value: Data])
(defn parse [bytes: []byte] -> [value: Result, ok: bool]
  (let [out (Result)]
    (set! out.text (string bytes[:]))
    (return out true)))`,
    }
    for body, index in cases {
        returns := "[value: Result, ok: bool]"
        if index == 1 { returns = "[value: Data, text: string, ok: bool]" }
        source := strings.concatenate({"(package main)\n", body, "\n(defn escape [] -> ", returns, `
  (let [bytes ([dynamic]byte [65]) :defer]
    (return (parse (slice bytes 0)))))`})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        testing.expect_value(t, ok, false)
        if !ok {
            testing.expect_value(t, strings.contains(err.message, "returned value depends on `bytes`"), true)
            delete(err.message)
        }
    }
}

@(test)
data_construction_cleans_native_text_in_returned_branches :: proc(t: ^testing.T) {
    source := `(package main)
(import data "kvist:data")
(import s "core:strings")
(defn key [keyword?: bool] -> Data
  (cond
    keyword? (data.from-keyword (s.concatenate ([]string [":" "name"])))
    :else (data.from-string (s.concatenate ([]string ["first" "last"])))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    testing.expect_value(t, strings.count(output, "defer delete(kvist_thread_"), 2)
}

@(test)
named_data_results_have_unconditional_per_slot_cleanup :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Detail [doc: Data, offset: int])
(defstruct Report [nested: Detail])
(defn fresh [] -> Data {:ok true})
(defn choose [flag: bool, other: Data, prior: Report] -> [doc: Data, report: Report, ok: bool]
  (if flag (return (fresh) (Report) true) (return other prior false)))
(defn use [flag: bool, other: Data, prior: Report] -> bool
  (let [[doc report ok] (choose flag other prior)] ok))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { defer kvist.compile_error_delete(&err); testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    for warning in result.warnings {
        testing.expect_value(t, strings.contains(warning.message, "ownership of result from choose differs"), false)
    }
    snippets := []string{
        "kvist_data_retain(other)", "kvist_managed_clone_Report(prior)",
        "kvist_data_release(doc)", "kvist_managed_destroy_Report(report)",
    }
    for snippet in snippets {
        testing.expect_value(t, strings.contains(result.output, snippet), true)
    }
}

@(test)
named_data_results_keep_uncertain_native_ownership_warnings :: proc(t: ^testing.T) {
    cases := []string{
        `(package main)
(defn choose [flag: bool, text: string] -> [doc: Data, label: string]
  (if flag (return 'nil (str text "!")) (return 'nil text)))
(defn use [flag: bool, text: string] -> int
  (let [[doc label] (choose flag text)] (count label)))`,
        `(package main)
(defstruct Inner [items: [dynamic]int])
(defstruct Outer [doc: Data, nested: Inner])
(defn make-outer [] -> Outer
  (Outer :doc {:ok true} :nested (Inner :items (make [dynamic]int))))
(defn choose [flag: bool, other: Outer] -> [item: Outer, ok: bool]
  (if flag (return (make-outer) true) (return other false)))
(defn use [flag: bool, other: Outer] -> bool
  (let [[item ok] (choose flag other)] ok))`,
    }
    for source in cases {
        result, err, ok := kvist.compile_source_with_map(source)
        testing.expect_value(t, ok, true)
        if !ok { defer kvist.compile_error_delete(&err); testing.expect_value(t, err.message, ""); continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        warned := false
        for warning in result.warnings {
            if strings.contains(warning.message, "ownership of result from choose differs") { warned = true }
        }
        testing.expect_value(t, warned, true)
    }
}

@(test)
temporary_managed_arrays_reject_escaping_views :: proc(t: ^testing.T) {
    prefix := `(package main)
(import data "kvist:data")
(defn rows [] -> [dynamic]Data
  (let [out (make [dynamic]Data)]
    (append (addr out) (data.from-string "Nord"))
    out))
(defn document [] -> Data ["Nord"])
(defn first-name [] -> string
  `
    cases := []string{
        `(for [row (rows)] (return (data.string row))) "")`,
        `(for [row i (document)] (return (data.string row))) "")`,
        `(for [row (rows)] (let [text (data.string row)] (return text))) "")`,
        `(for [row (rows) :transform (take 1)] (return (data.string row))) "")`,
        `(let [text ""] (for [row (rows)] (set! text (data.string row))) text))`,
        `(let [[row] (rows) text (data.string row)] text))`,
    }
    for body in cases {
        source := strings.concatenate({prefix, body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        testing.expect_value(t, ok, false)
        if !ok {
            defer delete(err.message)
            testing.expect(t, strings.contains(err.message, "may borrow from a temporary array element"), err.message)
        }
    }
}
