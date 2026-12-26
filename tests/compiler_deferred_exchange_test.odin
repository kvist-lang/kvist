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
