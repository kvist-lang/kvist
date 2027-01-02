package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

overload_slice_procedures :: `(package main)
(defn plain [xs: []int] -> int (len xs))
(defn checked [xs: []int check: (fn [n: int] -> bool)] -> int
  (if (check (len xs)) (len xs) 0))
(defn ok [n: int] -> bool (> n 0))
`

run_overload_slice_program :: proc(t: ^testing.T, output, expected: string) {
    dir, err := os.make_directory_temp("", "kvist-overload-slice-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
    state, stdout, stderr, problem := os.process_exec(
        {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
        context.allocator,
    )
    defer delete(stdout)
    defer delete(stderr)
    if !testing.expect(t, problem == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
    testing.expect_value(t, string(stdout), expected)
}

@(test)
overload_slice_arguments_preserve_odin_dispatch :: proc(t: ^testing.T) {
    // Arity supplies the expected argument types. The call still goes
    // through submit, so Odin can perform its usual overload resolution.
    for members in ([]string{"plain checked", "checked plain"}) {
        source := fmt.tprintf(overload_slice_procedures + `(def submit (overload %s))
(defn main []
  (let [xs (make [dynamic]int 2) :defer]
    (println (checked xs ok) (submit xs ok))))`, members)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.count(output, "defer delete(xs)"), 1)
        testing.expect_value(t, strings.count(output, "checked((xs)[:], ok)"), 1)
        testing.expect_value(t, strings.count(output, "submit((xs)[:], ok)"), 1)
        rows, problem, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(rows)
        defer kvist.compile_error_delete(&problem)
        if !testing.expect(t, inspected, problem.message) { continue }
        testing.expect_value(t, strings.count(rows, "\tsubmit\tgroup\tsubmit\t"), 1)
        testing.expect(t, strings.contains(rows, "\tsubmit\tresolved by Odin\n"), rows)
        testing.expect(t, !strings.contains(rows, "\tsubmit\tselected\t"), rows)
        run_overload_slice_program(t, output, "2 2\n")
    }
}

@(test)
overload_slice_arguments_follow_reordered_keywords :: proc(t: ^testing.T) {
    source :: overload_slice_procedures + `(def submit (overload plain checked))
(defn main []
  (let [xs (make [dynamic]int 2) :defer]
    (println (submit :check ok :xs xs))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "xs = (xs)[:]"), output)
    run_overload_slice_program(t, output, "2\n")
}

@(test)
overload_slice_arguments_respect_dynamic_members_and_local_callbacks :: proc(t: ^testing.T) {
    for members in ([]string{"checked dynamic-input", "dynamic-input checked"}) {
        source := fmt.tprintf(overload_slice_procedures + `(defn dynamic-input [xs: [dynamic]int check: (fn [n: int] -> bool)] -> int 17)
(def choose (overload %s))
(def submit (overload plain checked))
(defn via [submit: (fn [xs: [dynamic]int check: (fn [n: int] -> bool)] -> int) xs: [dynamic]int] -> int
  (submit xs ok))
(defn main []
  (let [xs (make [dynamic]int 2) :defer]
    (println (choose xs ok) (via dynamic-input xs))))`, members)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect(t, strings.contains(output, "choose(xs, ok)"), output)
        testing.expect(t, strings.contains(output, "return submit(xs, ok)"), output)
        run_overload_slice_program(t, output, "17 17\n")
    }
}
