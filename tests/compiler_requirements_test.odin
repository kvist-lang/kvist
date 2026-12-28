package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
requirements_follow_associated_values_and_static_callbacks :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := `(defprotocol Lookup (lookup [xs: $Self key: int] -> [stamp: int item: (result Self) ok: bool]))
(defprotocol Rated (rate [x: $Self] -> int))
(defn- rank [x: $T] -> int (rate x))
(defn forward [x: $Name] -> int (rank x))
(defn rating [xs: (Lookup $C $V)] -> int
  (let [[stamp v ok] (lookup xs 0)]
    (if ok (forward v) 0)))
(defn direct [xs: (Lookup $C $V)] -> [n: int ok: bool]
  (let [[_ v] (try (lookup xs 0))] (return (rate v) true)))
(defn indirect [$read: (fn [source: C] -> [item: Value ok: bool]) source: (Lookup $C $Value)] -> int
  (let [[item ok] (read source)] (if ok (rate item) 0)))`
    output, err, ok := kvist.requirements_source("inspection.kvist", source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    for expected in ([]string{
        "rating\tdeclared\tC\tLookup\tinspection.kvist\t5\t20",
        "rating\tinferred\tV\tRated\tinspection.kvist\t3\t29\trating -> forward -> rank -> Rated.rate",
        "direct\tinferred\tV\tRated",
        "indirect\tinferred\tValue\tRated",
    }) { testing.expect(t, strings.contains(output, expected), output) }
    testing.expect_value(t, strings.count(output, "\n"), 9)
}

@(test)
requirements_ignore_shadowed_calls_and_terminate_on_cycles :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := `(defprotocol Rated (rate [x: $Self] -> int))
(defn shadow [x: $X] -> int (let [x 1] (rate x)))
(defn shadow-method [x: $X rate: (fn [v: X] -> int)] -> int (rate x))
(defn ignore [x: $X] -> int (do (quote (rate x)) 0))
(defn left [x: $A] -> int (right x))
(defn right [x: $B] -> int (if true (+ (rate x) (rate x)) (left x)))
(defn explicit [x: (Rated $E)] -> int (right x))
(defn choose [a: $Subject b: Subject] -> int (rate (if true a b)))`
    output, err, ok := kvist.requirements_source("cycle.kvist", source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    testing.expect(t, strings.contains(output, "left -> right -> Rated.rate"), output)
    testing.expect(t, strings.contains(output, "explicit\tdeclared\tE\tRated"), output)
    testing.expect(t, strings.contains(output, "choose\tinferred\tSubject\tRated"), output)
    testing.expect_value(t, strings.count(output, "\n"), 5)
}

@(test)
requirements_use_the_supplied_buffer_even_when_empty :: proc(t: ^testing.T) {
    for source in ([]string{"", "(defn simple [x: $T] -> T x)"}) {
        output, err, ok := kvist.requirements_source("new-file.kvist", source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, ok, err.message)
        testing.expect_value(t, strings.count(output, "\n"), 1)
    }
    _, err, ok := kvist.requirements_source("broken.kvist", "(defn broken [")
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && err.message != "")
}
