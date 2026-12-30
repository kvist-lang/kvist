package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
replacement_moves_only_a_fresh_exclusive_buffer :: proc(t: ^testing.T) {
    for c in ([]struct { source, fill, tail: string, safe: bool }{
        {"(make [dynamic]int 0 n)", "(append (mut next) 7)", "", true},
        {"input", "", "", false},
        {"(make [dynamic]int) :defer", "", "", false},
        {"(make [dynamic]int)", "(delete next)", "", false},
        {"(make [dynamic]int)", "(let [alias next] (delete alias))", "", false},
        {"(make [dynamic]int)", "(set! next input)", "", false},
        {"(make [dynamic]int)", "", "(delete next)", false},
        {"(make [dynamic]int)", "(defer (delete next))", "", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Pair [a: [dynamic]int b: [dynamic]int])
(defn fresh [] -> Pair (Pair (make [dynamic]int 1) (make [dynamic]int 2)))
(defn size [pair: Pair] -> int (count pair.a))
(defn reset! [p: ^Pair input: [dynamic]int]
  (let [n (size p^) next %s]
    %s
    (delete p^.a)
    (delete p^.b)
    (set! p^.a next)
    (set! p^.b (make [dynamic]int))
    %s))
(defn sample [input: [dynamic]int]
  (let [pair (fresh) old pair.a[:]]
    (reset! (addr pair) input)
    (println old pair.a pair.b)))`, c.source, c.fill, c.tail)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !ok && !c.safe && strings.contains(issue.message, "ownership is transferred") { continue }
        if !testing.expectf(t, ok, "%v: %s", c, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        body := aggregate_handoff_proc_body(result.output, "sample")
        testing.expectf(t, strings.count(body, "defer delete(pair.") == (c.safe ? 2 : 0), "%v: %s", c, body)
        stale, consumed := false, false
        for w in result.warnings {
            if w.code == .Ownership_Borrowed_Escape && source[w.span.start:w.span.end] == "old" { stale = true }
            if w.code == .Ownership_Use_After_Transfer && strings.contains(w.message, "pair.") { consumed = true }
        }
        testing.expectf(t, stale && consumed != c.safe, "%v: %v", c, result.warnings)
    }
}
