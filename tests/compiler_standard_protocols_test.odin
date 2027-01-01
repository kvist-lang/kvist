package tests

import "core:fmt"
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
        {"(defn two [a: (Sized $A) b: $B] -> int (+ (measure a) (measure b)))", "explicit constraint for measure on $B"},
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

@(test)
scalar_protocol_accepts_borrowed_text_in_nested_rows :: proc(t: ^testing.T) {
    source :: `(package main)
(import p "kvist:protocols")
(defstruct Person [name: string days: int])
(defenum Status [Ready Missing])
(defstruct Row [person: Person status: Status])
(defprotocol Available (available? [row: $Self] -> bool))
(defprotocol Terms (days [row: $Self] -> int))
(defn ready? [row: Row] -> bool (= row.status .Ready))
(defn term [row: Row] -> int row.person.days)
(p.extend-type Row Available (available? ready?))
(p.extend-type Row Terms (days term))
(def selected (comp (filter available?) (map days)))
(defn total [rows: []Row] -> int (transduce selected + 0 rows))
(defn count-ready [rows: []Row] -> int (count-if available? rows))
(defn check [row: (Available $T)] -> bool (available? row))
(defn main [] (println (check (Row (Person "A" 0) .Ready))))`
    out, issue, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.count(out, "ready_p(") >= 2 && strings.contains(out, "term("), out)
    testing.expect(t, !strings.contains(out, "delete(") && !strings.contains(out, "clone("), out)
    when !kvist.STANDARD_PROTOCOLS { return }
    for ty in ([]string{"[]byte", "Data", "^int", "[dynamic]int"}) {
        invalid, _ := strings.replace_all(source, "name: string", fmt.tprintf("name: %s", ty))
        defer delete(invalid)
        result, err, valid := kvist.compile_source(invalid)
        defer delete(result)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !valid && strings.contains(err.message, "plain struct"), "%s %s", ty, err.message)
    }
}

@(test)
standard_protocols_match_each_explicit_receiver :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    source :: PROTOCOL_MODEL + PROTOCOL_REGISTRATION + `
(defstruct Packet [bytes: int])
(defprotocol Cost (cost [p: $Self] -> int))
(defn bytes [p: Packet] -> int p.bytes)
(defn fee [p: Packet] -> int (+ p.bytes 1))
(p.extend-type Packet Sized (measure bytes))
(p.extend-type Packet Cost (cost fee))
(defn total [a: (Sized $A) b: (Sized $B)] -> int (+ (measure a) (measure b)))
(defn combine-fees [a: (Sized $A) b: (Cost $B)] -> int (+ (measure a) (cost b)))
(defn forward [p: (Cost $P) x: (Sized $X)] -> int (combine-fees x p))
(defn main [] (println (total (Box 2) (Packet 3)) (total (Box 2) (Box 4)) (forward (Packet 4) (Box 1))))`
    out, err, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for call in ([]string{"get_x(a)", "bytes(b)", "get_x(b)", "fee(b)"}) {
        testing.expect(t, strings.contains(out, call), out)
    }
}

@(test)
standard_protocols_compose_public_adapters :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    prefix :: PROTOCOL_MODEL + "(defmacro register [type] `(p.extend-type ~type Sized (measure get-x)))\n"
    source :: prefix + "(defmacro adopt [type] `(register ~type)) (adopt Box)\n" +
              "(defn width [x: Box] -> int (measure x))"
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "return get_x(x)"), output)

    when !kvist.STANDARD_PROTOCOLS { return }
    for sample in ([][2]string{
        {"`(p.extend-type Box Sized (measure [v: Box] -> int v.x))", "one named procedure"},
        {"`(p.extend-type Box Sized (measure get-x) Sized (measure get-x))", "one named procedure"},
        // A genuine registration cannot authorize a sibling's internal form.
        {"(forms `(register Box) `(experimental-extend-protocol Sized Box [measure get-x]))", "KVIST_EXPERIMENTAL_EXTENSIONS"},
    }) {
        invalid := fmt.tprintf("%s(defmacro wrapper [] %s)\n(wrapper)", prefix, sample[0])
        out, err, accepted := kvist.compile_source(invalid)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !accepted && strings.contains(err.message, sample[1]), "%s: %s", sample[0], err.message)
        testing.expect(t, err.span.start == len(invalid)-len("(wrapper)"), sample[0])
    }
}
