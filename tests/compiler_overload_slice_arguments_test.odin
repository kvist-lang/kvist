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

@(test)
overload_slice_arguments_keep_only_fresh_arrays_alive :: proc(t: ^testing.T) {
    source :: `(package main)
(def Tx (dynamic int))
(defn take-one [xs: []int] -> int xs[0])
(defn read-at [xs: []int n: int] -> int xs[n])
(def read-first (overload take-one read-at))
(defn demo [original: Tx]
  (let [x (read-first (let [a 1] (Tx [a a])))
        y (read-first (let [alias original] alias))
        z (read-first (make [dynamic]int 3))
        k (read-first (do (println "do") (Tx [4 5])) 1)]
    (println x y z k)))
(defn main [] (let [arr (Tx [7]) :defer] (demo arr)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "defer delete(kvist_thread_"), 3)
    testing.expect_value(t, strings.count(output, "delete("), 4)
    run_overload_slice_program(t, output, "do\n1 7 0 5\n")
}

@(test)
temporary_slice_arguments_require_a_reader :: proc(t: ^testing.T) {
    for head in ([]string{"keep", "consume"}) {
        for body in ([]string{"xs[:]", "(do (delete xs) ([]int []))"}) {
            for array in ([]string{"(make [dynamic]int 1)", "(Tx [1])", "(let [a 1] (Tx [a]))", "(fresh)"}) {
                source := fmt.tprintf(`(package main)
(def Tx (dynamic int))
(defn fresh [] -> Tx (Tx [1]))
(defn extra [xs: []int n: int] -> int xs[n])
(defn keep [xs: []int] -> []int %s)
(def consume (overload keep extra))
(defn escape [] -> []int (%s %s))`, body, head, array)
                output, issue, ok := kvist.compile_source(source)
                defer delete(output)
                defer kvist.compile_error_delete(&issue)
                // An owned function result can be rejected before temporary emission.
                rejected := strings.contains(issue.message, "Bind the array") ||
                            (array == "(fresh)" && strings.contains(issue.message, "fresh returns an owned result"))
                testing.expectf(t, !ok && rejected,
                                "%s %s %s: %s\n%s", head, array, body, issue.message, output)
            }
        }
    }
}
