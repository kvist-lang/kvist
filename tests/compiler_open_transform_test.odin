package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

open_step_fixture :: `(package main)
(import xf "kvist:xf")
(defstruct State [n: int])
(defn start [n: int] -> State (State n))
(defn feed [s: ^State x: int] -> [v: int more?: bool] (return x true))
(defn finish [s: ^State] -> [v: int more?: bool] (return 0 false))
(defn close [s: ^State] (discard s))
(defmacro pass [n] ` + "`" + `(xf.step start feed finish close ~n))
`

@(test)
library_steps_are_resolved_statically :: proc(t: ^testing.T) {
    program :: open_step_fixture + `
(def rule (pass 2))
(defn sum [xs: []int] -> int (transduce rule + 0 xs))`
    output, issue, ok := kvist.compile_source(program)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    when kvist.CORE_COLLECTIONS {
        if !testing.expect(t, ok, issue.message) { return }
        for call in ([]string{"= start(", ":= feed(", ":= finish(", "defer close("}) {
            testing.expect_value(t, strings.count(output, call), 1)
        }
        testing.expect(t, !strings.contains(output, "[dynamic]"), "a scalar library step should need no collection")
    } else {
        testing.expect(t, !ok && strings.contains(issue.message, "require core collections"), issue.message)
    }
}

@(test)
library_steps_check_the_complete_callback_contract :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for example in ([]struct {program, expected: string}{
        {`(def bad (xf.step start feed finish close))`, "expects 5 arguments"},
        {`(def bad (pass (read-limit)))`, "static argument"},
        {`(defn bad [xs: []int] -> int (transduce (pass true) + 0 xs))`, "argument must be int"},
        {`(defn bad [xs: []bool] -> int (transduce (pass 1) + 0 xs))`, "expects int but pipeline produces bool"},
        {`(defn bad [xs: []int] -> int (transduce (xf.step start feed feed close 1) + 0 xs))`, "finish expects"},
        {`(defn bad [xs: []int] -> int (transduce (xf.step start feed finish missing 1) + 0 xs))`, "unknown library step function"},
        {`(defn bad [xs: []int] (for [x xs :transform (pass 1)] (println x)))`, "require transduce"},
        {`(defn borrow [s: ^State x: []int] -> [v: []int more?: bool] (return x true))
          (defn bad [xs: [][]int] -> int (transduce (xf.step start borrow finish close 1) + 0 xs))`, "Copy borrowed fields"},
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

@(test)
library_step_descriptors_are_private_to_xf :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS || kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct{source, diagnostic: string}{
        {`(def hidden (experimental-step [start feed finish close 2]))`, "use xf.step"},
        {`(defn sum [xs: []int] -> int
           (->> xs (experimental-step [start feed finish close 2]) (transduce + 0)))`, "use xf.step"},
        {`(defmacro fake [n] ` + "`" + `(experimental-step [start feed finish close ~n]))
          (def hidden (fake 2))`, "use xf.step"},
        {`(defn sum [xs: []int] -> int
           (transduce (pass 2) (experimental-checked-reducer + missing) 0 xs))`, "use xf.checked"},
    }) {
        source := strings.concatenate({open_step_fixture, example.source})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, example.diagnostic), issue.message)
    }
}
