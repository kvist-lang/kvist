package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

lookup_keys_source :: `(package main)
(defstruct SKU [id: int])
(def Key SKU)
(defstruct Table [n: int])
(defn pos [x: Table i: int] -> [n: int known: bool] (return x.n (= i 0)))
(defn sku [x: Table s: Key] -> [n: int known: bool] (return x.n (= s.id 7)))
(defprotocol Lookup
  (at [xs: $Self index: int] -> [item: (result Self) ok: bool] (overload pos))
  (by-sku [xs: $Self key: SKU] -> [item: (result Self) ok: bool] (overload sku)))
(defn via [$read: (fn [xs: C key: K] -> [v: V found: bool])
           xs: (Lookup $C $V) key: $K] -> [v: V found: bool]
  (let [x (try (read xs key))] (return x true)))
(defn keyed [xs: (Lookup $C $V) key: SKU] -> [item: V ok: bool]
  (by-sku xs key))
(defn exists? [xs: (Lookup $C) key: SKU] -> bool
  (let [[_ ok] (by-sku xs key)] ok))
`

@(test)
protocol_lookup_keys_report_the_bad_argument :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{call, arg, reason: string}{
        {"(at empty (SKU 91))", "(SKU 91)", "at argument 2 (index) expected int, got SKU"},
        {"(by-sku empty 91)", "91", "by-sku argument 2 (key) expected SKU, got int"},
        {"(keyed empty 91)", "91", "keyed argument 2 (key) expected SKU, got int"},
        {"(exists? empty 91)", "91", "argument 2 (key) expected SKU, got int"},
        {"(via at empty (SKU 91))", "(SKU 91)", "at argument 2 (index) expected int, got SKU"},
        {"(via by-sku empty 91)", "91", "by-sku argument 2 (key) expected Key, got int"},
        {"(via by-sku empty wrong)", "wrong", "by-sku argument 2 (key) expected Key, got bool"},
    }) {
        source := fmt.aprintf("%s(defn main [] (let [empty (zero Table) wrong true] (println %s)))", lookup_keys_source, sample.call)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.reason), fmt.tprintf("%s: %s", sample.call, issue.message))
        testing.expect_value(t, issue.span.start, strings.last_index(source, sample.arg))
    }
}

@(test)
protocol_lookup_keys_select_the_operation_callback :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := fmt.aprintf(`%s
(defn custom [xs: Table k: int] -> [n: int ok: bool] (return 71 true))
(defn outer [$by-sku: (fn [xs: Table key: int] -> [v: int found: bool]) t: Table] -> [v: int found: bool]
  (via by-sku t 0))
(defn main []
  (let [empty (zero Table)
        [d yes] (outer custom empty)
        [a hit] (via at empty 1)
        [b found] (via by-sku empty (SKU 7))
        [c ok] (keyed empty (zero Key))]
    (println a hit b found c ok d yes)))`, lookup_keys_source)
    defer delete(source)
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{"(pos, empty, 1)", "(sku, empty, SKU{7})", "$read: proc(xs: Table, key: int)",
                             "$read: proc(xs: Table, key: SKU)", "return sku(xs, key)", ", by_sku, t, 0)", ":= read(xs, key)"}) {
        testing.expect(t, strings.contains(output, expected), output)
    }
}

@(test)
protocol_lookup_keys_preserve_callback_contracts :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{signature, reason: string}{
        {"$read: (fn [xs: SKU key: K] -> [n: V ok: bool])", "no implementation of by-sku for SKU"},
        {"$read: (fn [xs: C] -> [n: V ok: bool])", "by-sku expects 2 arguments"},
        {"$read: (fn [xs: C key: K] -> V)", "by-sku returns 2 results"},
        {"$read: (fn [xs: C key: K] -> [n: bool ok: bool])", "by-sku result 1 expected bool, got int"},
        {"$read: (fn [xs: C key: K] -> [n: V ok: int])", "by-sku result 2 expected int, got bool"},
        {"read: (fn [xs: C key: K] -> [n: V ok: bool])", "static callback parameter such as $read"},
    }) {
        source := fmt.aprintf(`%s
(defn probe [%s xs: (Lookup $C $V) key: $K] -> int 1)
(defn main [] (println (probe by-sku (zero Table) (SKU 0))))`, lookup_keys_source, sample.signature)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.reason), fmt.tprintf("%s: %s", sample.signature, issue.message))
        testing.expect_value(t, issue.span.start, strings.last_index(source, "by-sku"))
    }
}

@(test)
protocol_lookup_methods_need_only_a_static_function_signature :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{call, reason, site: string}{
        {"(get-or at (zero Table) 1 -1)", "", "(pos, "},
        {"(get-or by-sku (zero Table) (SKU 3) -1)", "", "(sku, "},
        {"(get-or at (zero Table) (SKU 3) -1)", "expected int, got SKU", "(SKU 3)"},
        {"(get-or by-sku (zero Table) 91 -1)", "expected Key, got int", "91"},
        {"(get-or by-sku (zero SKU) 91 -1)", "no implementation of by-sku for SKU", "by-sku"},
        {"(get-or at (zero Table) 1 true)", "result 1 expected bool, got int", "at (zero Table)"},
    }) {
        source := fmt.aprintf(`%s
(defn get-or [$read: (fn [xs: $C key: $K] -> [item: $V found: bool])
              xs: C key: K fallback: V] -> V
  (let [[item found] (read xs key)] (if found item fallback)))
(defn main [] (println %s))`, lookup_keys_source, sample.call)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if sample.reason == "" {
            testing.expect(t, ok && strings.contains(output, sample.site), issue.message)
        } else {
            testing.expect(t, !ok && strings.contains(issue.message, sample.reason), issue.message)
            testing.expect_value(t, issue.span.start, strings.last_index(source, sample.site))
        }
    }
}
