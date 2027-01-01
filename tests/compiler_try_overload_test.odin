package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
try_preserves_group_dispatch_for_agreed_imported_results :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-try-group-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/lib", dir)) == nil) { return }
    source :: `(package main)
(import v "lib")
(defn fetch [id: int] -> [item: int issue: v.Read-Error]
  (let [x (try (v.lookup id))] (return x nil)))
(defn main []
  (let [[x _] (fetch 7) [y issue] (fetch 0)]
    (println x y (= issue .Missing))))`
    path := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for members in ([]string{"by-id by-name", "by-name by-id"}) {
        lib := fmt.tprintf(`(package lib)
(defenum Read-Error [Ok Missing])
(defn by-id [id: int] -> [item: int issue: Read-Error]
  (when (= id 0) (return 42 .Missing))
  (return id .Ok))
(defn by-name [name: string] -> [n: int err: Read-Error] (return (len name) .Ok))
(def lookup (overload %s))`, members)
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib/lib.kvist", dir), lib) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        testing.expect_value(t, strings.count(output, " := v__lookup(id)"), 1)
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
        state, stdout, stderr, exec_err := os.process_exec(
            {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
            context.allocator,
        )
        defer delete(stdout)
        defer delete(stderr)
        if !testing.expect(t, exec_err == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
        testing.expect_value(t, string(stdout), "7 0 true\n")
    }
}

@(test)
try_rejects_uncertain_overload_shapes_and_owners :: proc(t: ^testing.T) {
    for sample in ([]struct{first, second: string}{
        {"[n: int ok: bool]", "[n: uint ok: bool]"},
        {"[n: int ok: bool]", "[n: int err: rawptr]"},
        {"[n: int ok: bool]", "[n: int count: int ok: bool]"},
        {"[n: int ok: bool]", "bool"},
        {"[n: [dynamic]int ok: bool]", "[n: [dynamic]int ok: bool]"},
    }) {
        source := fmt.tprintf(`(package main)
(defn by-id [id: int] -> %s (return))
(defn by-name [name: string] -> %s (return))
(def lookup (overload by-id by-name))
(defn fetch [id: int] -> bool (let [x (try (lookup id))] true))`, sample.first, sample.second)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "known result signature"), issue.message)
    }
}
