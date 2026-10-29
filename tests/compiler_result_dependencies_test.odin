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
