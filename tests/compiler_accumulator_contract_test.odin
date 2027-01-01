package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// These adapters share the same public protocol signature. A safe
// driver only passes the address to the step and threads its result.
accumulator_program :: proc(driver, call, extra: string) -> string {
    return fmt.tprintf(`(package main)
(import c "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct Stream [items: []int cursor: ^int])
%s
(defn visit [yield: (fn [a: $A x: int] -> [value: A done?: bool]) initial: A stream: Stream] -> A
  %s)
(extend-type Stream c.Reducible (reduce-step visit))
(defn put! [dst: (ptr (map int int)) n: int] -> (ptr (map int int))
  (set! (deref dst)[n] n)
  dst)
(defn build [xs: Stream ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    (discard %s)
    (when (not ok) (delete out) (return nil false))
    (return out true)))
(defn inspect [xs: Stream]
  (let [[table _] (build xs true)] (println (len table))))`, extra, driver, call)
}

expect_threaded_owner :: proc(t: ^testing.T, source, label: string) {
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expectf(t, ok, "%s: %s", label, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    caller := aggregate_handoff_proc_body(result.output, "inspect")
    testing.expectf(t, strings.count(caller, "delete(table)") == 1, "%s: %s", label, caller)
    for warning in result.warnings { testing.expectf(t, false, "%s: %s", label, warning.message) }
}

@(test)
accumulator_contract_follows_driver_and_forwarder_slots :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    call :: "(reduce put! (addr out) xs)"
    for driver in ([]string{
        "(c.reduce-source yield initial stream.items)",
        `(let [current initial]
           (for [x stream.items]
             (let [[after finished] (yield current x)]
               (when finished (return after))
               (set! current after)))
           current)`,
        `(loop [state initial]
           (let [[n valid] (next stream)]
             (if valid
               (let [[value stop] (yield state n)] (if stop value (recur value)))
               state)))`,
        "(relay stream.items initial yield)",
        "(c.reduce-cursor yield initial pull stream.cursor)",
    }) {
        source := accumulator_program(driver, call, `
(defn pull [cursor: ^int] -> [n: int valid: bool] (return 0 false))
(defn next [xs: Stream] -> [n: int valid: bool] (return 0 false))
(defn relay [items: []int base: $A action: (fn [a: A x: int] -> [value: A done?: bool])] -> A
  (c.reduce-slice action base items))`)
        expect_threaded_owner(t, source, driver)
    }
}

@(test)
accumulator_contract_rejects_unproven_driver_effects :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for driver in ([]string{
        "(let [copy initial] (println copy) copy)",
        "(relay stream.items initial yield)",
        "(if (= (len stream.items) 0) (zero A) initial)",
        "(let [alias initial] (set! alias (zero A)) alias)",
        "(let [[after done] (yield initial 0)] (println after) after)",
        "(let [[after done] (yield initial 0)] (when done (return (zero A))) after)",
        "(loop [current initial] (if (= (len stream.items) 0) current (recur (zero A))))",
        "(let [initial (zero A)] initial)",
    }) {
        source := accumulator_program(driver, "(reduce put! (addr out) xs)", `
(defn relay [items: []int base: $A action: (fn [a: A x: int] -> [value: A done?: bool])] -> A
  (println base)
  (c.reduce-slice action base items))`)
        expect_unproven_storage(t, source, driver)
    }
}

@(test)
accumulator_contract_checks_fold_body_before_trusting_signature :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    driver :: "(c.reduce-source yield initial stream.items)"
    call :: "(walk xs put! (addr out))"
    for body in ([]string{
        "(return (apply acc x) false)",
        "(println acc) (return (apply acc x) false)",
        "(return (apply acc x) (inspect-seed acc))",
        "(return (zero A) true)",
    }) {
        extra := fmt.tprintf(`(defn inspect-seed [a: $A] -> bool (println a) false)
(defn walk [rows: $C $apply: (fn [a: $A x: $T] -> A) seed: A] -> A
  (c.reduce-step (fn [acc: A x: T] -> [value: A done?: bool] %s) seed rows))`, body)
        source := accumulator_program(driver, call, extra)
        if body == "(return (apply acc x) false)" {
            expect_threaded_owner(t, source, body)
        } else {
            expect_unproven_storage(t, source, body)
        }
    }
}
