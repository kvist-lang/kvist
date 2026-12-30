package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
projected_count_keys_require_live_text :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-count-keys-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    prefix :: `(package main)
(import arr "kvist:arr")
(import data "kvist:data")
(import coll "kvist:coll")
(defn names [] -> Data
  (let [name (data.from-string "same") result: Data [name name]] result))
(defn items [] -> [dynamic]Data
  (let [xs (make [dynamic]Data)]
    (append (addr xs) (data.from-string "x")) xs))
(defn label [entry: Data] -> string (data.string entry))
(defn tally [rows: Data] -> (map string int) (coll.count-by label rows))
`
    // Compile only. The caller must never receive a table backed by a
    // released temporary, including through a renamed or forwarded input.
    for body in ([]string{
        "(coll.count-by data.string (names))",
        "(coll.count-by (fn [x: Data] -> string (data.string x)) (names))",
        "(return (tally (names)))",
        "(let [xs (names)] (tally xs))",
        "(let [counts (tally (names))] counts)",
        "(let [xs (names) counts (coll.count-by data.string xs)] (return counts))",
        "(let [xs (items)] (arr.count-by data.string xs))",
        "(let [xs (items)] (coll.count-by label xs))",
    }) {
        source := fmt.tprintf("%s(defn rejected [] -> (map string int) %s)", prefix, body)
        if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "returned map keys borrow text"),
                        "%s: %s", body, issue.message)
    }
    controls :: `(defn relay [input: Data] -> (map string int) (tally input))
(defn borrowed [rows: []Data] -> (map string int) (arr.count-by data.string rows))
(defn alias [input: Data] -> (map string int)
  (let [rows input counts (tally rows)] counts))
(defn fixed [x: Data] -> string "fixed")
(defn independent [] -> (map string int) (coll.count-by fixed (names)))
(defn numbers [] -> (map int int) (coll.count-by (fn [x: Data] -> int (count x)) (names)))
(defn local [] -> int (let [rows (names) counts (tally rows) :defer] (len counts)))`
    testing.expect(t, os.write_entire_file_from_string(path, fmt.tprintf("%s%s", prefix, controls)) == nil)
    output, issue, ok := kvist.compile_path(path)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    calls, err, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(calls, "result keys borrow argument 1 (input)"), calls)
    testing.expect(t, strings.contains(calls, "result keys borrow argument 2 (rows)"), calls)
    testing.expect_value(t, strings.count(calls, "result keys borrow"), 5)
}
