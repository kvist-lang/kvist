package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

ASSOCIATED_TEXT_READER :: `(package main)
(import strings "core:strings")
(import "kvist:protocols" :refer [extend-type])
(defprotocol Label (label [key: $Self a: string b: string hit: bool] -> [v: (result Self) ok: bool]))
(defstruct Name [left: string right: string])
`

@(test)
associated_text_checks_every_reader_exit :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    for example in ([]struct{body: string, valid: bool}{
        {`(return "fixed" hit)`, true},
        {`(return key.left hit)`, true},
        {`(when hit (return a true)) (return "" false)`, true},
        {`(return (strings.clone a) hit)`, false},
        {`(when hit (return a true)) (return (strings.clone b) false)`, false},
        {`(return (if hit key.left key.right) hit)`, false},
        {`(return (if hit a key.left) hit)`, false},
        {`(set! a b) (return a hit)`, false},
        {`(return (strings.trim-space a) hit)`, false},
        {`(return (read-label key a b hit))`, false},
    }) {
        source := fmt.tprintf(`%s(defn read-label [key: Name a: string b: string hit: bool] -> [v: string ok: bool]
  %s)
(extend-type Name Label (label read-label))`, ASSOCIATED_TEXT_READER, example.body)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, ok == example.valid && (ok || strings.contains(issue.message, "associated text needs")),
                        "%s %s", example.body, issue.message)
    }
}

@(test)
associated_text_preserves_selected_borrows :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    header :: ASSOCIATED_TEXT_READER + `
(defn read-label [key: Name a: string b: string hit: bool] -> [v: string ok: bool] (return a hit))
(extend-type Name Label (label read-label))
(defn pair [key: (Label $K $V) a: string b: string hit: bool] -> [item: V found: bool]
  (label key a b hit))
(defn pick [key: (Label $K $V) a: string b: string hit: bool fallback: V] -> V
  (let [[item found] (label key a b hit)] (if found item fallback)))
(defn again [key: (Label $K $V) a: string b: string hit: bool fallback: V] -> V
  (if hit (or-else (label key a b hit) fallback) (again key a b true fallback)))
`
    for sample in ([]struct{binding: string, count: int}{
        {`[v ok] (pair k s "" true)`, 1},
        {`[v ok] (pair k "" s true)`, 0},
        {`[_ v] (pair k s "" true)`, 0},
        {`v (try (pair k s "" true))`, 1},
        {`v (or-else (pair k s "" true) "")`, 1},
        {`v (pick k s "" true "")`, 1},
        {`v (pick k "" s true "")`, 0},
        {`v (again k s "" true "")`, 1},
        {`v (again k "" s true "")`, 0},
        {`v (again k "" "" false s)`, 1},
    }) {
        source := fmt.tprintf(`%s(defn check [] -> [size: int ok: bool]
  (let [k (Name) s (strings.clone "text") %s]
    (delete s)
    (println v)
    (return 0 true)))`, header, sample.binding)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok && len(result.warnings) == sample.count, "%s %s %v", sample.binding, issue.message, result.warnings) { continue }
        testing.expect(t, !strings.contains(result.output, "delete(v)"))
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[warning.span.start:warning.span.end], "v")
        }
    }
}
