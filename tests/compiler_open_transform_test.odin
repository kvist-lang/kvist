package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

open_step_fixture :: `(package main)
(defstruct State [n: int])
(defn start [n: int] -> State (State n))
(defn feed [s: ^State x: int] -> [v: int more?: bool] (return x true))
(defn finish [s: ^State] -> [v: int more?: bool] (return 0 false))
(defn close [s: ^State] (discard s))
(defmacro pass [n] ` + "`" + `(experimental-step [start feed finish close ~n]))
`

@(test)
library_steps_are_opt_in_and_resolved_statically :: proc(t: ^testing.T) {
    program :: open_step_fixture + `
(def rule (pass 2))
(defn sum [xs: []int] -> int (transduce rule + 0 xs))`
    output, issue, ok := kvist.compile_source(program)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    when kvist.EXPERIMENTAL_EXTENSIONS {
        if !testing.expect(t, ok, issue.message) { return }
        for call in ([]string{"= start(", ":= feed(", ":= finish(", "defer close("}) {
            testing.expect_value(t, strings.count(output, call), 1)
        }
        testing.expect(t, !strings.contains(output, "[dynamic]"), "a scalar library step should need no collection")
    } else {
        testing.expect(t, !ok && strings.contains(issue.message, "KVIST_EXPERIMENTAL_EXTENSIONS"), issue.message)
    }
}

@(test)
library_steps_check_the_complete_callback_contract :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {program, expected: string}{
        {`(def bad (experimental-step [start feed finish close]))`, "library step expects"},
        {`(def bad (pass (read-limit)))`, "static argument"},
        {`(defn bad [xs: []int] -> int (transduce (pass true) + 0 xs))`, "argument must be int"},
        {`(defn bad [xs: []bool] -> int (transduce (pass 1) + 0 xs))`, "expects int but pipeline produces bool"},
        {`(defn bad [xs: []int] -> int (transduce (experimental-step [start feed feed close 1]) + 0 xs))`, "finish expects"},
        {`(defn bad [xs: []int] -> int (transduce (experimental-step [start feed finish missing 1]) + 0 xs))`, "unknown library step function"},
        {`(defn bad [xs: []int] (for [x xs :transform (pass 1)] (println x)))`, "require transduce"},
        {`(defn borrow [s: ^State x: []int] -> [v: []int more?: bool] (return x true))
          (defn bad [xs: [][]int] -> int (transduce (experimental-step [start borrow finish close 1]) + 0 xs))`, "Copy borrowed fields"},
    }) {
        src := strings.concatenate({open_step_fixture, example.program})
        defer delete(src)
        output, issue, ok := kvist.compile_source(src)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok, example.program)
        testing.expect(t, strings.contains(issue.message, example.expected), issue.message)
    }
}
