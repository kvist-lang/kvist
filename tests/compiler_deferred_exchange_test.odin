package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
deferred_exchange_requires_two_unshadowed_peers :: proc(t: ^testing.T) {
    declarations :: `(package main)
(defn dispose [xs: []int] (delete xs))
(defn run [other: []int]
  (let [`
    owners :: `a (make []int 1) :defer b (make []int 2) :defer`
    exchange :: `(let [tmp a] (set! a b) (set! b tmp))`
    for c in ([]struct{bindings, body: string, accepted: bool}{
        {owners, exchange, true},
        {owners, "(when true " + exchange + ")", true},
        {owners + " x a y b", "(let [tmp x] (set! x y) (set! y tmp))", true},
        {"a (make []int 1) :defer b (make []int 2)", exchange, false},
        {"a (make []int 1) b (make []int 2) :defer", exchange, false},
        {"a (make []int 1) :defer b (make []int 2) :defer-with dispose", exchange, false},
        {"a (make []int 1) :defer b other", exchange, false},
        {owners, "(let [b other] " + exchange + ")", false},
        {owners, "(let [a other] " + exchange + ")", false},
        {owners, "(let [tmp a] (set! a b) (return) (set! b tmp))", false},
        {owners, "(let [tmp a] (set! a b) (println tmp) (set! b tmp))", false},
        {owners, "(let [tmp a] (set! a b) (set! b a))", false},
        {owners, "(let [tmp a] (set! a b) (set! other tmp))", false},
        {owners, "(let [tmp a] (set! a b))", false},
        {owners, "(let [tmp a :defer] (set! a b) (set! b tmp))", false},
        {owners + " x a", "(let [tmp x] (set! x b) (set! b tmp))", false},
        {owners + " x a y a", "(let [tmp x] (set! x y) (set! y tmp))", false},
        {owners + " x a y b", "(let [tmp x] (set! x y) (set! y tmp)) (delete x)", false},
        {owners, exchange + " (delete a)", false},
        {owners, exchange + " (dispose b)", false},
    }) {
        source := strings.concatenate({declarations, c.bindings, "] ", c.body, "))"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == c.accepted, "%s - %s", source, err.message)
        if !c.accepted {
            testing.expect(t, strings.contains(err.message, "ownership is transferred before scope exit"), err.message)
        }
    }
}

@(test)
deferred_exchange_preserves_cleanup_and_other_overwrite_warnings :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn run [n: int] -> int
  (let [a (make []int 1) :defer b (make []int 2) :defer x a y b]
    (let [i 0]
      (while (< i n)
        (let [tmp a] (set! a b) (set! b tmp))
        (inc! i)))
    (when (> n 3) (let [tmp x] (set! x y) (set! y tmp)))
    `
    for c in ([]struct{extra: string, warnings: int}{
        {"", 0},
        {"(set! a (make []int 1))", 1},
    }) {
        source := strings.concatenate({prefix, c.extra, " (+ a[0] x[0])))"})
        defer delete(source)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, ok, err.message)
        if !ok { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expect_value(t, strings.count(result.output, "defer delete(a)"), 1)
        testing.expect_value(t, strings.count(result.output, "defer delete(b)"), 1)
        testing.expect_value(t, len(result.warnings), c.warnings)
        for warning in result.warnings {
            testing.expect(t, warning.code == .Ownership_Overwrite, warning.message)
            testing.expect(t, warning.span.start >= len(prefix), warning.message)
        }
    }
}
