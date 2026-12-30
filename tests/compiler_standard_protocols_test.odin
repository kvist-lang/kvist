package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

PROTOCOL_MODEL :: `(package main)
(import p "kvist:protocols")
(defprotocol Sized (measure [v: $Self] -> int))
(defstruct Box [x: int])
(defn- get-x [v: Box] -> int v.x)
`
PROTOCOL_REGISTRATION :: `(p.extend-type Box Sized (measure get-x))
`

@(test)
standard_protocols_admit_explicit_value_calls :: proc(t: ^testing.T) {
    source :: PROTOCOL_MODEL + PROTOCOL_REGISTRATION + `
(defn size [v: (Sized $T)] -> int (measure v))
(defn shadow [measure: int] -> int measure)
(defn main []
  (let [box (Box 7)]
    (println (measure box) (size box) (shadow 9))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    when kvist.STATIC_PROTOCOLS {
        if !testing.expect(t, ok, err.message) { return }
        testing.expect(t, strings.contains(output, "get_x(box)"))
        testing.expect(t, strings.contains(output, "return get_x(v)"))
        testing.expect(t, strings.contains(output, "return measure"))
    } else {
        testing.expect(t, !ok && strings.contains(err.message, "KVIST_EXPERIMENTAL_EXTENSIONS"), err.message)
    }
}

@(test)
standard_protocols_reject_wider_contracts :: proc(t: ^testing.T) {
    when !kvist.STANDARD_PROTOCOLS { return }
    for example in ([][2]string{
        {"(defprotocol A (a [v: $Self] -> int) (b [v: $Self] -> int))", "one method"},
        {"(defprotocol A (a [v: $Self] -> int (overload get-x)))", "without an overload"},
        {"(defprotocol A (a [v: $Self] -> (result Self)))", "fixed scalar"},
        {"(defprotocol A (a [v: $Self] -> [n: int ok: bool]))", "fixed scalar"},
        {"(defprotocol A (a [v: $Self] -> []int))", "fixed scalar"},
        {"(defprotocol A (a [v: $Self] -> Data))", "fixed scalar"},
        {"(defprotocol A (a [f: (fn [v: $T] -> T) v: $Self] -> int))", "value method"},
        {"(defprotocol A (a [n: int v: $Self] -> int))", "$Self first"},
        {"(p.extend-type Box Sized (measure [v: Box] -> int v.x))", "one named procedure"},
        {"(p.extend-type Box Sized (measure get-x :source each))", "one named procedure"},
        {"(p.extend-type Box Sized (measure get-x) Sized (measure get-x))", "one named procedure"},
        {"(defn inferred [v: $V] -> int (measure v))", "explicit constraint for measure on $V. Declare the receiver as (Sized $V)"},
        {"(defn size [v: (Sized $T)] -> int (measure v)) (defn inferred [v: $V] -> int (size v))", "explicit constraint"},
        {"(defn two [a: (Sized $A) b: (Sized $B)] -> int (+ (measure a) (measure b)))", "one explicit protocol constraint"},
        {"(defn size [v: (Sized $T)] -> int (measure v)) (def choose (overload get-x size))", "overloaded protocol constraints"},
        {"(defn via [f: (fn [v: Box] -> int) v: Box] -> int (f v)) (defn run [] -> int (via measure (Box 1)))", "static callback parameter"},
        {"(defn run [] (let [f measure] (println (f (Box 1)))))", "direct method call"},
        {"(defstruct Bag [items: []int]) (defn sz [v: Bag] -> int (len v.items)) (p.extend-type Bag Sized (measure sz))", "plain struct"},
        {"(defmacro forge [] `(experimental-extend-protocol Sized Box [measure get-x])) (forge)", "KVIST_EXPERIMENTAL_EXTENSIONS"},
    }) {
        source := strings.concatenate({PROTOCOL_MODEL, PROTOCOL_REGISTRATION, example[0]})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, example[1]), "%s: %s", example[0], err.message)
        testing.expect(t, err.span.start >= len(PROTOCOL_MODEL + PROTOCOL_REGISTRATION), example[0])
    }
}
