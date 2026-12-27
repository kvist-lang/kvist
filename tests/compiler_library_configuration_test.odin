package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
library_steps_resolve_configuration_from_start :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    program :: open_step_fixture + `
(defstruct Config [state: State enabled?: bool])
(defn configured [c: Config] -> State c.state)
(defn scaled [ratio: f32] -> State (State 0))
(def enabled true)
(def limit 5)
(def ratio (experimental-step [scaled feed finish close 0.5]))
(def selected (experimental-step [configured feed finish close (Config (State limit) enabled)]))
(defn total [xs: []int] -> int
  (let [limit 15 enabled false]
    (transduce (comp selected ratio) + 0 xs)))`
    output, issue, ok := kvist.compile_source(program)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{": Config = Config{State{5}, true}", ": f32 = 0.5", "= configured(", "= scaled("}) {
        testing.expect(t, strings.count(output, expected) == 1, expected)
    }
}

@(test)
library_steps_reject_dynamic_globals_and_non_value_configuration :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    fixture :: open_step_fixture + `
(defstruct Range [low: int high: int])
(defn ranged [band: Range] -> State (State band.high))
(defstruct View [xs: []int])
(defstruct Borrowed [view: View])
(defn borrowed [b: Borrowed] -> State (State 0))
(defn from-data [d: Data] -> State (State 0))
(defn no-arg [] -> State (State 0))
(defn read-limit [] -> int 5)
`
    for example in ([]struct{program, expected: string}{
        {`(def bad (experimental-step [ranged feed finish close (Range 1 (read-limit))]))`, "static argument"},
        {`(def bad (experimental-step [ranged feed finish close (Range :high 2)]))`, "Supply all fields"},
        {`(def dynamic-range (Range 1 (read-limit)))
          (def bad (experimental-step [ranged feed finish close dynamic-range]))`, "static argument"},
        {`(def bad (take false))`, "static limit"},
        {`(defn bad [xs: []int] -> int (transduce (pass 1.5) + 0 xs))`, "argument must be int, got f64"},
        {`(defn bad [xs: []int] -> int (transduce (experimental-step [ranged feed finish close 1]) + 0 xs))`, "argument must be Range, got int"},
        {`(defn bad [xs: []int b: Borrowed] -> int (transduce (experimental-step [borrowed feed finish close b]) + 0 xs))`, "plain configuration value"},
        {`(defn bad [xs: []int d: Data] -> int (transduce (experimental-step [from-data feed finish close d]) + 0 xs))`, "plain configuration value"},
        {`(defn bad [xs: []int] -> int (transduce (experimental-step [no-arg feed finish close 1]) + 0 xs))`, "plain configuration value"},
    }) {
        src := strings.concatenate({fixture, example.program})
        defer delete(src)
        output, issue, ok := kvist.compile_source(src)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok, example.program)
        testing.expect(t, strings.contains(issue.message, example.expected), issue.message)
    }
}
