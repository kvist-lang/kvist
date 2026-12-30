package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// The omitted initial value gets its type from the static callback.
// With an explicit seed the same member takes responsibility for rows.
@(test)
overload_defaults_select_before_emitting_and_tracking_arguments :: proc(t: ^testing.T) {
    counters :: `(package counters)
(defn- fresh [$step: (fn [x: ^$A] -> bool) $drop: (fn [x: ^A]) initial: A :default (zero A)] -> A
  (let [a initial] (when (not (step (addr a))) (drop (addr a))) a))
(defn- size [x: string y: string] -> int (+ (len x) (len y)))
(def start (overload fresh size))`
    source :: `(package main)
(import ops "./counters")
(defstruct Log [n: int rows: [dynamic]int])
(defn visit [x: ^Log] -> bool (set! x^.n (+ x^.n 7)) true)
(defn reject [x: ^Log] -> bool false)
(defn release [x: ^Log] (delete x^.rows) (set! x^ (Log)))
(defn- plus [x: int y: int :default 1] -> int (+ x y))
(defn- count-chars [x: string] -> int (len x))
(def measure (overload plus count-chars))
(defn main []
  (println (measure 3) (measure "ab") (measure 4 5))
  (let [seed (Log 5 (make [dynamic]int 2))
        empty (ops.start reject release seed)]
    (println (ops.start visit release).n empty.n (ops.start "a" "bc"))))`
    dir, err := os.make_directory_temp("", "kvist-overload-defaults-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/counters", dir)) == nil) { return }
    path := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil &&
        os.write_entire_file_from_string(fmt.tprintf("%s/counters/ops.kvist", dir), counters) == nil) { return }
    output, issue, ok := kvist.compile_path(path)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "plus(3, 1)"), output)
    testing.expect(t, strings.contains(output, "ops__fresh(visit, release, Log{})"), output)
    if !testing.expect(t, !strings.contains(output, "delete(seed.rows)"), output) { return }
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
    state, stdout, stderr, exec_err := os.process_exec(
        {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
        context.allocator,
    )
    defer delete(stdout)
    defer delete(stderr)
    if !testing.expect(t, exec_err == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
    testing.expect_value(t, string(stdout), "4 2 9\n7 0 3\n")
}

@(test)
overload_defaults_require_an_unambiguous_visible_member :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn plus [x: int y: int :default 1] -> int (+ x y))
(defn times [x: int y: string :default "a"] -> int (* x (len y)))
(defn count-chars [x: string] -> int (len x))
`
    for example in ([]struct{body, message: string}{
        {`(def measure (overload plus times))
(defn main [] (println (measure 3)))`, "ambiguous defaults for overload measure"},
        {`(def measure (overload plus count-chars))
(defn main [] (let [plus 2] (println (measure 3))))`, "plus is shadowed"},
    }) {
        input := strings.concatenate({prefix, example.body})
        defer delete(input)
        output, issue, ok := kvist.compile_source(input)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, example.message), issue.message)
    }
}
