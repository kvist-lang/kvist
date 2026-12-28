package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
protocol_self_matches_receiver_after_fixed_parameters :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {call, problem: string}{
        {"(between 0 a a a)", ""},
        {"(between 0 a b a)", "argument 3 must match argument 2, expected A, got B"},
        {"(between 0 a a b)", "argument 4 must match argument 2, expected A, got B"},
        {"(inside a a)", ""},
        {"(inside a b)", "argument 2 must match argument 1, expected A, got B"},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct A [n: int])
(defstruct B [n: int])
(defn test-range [x: int a: A lo: A hi: A] -> bool true)
(defprotocol Range
  (between [x: int a: $Self lo: Self hi: Self] -> bool (overload test-range)))
(defn inside [a: (Range $T) b: T] -> bool (between 0 a b b))
(defn f [a: A b: B] -> bool %s)`, example.call)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if example.problem == "" {
            testing.expect(t, ok && strings.contains(output, "test_range(0, a,"), err.message)
        } else {
            testing.expect(t, !ok && strings.contains(err.message, example.problem), err.message)
            testing.expect_value(t, source[err.span.start], u8('b'))
        }
    }
}

@(test)
protocol_self_rejects_invalid_declarations :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {params, problem: string}{
        {"a: $Self b: $Self", "requires one $Self"},
        {"a: Self b: $Self", "introduce $Self before using Self"},
        {"a: $Self b: Self", "argument 2 must be A"},
        {"a: $Self b: int", "argument 2 must be int"},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct A [n: int])
(defstruct B [n: int])
(defn impl [a: A b: B] -> bool true)
(defprotocol Relation (related? [%s] -> bool (overload impl)))`, example.params)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, example.problem), err.message)
    }
}

@(test)
protocol_self_matches_array_shape :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for ty in ([]string{"[2]int", "[3]int", "[2]string"}) {
        source := fmt.aprintf(`(package main)
(defn impl [a: [$N]$E b: [N]E] -> bool true)
(defprotocol Relation (related? [a: $Self b: Self] -> bool (overload impl)))
(defn f [a: [2]int b: %s] -> bool (related? a b))`, ty)
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if ty == "[2]int" {
            testing.expect(t, ok && strings.contains(output, "return impl(a, b)"), err.message)
        } else {
            testing.expect(t, !ok && strings.contains(err.message, "must match argument 1"), err.message)
        }
    }
}
