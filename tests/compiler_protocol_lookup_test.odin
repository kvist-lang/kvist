package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
protocol_lookup_checks_the_associated_slot :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{result, reason: string}{
        {"[item: (result Self)]", "requires (result Self) in a tuple"},
        {"[item: (result Other) ok: bool]", "requires (result Self) in a tuple"},
        {"[item: (result Self) other: (result Self)]", "only one named result can supply the associated item"},
        {"[item: (result Self) other: []Data]", "requires a slice of concrete plain elements"},
        {"[item: (result Self) item: int]", "duplicate result name item"},
    }) {
        source := fmt.aprintf(`(package main)
(defprotocol Lookup (lookup [xs: $Self key: int] -> %s))`, sample.result)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.reason), issue.message)
        testing.expect_value(t, issue.span.start, strings.index(source, "[item:"))
    }
}

@(test)
protocol_lookup_rejects_hidden_result_lifetimes :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for ty in ([]string{"Data", "[]int", "string", "^int", "[dynamic]int", "View", "Nested", "Alias", "$T"}) {
        source := fmt.aprintf(`(package main)
(defstruct Table [n: int])
(defstruct View [bytes: []u8])
(defstruct Nested [view: View])
(def Alias Data)
(defn find-row [x: Table key: int] -> [id: int row: %s valid: bool] (return))
(defprotocol Lookup (lookup [xs: $Self key: int] -> [id: int item: (result Self) ok: bool] (overload find-row)))`, ty)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "associated result 2 (item) must be a concrete plain value"),
                       fmt.tprintf("%s: %s", ty, issue.message))
        testing.expect_value(t, issue.span.start, strings.index(source, "(defn find-row"))
    }
}

@(test)
protocol_lookup_requires_one_consistent_item :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{program, reason: string}{
        {`(defprotocol Lookup (lookup [xs: $Self key: int] -> [value: int ok: bool]))
(defn get-or [xs: (Lookup $C $V) key: int other: V] -> V other)`, "protocol Lookup has no item type"},
        {`(defstruct Table [n: int])
(defn pick [t: Table] -> bool true)
(defn fetch [t: Table k: int] -> [val: int valid: bool] (return 2 true))
(defprotocol Lookup
  (first-value [xs: $Self] -> (result Self) (overload pick))
  (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool] (overload fetch)))`,
         "inconsistent item types: first-value uses bool, lookup uses int"},
        {`(defstruct Table [n: int])
(defn fetch [t: Table k: int] -> [val: int valid: int] (return 2 1))
(defprotocol Lookup (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool] (overload fetch)))`,
         "result 2 (ok) must be bool, got int"},
        {`(defn fetch [t: []$T k: int] -> [val: int valid: bool] (return 2 true))
(defprotocol Lookup (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool] (overload fetch)))`,
         "named associated results require a concrete receiver"},
    }) {
        source := fmt.aprintf("(package main)\n%s", sample.program)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.reason), issue.message)
    }
}

@(test)
protocol_lookup_rejects_a_conflicting_consumer :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{call, reason: string}{
        {"(get-or xs 0 3)", "argument 3 must match the Lookup value for Table, expected Row, got int"},
        {"(fallback 3 xs)", "argument 1 must match the Lookup value for Table, expected Row, got int"},
        {"(score twice xs)", "expected proc(value: Row) -> int callback, got proc(int) -> int"},
        {"(get-or 42 0 3)", "expected Lookup receiver, got int"},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct Row [count: int])
(defstruct Table [rows: []Row])
(defn fetch [x: Table k: int] -> [val: Row valid: bool] (return (zero Row) false))
(defprotocol Lookup (lookup [xs: $Self key: int] -> [value: (result Self) ok: bool] (overload fetch)))
(defn get-or [xs: (Lookup $C $V) key: int fallback: V] -> V
  (let [[v ok] (lookup xs key)] (if ok v fallback)))
(defn fallback [default: V xs: (Lookup $C $V)] -> V (get-or xs 0 default))
(defn twice [n: int] -> int (+ n n))
(defn score [$f: (fn [value: V] -> int) xs: (Lookup $C $V)] -> int
  (let [[v ok] (lookup xs 0)] (if ok (f v) 0)))
(defn main [] (let [xs (zero Table)] (println %s)))`, sample.call)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.reason), issue.message)
        testing.expect(t, issue.span.start >= strings.index(source, sample.call), issue.message)
    }
}

@(test)
protocol_lookup_try_uses_the_callers_item_name :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for ty in ([]string{"Value", "bool"}) {
        source := fmt.aprintf(`(package main)
(defstruct Table [n: int])
(defn fetch [x: Table] -> [key: int val: int valid: bool] (return 0 x.n true))
(defprotocol Lookup (lookup [xs: $Self] -> [id: int value: (result Self) ok: bool] (overload fetch)))
(defn forward [xs: (Lookup $C $V)] -> [v: V ok: bool]
  (let [[k item] (try (lookup xs))] (return item true)))
(defn relay [xs: (Lookup $Source $Value)] -> [item: Value valid: bool]
  (let [v: %s (try (forward xs))] (return v true)))
(defn main [] (let [[n ok] (relay (zero Table))] (println n ok)))`, ty)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if ty == "bool" {
            testing.expect(t, !ok && strings.contains(issue.message, "try yields Value, expected bool"), issue.message)
        } else if testing.expect(t, ok, issue.message) {
            testing.expect(t, strings.contains(output, "(item: int, valid: bool)"), output)
            testing.expect(t, !strings.contains(output, "result(Self)"), output)
        }
    }
}

@(test)
protocol_lookup_try_uses_a_shared_item_across_methods :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defstruct Table [n: int])
(defn first-value [x: Table] -> int x.n)
(defn fetch [x: Table] -> [num: int valid: bool] (return x.n true))
(defn fetch-other [x: Table] -> [num: int valid: bool] (return x.n true))
(defprotocol Lookup
  (read [xs: $Self] -> (result Self) (overload first-value))
  (lookup [xs: $Self] -> [value: (result Self) ok: bool] (overload fetch))
  (lookup-other [xs: $Self] -> [value: (result Self) ok: bool] (overload fetch-other)))
(defn forward [xs: (Lookup $C $V)] -> [v: V ok: bool]
  (let [item: V (try (lookup-other xs))] (return item true)))
(defn relay [xs: (Lookup $Source $Value)] -> [item: Value valid: bool]
  (let [v: Value (try (forward xs))] (return v true)))
(defn main [] (let [[n ok] (relay (zero Table))] (println n ok)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, " := fetch_other(xs)"), output)
}

@(test)
protocol_lookup_try_tracks_each_forwarded_receiver :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for ty in ([]string{"Right", "Left"}) {
        source := fmt.aprintf(`(package main)
(defstruct Table [n: int])
(defstruct Flag [ok: bool])
(defn fetch [x: Table] -> [val: int valid: bool] (return x.n true))
(defn check [x: Flag] -> [val: bool valid: bool] (return x.ok true))
(defprotocol Lookup (lookup [xs: $Self] -> [value: (result Self) ok: bool] (overload fetch check)))
(defn pair [a: (Lookup $A $X) b: (Lookup $B $Y)] -> [y: Y ok: bool]
  (let [_ (try (lookup a)) by (try (lookup b))] (return by true)))
(defn relay [l: (Lookup $L $Left) r: (Lookup $R $Right)] -> [item: Right valid: bool]
  (let [x: %s (try (pair l r))] (return x true)))
(defn main [] (let [[v ok] (relay (zero Table) (zero Flag))] (println v ok)))`, ty)
        defer delete(source)
        out, issue, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&issue)
        if ty == "Left" {
            testing.expect(t, !ok && strings.contains(issue.message, "try yields Right, expected Left"), issue.message)
        } else if testing.expect(t, ok, issue.message) {
            testing.expect(t, strings.contains(out, "(item: bool, valid: bool)"), out)
        }
    }
}
