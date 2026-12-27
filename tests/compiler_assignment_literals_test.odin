package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
set_vector_uses_the_destination_array_type :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Window [items: []int])
(defstruct Box [w: Window])
(defstruct Batch [items: [dynamic]i32])
(defn pick [input: []int] -> int
  (let [w (Window input)
        box (Box (Window input))
        values input
        pair: [2]i32 [3 4]
        batch (Batch nil)]
    (set! w.items [1 2])
    (set! box.w.items [])
    (set! values [3 4])
    (set! pair [4 5])
    (set! batch.items [2 3])
    (defer (delete batch.items))
    (+ w.items[1] (count box.w.items) values[0] (int pair[1]) (int batch.items[1]))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    assignments := []string{
        "w.items = []int{1, 2}",
        "box.w.items = []int{}",
        "values = []int{3, 4}",
        "pair = [2]i32{4, 5}",
        "batch.items = [dynamic]i32{2, 3}",
    }
    for assignment in assignments {
        testing.expect_value(t, strings.contains(output, assignment), true)
    }
}
