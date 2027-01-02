package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
reduced_callbacks_use_the_lexical_result_signature :: proc(t: ^testing.T) {
    source :: `(package main)
(defn step [n: int x: int] -> [value: int text: string] (return n ""))
(defn run [step: (fn [acc: int item: int] -> [value: int done?: bool]) init: int items: []int] -> int
  (transduce (map (fn [n: int] -> int (+ n 1)))
    (fn [acc: int item: int] -> int
      (let [[next done] (step acc item)]
        (if done (reduced next) next)))
    init items))
(defn stop [acc: int item: int] -> [value: int done?: bool] (return (+ acc item) true))
(defn more [acc: int item: int] -> [value: int done?: bool] (return (+ acc item) false))
(defn main []
  (let [items ([]int [1 2 3])]
    (println (run stop 0 items) (run more 0 items) (run stop 7 ([]int [])))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "next, done := step(acc, item)"), 1)
    dir, err := os.make_directory_temp("", "kvist-reduced-callback-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
    state, stdout, stderr, exec_err := os.process_exec(
        {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
        context.allocator,
    )
    defer delete(stdout)
    defer delete(stderr)
    if !testing.expect(t, exec_err == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
    testing.expect_value(t, string(stdout), "2 9 7\n")
}

@(test)
reduced_callbacks_check_every_slot_before_discard :: proc(t: ^testing.T) {
    for returns in ([]string{
        "int", "[v: int seen: int done: bool]", "[v: int payload: Data]", "[v: int value: [dynamic]int]",
        "[v: int text: string]", "[v: int input: []int]", "[v: int record: View]",
    }) {
        source := fmt.tprintf(`(package main)
(defstruct View [items: []int])
(defn step [n: int x: int] -> [value: int done: bool] (return n false))
(defn run [step: (fn [n: int x: int] -> %s) xs: []int] -> int
  (transduce (take 4) (fn [n: int x: int] -> int
    (let [[value _] (step n x)] (reduced value))) 0 xs))`, returns)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "matching plain results"), "%s: %s", returns, issue.message)
    }
}

@(test)
reduced_callbacks_require_concrete_generic_storage :: proc(t: ^testing.T) {
    for decl in ([]string{"", "(defstruct A [n: int])", "(defunion A [n: int b: bool])"}) {
        source := fmt.tprintf(`(package main)
%s
(defn run [step: (fn [acc: $A item: int] -> [value: A done?: bool]) init: A items: []int] -> A
  (transduce (take 3) (fn [n: A x: int] -> A
    (let [[v done] (step n x)] (if done (reduced v) v))) init items))`, decl)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "matching plain results"), "%s: %s", decl, issue.message)
    }
    source :: `(package main)
(defn keep-first [n: $A x: int] -> [value: A done?: bool] (return n true))
(defn run [xs: []int] -> int
  (transduce (take 3) (fn [n: int x: int] -> int
    (let [[v done] (keep-first n x)] (if done (reduced v) v))) 0 xs))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok, issue.message)
}
