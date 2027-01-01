package tests

import "core:fmt"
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
    testing.expect(t, strings.contains(output, "result := choose(xs)"))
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

INTO_SIGNAL_PREFIX :: `(package main)
(import c "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct Signal [items: []int])
(defn pull [step: (fn [acc: $A x: int] -> [value: A done?: bool])
            init: A xs: Signal] -> A
  (c.reduce-slice step init xs.items))
(extend-type Signal c.Reducible (reduce-step pull))
`

@(test)
reduction_state_types_distinguish_different_layouts :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := INTO_SIGNAL_PREFIX + `(defn twice [x: int] -> int (* 2 x))
(defn plain [xs: Signal] -> int (transduce (map twice) + 0 xs))
(defn limited [xs: Signal] -> int (transduce (take 2) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }

    previous := ""
    count := 0
    for line in strings.split_lines(output, context.temp_allocator) {
        if !strings.contains(line, " :: struct { result: ^int") { continue }
        name := strings.trim_space(line[:strings.index(line, " :: struct")])
        testing.expect(t, name != previous)
        previous = name
        count += 1
    }
    testing.expect_value(t, count, 2)
}

@(test)
collection_into_rejects_reducible_source_for_data_target :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := INTO_SIGNAL_PREFIX + `(defn build [before: Data source: Signal]
  (discard (into before source)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(err.message, "into with a Data destination requires sequential Data"), err.message)
    testing.expect_value(t, err.span.start, strings.index(source, "source)))"))
}

@(test)
collection_into_preserves_data_array_and_user_generic_dispatch :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := INTO_SIGNAL_PREFIX + `(defn merge-data [before: Data xs: Data] -> Data (into before xs))
(defn collect [before: [dynamic]int xs: Signal] -> [dynamic]int (into before xs))
(defn client__into-array [before: Data xs: (c.Reducible $C $T)] -> int
  (reduce (fn [n: int x: T] -> int (+ n 1)) (count before) xs))
(defn custom [before: Data xs: Signal] -> int (client__into-array before xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "__data__into(before, xs)"))
    testing.expect(t, strings.contains(output, "return c__into_array__kvist_mapping_"))
    testing.expect(t, strings.contains(output, "return client__into_array__kvist_mapping_"))
}

@(test)
destructured_overloads_keep_concrete_reduction_sources :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(import c "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct Item [id: int])
(defstruct Rows [items: []Item])
(defstruct Joined [items: []Item])
(defstruct Field [n: int])
(def field (Field 1))
(defn by [n: int] -> Field (Field n))
(defn get-field [key: Field] -> [row: Item ok: bool] (return (Item key.n) true))
(defn get-number [key: int] -> [n: int ok: bool] (return key true))
(def lookup (overload get-number get-field))
(defn from-one [item: Item key: Field] -> [rows: Rows ok: bool] (return (Rows) true))
(defn from-many [items: Rows key: Field] -> [joined: Joined ok: bool] (return (Joined items.items) true))
(def select (overload from-many from-one))
(defn visit [step: (fn [a: $A x: Item] -> [v: A done?: bool]) init: A xs: Rows] -> A
  (c.reduce-slice step init xs.items))
(defn scan [step: (fn [a: $A x: Item] -> [v: A done?: bool]) init: A xs: Joined] -> A
  (c.reduce-slice step init xs.items))
(extend-type Rows c.Reducible (reduce-step visit))
(extend-type Joined c.Reducible (reduce-step scan))
(defn main []
  (let [[item _] (lookup field)
        [rows _] (select item field)
        [x hit] (first rows)
        [same _] (lookup (by 1))
        [more _] (select same field)
        [joined _] (select more field)
        ids (into [dynamic]int (map .id) joined) :defer]
    (println hit x.id (len ids))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    // Odin still dispatches the overloads. Kvist can select both distinct
    // adapters when lowering the next uses of the destructured values.
    for fragment in ([]string{
        "rows, _ := select(item, field)", "joined, _ := select(more, field)",
        "visit__kvist_capture_", "_ = scan(kvist_step,",
    }) {
        testing.expect(t, strings.contains(output, fragment), fragment)
    }
}

@(test)
destructured_overloads_leave_ambiguous_sources_unknown :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for sample in ([]struct{first, other, actual: string}{
        {"Key", "Rich", "Rich"}, {"Key", "$T", "Key"}, {"Key", "any", "Key"},
        {"int", "Rich", "int"}, {"int", "i64", "int"}, {"int", "any", "int"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Key [n: int])
(defstruct Rich [key: Key :using])
(defn left [x: %s] -> [rows: []int ok: bool] (return nil true))
(defn right [x: %s] -> [rows: []string ok: bool] (return nil true))
(def lookup (overload left right))
(defn probe [key: %s]
  (let [[rows ok] (lookup key) [value hit] (first rows)]
    (println value hit ok)))`, sample.first, sample.other, sample.actual)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "cannot infer receiver type for Reducible"),
                        "%v: %s", sample, err.message)
    }
}
