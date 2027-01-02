package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

PROTOCOL_OVERLOAD_PREFIX :: `(package main)
(import c "kvist:coll")
(defn generic [xs: (c.Indexed $X), ys: (c.Indexed $Y)] -> int 0)
(defn left [xs: []int, ys: (c.Indexed $Y)] -> int 1)
(defn right [xs: (c.Indexed $X), ys: [$N]int] -> int 2)
(defn both [xs: []int, ys: [$N]int] -> int 3)
(defn exact [xs: []int, ys: [2]int] -> int 4)
`

@(test)
protocol_overload_ranks_each_receiver_independently :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for members in ([]string{"generic left right both exact", "exact both right left generic", "right exact generic both left"}) {
        source := fmt.aprintf(`%s(def choose (overload %s))
(defn main []
  (let [xs ([]int [1]) ys ([]string ["a"]) pair ([2]int [1 2]) one ([1]int [5])]
    (println (choose ys ys) (choose xs ys) (choose ys pair) (choose xs one) (choose xs pair))))`,
            PROTOCOL_OVERLOAD_PREFIX, members)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        when !kvist.EXPERIMENTAL_EXTENSIONS {
            // The import is standard. The overload still has two protocol receivers.
            testing.expect(t, !ok && strings.contains(err.message, "a protocol overload requires one protocol receiver"), err.message)
        } else {
            if !testing.expect(t, ok, err.message) { return }
            for call in ([]string{"generic__kvist_mapping_", "left__kvist_mapping_", "right__kvist_mapping_",
                                  "both(xs, one)", "exact(xs, pair)", "ys: [2]int"}) {
                testing.expect(t, strings.contains(output, call), call)
            }
            testing.expect(t, !strings.contains(output, "choose("))
        }
    }
}

@(test)
protocol_overload_reports_ambiguity_at_call_in_any_order :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for members in ([]string{"left right generic", "generic right left", "right generic left"}) {
        source := fmt.aprintf(`%s(def choose (overload %s))
(defn f [xs: []int, ys: [2]int] -> int (choose xs ys))`, PROTOCOL_OVERLOAD_PREFIX, members)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok)
        testing.expect(t, strings.contains(err.message, "ambiguous protocol overload choose"), err.message)
        testing.expect(t, strings.contains(err.message, "among left, right"), err.message)
        testing.expect_value(t, err.span.start, strings.index(source, "(choose xs ys)"))
    }
}

@(test)
protocol_overload_rejects_unrankable_declarations :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for c in ([]struct{params, expected: string}{
        {"xs: (c.Indexed $A), ys: [$M]int", "duplicate receiver patterns"},
        {"xs: (c.Indexed $A $B), ys: (c.Indexed $D)", "duplicate receiver patterns"},
        {"xs: (c.Counted $A), ys: []int", "common protocol signature"},
        {"xs: $A, ys: []int", "common protocol signature"},
        {"xs: []int", "equal arity"},
        {"xs: (c.Indexed $A), ys: A", "independent receiver patterns"},
        {"xs: [$N]int, ys: [$N]int", "independent receiver patterns"},
    }) {
        source := fmt.aprintf(`%s(defn extra [%s] -> int 5)
(def choose (overload extra right generic))`, PROTOCOL_OVERLOAD_PREFIX, c.params)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, c.expected), "%s: %s", c.params, err.message)
    }
}

@(test)
protocol_overload_forwarding_selects_before_checking_fallback_adoption :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    // The non-indexed input works in the exact arm, even through two
    // generic callers. The same input in the other position must fail.
    for reverse in ([]bool{false, true}) {
        args := "prices, rate" if reverse else "rate, prices"
        source := fmt.aprintf(`%s(defstruct Rate [amount: int])
(defn charge [xs: Rate, ys: []int] -> int xs.amount)
(def choose (overload generic charge))
(defn wrapper [a: $A, b: $B] -> int (choose a b))
(defn outer [x: $X, y: $Y] -> int (wrapper x y))
(defn f [rate: Rate, prices: []int] -> int (outer %s))`, PROTOCOL_OVERLOAD_PREFIX, args)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if reverse {
            testing.expect(t, !ok && strings.contains(err.message, "expected Indexed receiver, got Rate"), err.message)
        } else {
            testing.expect(t, ok && strings.contains(output, "return charge(a, b)"), err.message)
        }
    }
}

@(test)
protocol_overload_does_not_count_exact_arguments_to_break_ties :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for members in ([]string{"any-three first-two last-one", "last-one any-three first-two", "last-one all-three first-two any-three"}) {
        source := fmt.aprintf(`(package main)
(import c "kvist:coll")
(defn any-three [a: (c.Counted $A), b: (c.Counted $B), c: (c.Counted $C)] -> int 0)
(defn first-two [a: []int, b: []int, c: (c.Counted $C)] -> int 1)
(defn last-one [a: (c.Counted $A), b: (c.Counted $B), c: []int] -> int 2)
(defn all-three [a: []int, b: []int, c: []int] -> int 3)
(def choose (overload %s))
(defn pick [xs: []int] -> int (choose xs xs xs))`, members)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if strings.contains(members, "all-three") {
            testing.expect(t, ok && strings.contains(output, "return all_three(xs, xs, xs)"), err.message)
        } else {
            testing.expect(t, !ok && strings.contains(err.message, "ambiguous protocol overload choose"), err.message)
        }
    }
}

@(test)
protocol_callback_accepts_generic_slice_elements_only_inside_slices :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {callback: string, accepted: bool}{
        {"values", true}, {"choose", true}, {".items", true},
        {"count-row", false}, {"wrong", false}, {".size", false}, {"fixed", false},
    }) {
        source := fmt.tprintf(`(package main)
(import c "kvist:coll")
(defstruct Row [items: []int size: int])
(defn values [x: Row] -> []int x.items)
(defn other [x: int] -> []int nil)
(defn count-row [x: Row] -> int x.size)
(defn fixed [x: Row] -> [2]int (zero [2]int))
(def choose (overload values other))
(def wrong (overload count-row other))
(defn expand [$f: (fn [x: T] -> []$U) xs: (c.Reducible $C $T)] -> [dynamic]U
  (into [dynamic]U (mapcat (fn [x: T] -> []U (f x))) xs))
(defn result [rows: []Row] -> [dynamic]int (expand %s rows))`, example.callback)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == example.accepted, "%s: %s", example.callback, err.message) { continue }
        if ok {
            testing.expect(t, strings.contains(output, "-> []int") && !strings.contains(output, "[]$U"), example.callback)
        } else if example.callback == "fixed" {
            // The element type is already known. A fixed array is still
            // not a slice of that type.
            testing.expect_value(t, err.message, "callback must return []int for Reducible, got [2]int")
        } else {
            testing.expect(t, strings.contains(err.message, "must return []$U"), err.message)
        }
    }
}
