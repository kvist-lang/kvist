package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
constructor_fields_scope_temporary_collection_inputs :: proc(t: ^testing.T) {
    source := `(package main)
(def Buf (dynamic int))
(defstruct Frame [before: int numbers: Buf after: int])
(defn mark [step: ^int expected: int] -> int
  (inc! step^) expected)
(defn fresh [step: ^int] -> Buf
  (Buf [(mark step 2) 10]))
(defn adjusted [n: int values: Buf] -> Buf
  (let [out (make Buf 0 (count values))]
    (for [v values] (append (addr out) (+ n v)))
    out))
(defn build [run: bool step: ^int] -> Frame
  (if run
    (Frame (mark step 0) (adjusted (mark step 1) (fresh step)) (mark step 3))
    (Frame 10 (Buf [8]) 12)))
(defn tally [step: ^int] -> Frame
  (Frame :before (count (fresh step))
         :numbers (fresh step)
         :after (+ 1 (count (fresh step)))))
(defstruct Answer [ready: bool])
(defn ready [run: bool step: ^int] -> Answer
  (Answer :ready (and run (> (count (fresh step)) 0))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }

    // The two direct field transfers and adjusted's output escape the
    // constructor. Only its input and the three measured arrays are temporary.
    testing.expect_value(t, strings.count(output, "defer delete(kvist_thread_"), 4)
    testing.expect(t, strings.contains(output, "numbers = fresh(step)"))
    order := []string{"if run {", "mark(step, 0)", ":= mark(step, 1)", ":= fresh(step)",
                      "defer delete(kvist_thread_", "return adjusted(", "mark(step, 3)",
                      "ready :: proc", "&&", ":= fresh(step)", "defer delete(kvist_thread_"}
    rest := output
    for part in order {
        at := strings.index(rest, part)
        testing.expect(t, at >= 0, part)
        if at < 0 { return }
        rest = rest[at + len(part):]
    }
}

@(test)
constructor_fields_preserve_nested_borrow_boundaries :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct View [xs: []int])
(defn fresh [] -> [dynamic]int ([dynamic]int [1]))
(defn borrow [xs: [dynamic]int] -> []int (slice xs 0))
(defn bad [] -> View (View (borrow (fresh))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, ok, false)
    testing.expect(t, strings.contains(err.message, "returns an owned result"), err.message)
}
