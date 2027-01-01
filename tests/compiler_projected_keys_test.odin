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

@(test)
projected_stores_follow_the_key_result_and_destination :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-stored-keys-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    prefix :: `(package main)
(import coll "kvist:coll")
(import data "kvist:data")
(defn rows [] -> Data
  (let [name (data.from-string "same") result: Data [{:id name}]] result))
(defn label [row: Data] -> string (let [child (get row :id)] (data.string child)))
(defn project [row: Data] -> [id: string flag: bool]
  (when (not (data.string? (get row :id))) (return "" false))
  (return (label row) true))
(defn accept [prior: bool seen?: bool id: string flag: bool] -> [next: bool stop?: bool]
  (return (or prior flag) false))
(defn fill [xs: Data dst: (ptr (map string bool))] -> bool
  (coll.by-key! project accept dst xs))
(defn index [input: Data] -> (map string bool)
  (let [active (make (map string bool))]
    (discard (fill input (addr active))) active))
(defn relay [input: Data] -> (map string bool) (return (index input)))
;; An unrelated consumer uses the second slot. Both results specialize
;; to string, so type equality after specialization cannot select one.
(defn both [row: Data] -> [id: string text: string] (return "fixed" (label row)))
(defn mark!
  [dest: (ptr (map Code bool)) $parse: (fn [sample: Item] -> [description: $Description code: $Code])
   source: (coll.Reducible $R $Item)] -> int
  (coll.reduce-step
    (fn [n: int sample: Item] -> [total: int stop?: bool]
      (let [[_ code] (parse sample)]
        (set! (get (deref dest) code) true)
        (return (+ n 1) false)))
    0 source))
`
    for body in ([]string{
        "(let [xs (rows) m (make (map string bool))] (discard (coll.by-key! project accept (addr m) xs)) m)",
        "(let [m (make (map string bool))] (discard (fill (rows) (addr m))) (return m))",
        "(let [xs (rows) m (make (map string bool)) stopped? (fill :dst (addr m) :xs xs)] m)",
        "(relay (rows))",
        "(let [xs (rows) m (make (map string bool))] (discard (mark! (addr m) both xs)) m)",
        "(let [xs (rows) output (index xs)] output)",
        "(let [xs (rows) counts (make (map string int))] (coll.count-into! label (addr counts) xs) counts)",
    }) {
        ty := "int" if strings.contains(body, "count-into!") else "bool"
        source := fmt.tprintf("%s(defn rejected [] -> (map string %s) %s)", prefix, ty, body)
        if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "returned map keys borrow text"),
                        "%s: %s", body, issue.message)
    }
    controls :: `(defn swapped [row: Data] -> [text: string id: string] (return (label row) "fixed"))
(defn stable [] -> (map string bool)
  (let [xs (rows) codes (make (map string bool))]
    (discard (mark! (addr codes) swapped xs)) codes))
(defn seen [prior: bool found?: bool k: string text: string] -> [value: bool stop?: bool]
  (return (> (len text) 0) false))
(defn fixed [] -> (map string bool)
  (let [xs (rows) dst (make (map string bool))]
    (discard (coll.by-key! both seen (addr dst) xs)) dst))
(defn borrowed [input: Data] -> (map string bool)
  (let [xs input dst (make (map string bool))]
    (discard (fill :dst (addr dst) :xs xs)) dst))
(defn local [] -> (map string bool)
  (let [xs (rows) dst (make (map string bool)) :defer other (make (map string bool))]
    (discard (fill xs (addr dst))) other))`
    testing.expect(t, os.write_entire_file_from_string(path, fmt.tprintf("%s%s", prefix, controls)) == nil)
    output, issue, ok := kvist.compile_path(path)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    calls, err, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(calls, "keys in dst borrow argument 2 (xs)"), calls)
    testing.expect(t, strings.contains(calls, "result keys borrow argument 1 (input)"), calls)
    testing.expect(t, strings.contains(calls, "keys in dst borrow argument 4 (xs)"), calls)
    testing.expect_value(t, strings.count(calls, "keys in dst borrow"), 3)
}

@(test)
projected_values_follow_updates_across_callbacks :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-stored-values-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    prefix :: `(package main)
(import coll "kvist:coll")
(import data "kvist:data")
(import strings "core:strings")
(defn rows [] -> Data
  (let [name (data.from-string "same") result: Data [{:id name}]] result))
(defn pick [row: Data] -> [key: string id: string]
  (return "bucket" (data.string (get row :id))))
(defn latest [prior: string seen: bool key: string id: string] -> [next: string stop: bool]
  (return id false))
(defn first-hit [prior: string seen: bool key: string id: string] -> [next: string stop: bool]
  (when seen (return prior true))
  (return id false))
(defn fill [xs: Data dst: (ptr (map string string))] -> bool
  (coll.by-key! pick latest dst xs))
(defn index [input: Data] -> (map string string)
  (let [dst (make (map string string))]
    (discard (fill input (addr dst))) dst))
(defn forward [rows: Data] -> (map string string) (index rows))
;; Project into the first slot and write it directly without a second callback.
(defn save!
  [$read: (fn [x: Item] -> [value: $V code: $K])
   out: (ptr (map K V)) values: (coll.Reducible $Source $Item)] -> int
  (coll.reduce-step
    (fn [n: int row: Item] -> [total: int stop: bool]
      (let [[v k] (read row)]
        (set! (get (deref out) k) v)
        (return (+ n 1) false)))
    0 values))
(defn reverse-pair [row: Data] -> [id: string code: string]
  (return (data.string (get row :id)) "fixed"))
`
    for body in ([]string{
        "(let [xs (rows) m (make (map string string))] (discard (coll.by-key! pick latest (addr m) xs)) m)",
        "(let [xs (rows) m (make (map string string))] (discard (coll.by-key! pick first-hit (addr m) xs)) (return m))",
        "(let [xs (rows) m (make (map string string))] (discard (save! reverse-pair (addr m) xs)) m)",
        "(let [m (make (map string string))] (discard (fill (rows) (addr m))) (return m))",
        "(let [xs (rows) m (make (map string string)) stopped (fill :dst (addr m) :xs xs)] m)",
        "(forward (rows))",
        `(let [xs (rows) m (make (map string string))] (set! (get m "item") (data.string (get (get xs 0) :id))) m)`,
        `(let [xs (rows) id (data.string (get (get xs 0) :id)) m (make (map string string))] (set! m["item"] id) m)`,
        "(let [xs (rows) m (index xs)] m)",
    }) {
        source := fmt.tprintf("%s(defn rejected [] -> (map string string) %s)", prefix, body)
        if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "returned map values borrow text from local Data"),
                        "%s: %s", body, issue.message)
    }
    for write in ([]string{
        "(discard (coll.by-key! pick latest out xs))",
        `(set! (get (deref out) "item") (data.string (get (get xs 0) :id)))`,
        `(set! (get out^ "item") (data.string (get (get xs 0) :id)))`,
    }) {
        source := fmt.tprintf("%s(defn bad [out: (ptr (map string string))] (let [xs (rows)] %s))", prefix, write)
        if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "caller-owned map values borrow text from local Data"),
                        "%s: %s", write, issue.message)
    }
    controls :: `(defn observe [prior: string seen: bool key: string id: string] -> [next: string stop: bool]
  (return (if (= id "") "missing" key) (= id "last")))
(defn copy [prior: string seen: bool key: string id: string] -> [next: string stop: bool]
  (when seen (delete prior))
  (return (strings.clone id) false))
(defn safe [] -> (map string string)
  (let [xs (rows) m (make (map string string))]
    (discard (coll.by-key! pick observe (addr m) xs)) m))
(defn owned [] -> (map string string)
  (let [xs (rows) m (make (map string string))]
    (discard (coll.by-key! pick copy (addr m) xs)) m))
(defn borrowed [input: Data] -> (map string string)
  (let [xs input dst (make (map string string))]
    (discard (fill :dst (addr dst) :xs xs)) dst))
(defn local [] -> int
  (let [xs (rows) dst (make (map string string)) :defer]
    (discard (fill xs (addr dst))) (len dst)))`
    testing.expect(t, os.write_entire_file_from_string(path, fmt.tprintf("%s%s", prefix, controls)) == nil)
    output, issue, ok := kvist.compile_path(path)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    calls, err, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(calls, "values in dst borrow argument 2 (xs)"), calls)
    testing.expect(t, strings.contains(calls, "result values borrow argument 1 (rows)"), calls)
    testing.expect_value(t, strings.count(calls, "values in m borrow"), 0)
    testing.expect_value(t, strings.count(calls, "keys in dst borrow"), 0)
}
