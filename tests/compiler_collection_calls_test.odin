package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
collection_overload_resolution_preserves_odin_choices :: proc(t: ^testing.T) {
    source := `(package main)
(defn on-int [xs: []int] -> int (count xs))
(defn on-bool [xs: []bool] -> int (count xs))
(defn on-data [xs: Data] -> Data xs)
(def choose (overload on-int on-data on-bool))
(defn native [xs: []int] -> int (choose xs))
(defn managed [xs: Data] -> int
  (let [result (choose xs)] (count result)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    // Two array members remain plausible. Only Data is unambiguous.
    testing.expect(t, strings.contains(output, "return choose(xs)"))
    testing.expect(t, strings.contains(output, "result := on_data(xs)"))
    testing.expect(t, strings.contains(output, "kvist_data_count(result)"))
}

@(test)
collection_overload_resolution_respects_shadowed_data :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Data [n: int])
(defn on-int [xs: []int] -> int (count xs))
(defn on-data [xs: Data] -> int xs.n)
(def choose (overload on-int on-data))
(defn size [xs: Data] -> int (choose xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect(t, strings.contains(output, "return choose(xs)"))
    testing.expect(t, !strings.contains(output, "kvist_data_release"))
}
