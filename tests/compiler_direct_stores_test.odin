package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

direct_map_fixture :: `(package main)
(import coll "kvist:coll")
(import data "kvist:data")
(import strings "core:strings")
(defn row [] -> Data
  (let [name (data.from-string "same") result: Data {:id name}] result))
(defn put! [table: (ptr (map string string)) text: string]
  (let [alias table value text] (set! (get (deref alias) "k") value)))
(defn forward! [x: string table: (ptr (map string string))]
  (put! :text x :table table))
(defn put-row! [table: (ptr (map string string)) item: Data]
  (set! (get (deref table) "k") (data.string (get item :id))))
(defn keep [prior: string seen: bool k: string v: string] -> [next: string done: bool]
  (return v false))
(defn either [prior: string seen: bool k: string v: string] -> [next: string done: bool]
  (return (if seen k v) false))
`

@(test)
direct_map_values_follow_selected_store :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-direct-store-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    for body in ([]string{
        "(put! (addr dst) (data.string (get xs :id)))",
        "(put! :text text :table (addr dst))",
        "(forward! text (addr dst))",
        "(put-row! (addr dst) xs)",
        "(discard (coll.update-entry! keep (addr dst) \"k\" (data.string (get xs :id))))",
        "(discard (coll.update-entry! either (addr dst) \"k\" text))",
        "(discard (coll.update-entry! either (addr dst) text \"v\"))",
        "(discard (coll.update-entry! keep (addr dst) text \"v\"))",
        "(discard (coll.update-entry! (fn [a: string ok: bool k: string v: string] -> [next: string done: bool] (return v ok)) (addr dst) \"k\" text))",
        "(let [owned (strings.clone text) :defer] (put! (addr dst) owned))",
    }) {
        source := fmt.tprintf(`%s(defn rejected [] -> (map string string)
  (let [xs (row) text (data.string (get xs :id)) dst (make (map string string))]
    %s dst))`, direct_map_fixture, body)
        if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        origin := "storage released in this scope" if strings.contains(body, ":defer") else "local Data"
        part := "keys" if strings.contains(body, "(addr dst) text \"v\"") else "values"
        testing.expectf(t, !ok && strings.contains(issue.message, fmt.tprintf("returned map %s borrow text from %s", part, origin)),
                        "%s: %s", body, issue.message)
    }
}

@(test)
direct_map_values_distinguish_callback_results :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-direct-callback-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    controls :: `(defn observe [prior: string seen: bool k: string v: string] -> [next: string done: bool]
  (return prior (> (len v) 0)))
(defn copy [prior: string seen: bool k: string v: string] -> [next: string done: bool]
  (return (strings.clone v) false))
(defn safe [] -> (map string string)
  (let [xs (row) value (data.string (get xs :id)) m (make (map string string))]
    (discard (coll.update-entry! observe (addr m) "k" value))
    (discard (coll.update-entry! copy (addr m) "k" value))
    m))
(defn caller [item: Data] -> (map string string)
  (let [dst (make (map string string)) text (data.string (get item :id))]
    (discard (coll.update-entry! keep (addr dst) "k" text))
    (forward! text (addr dst))
    (put-row! (addr dst) item)
    dst))`
    testing.expect(t, os.write_entire_file_from_string(path, fmt.tprintf("%s%s", direct_map_fixture, controls)) == nil)
    output, issue, ok := kvist.compile_path(path)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    calls, err, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(calls, "values in dst borrow argument 4 (text)"), calls)
    testing.expect(t, strings.contains(calls, "values in dst borrow argument 1 (text)"), calls)
    testing.expect(t, strings.contains(calls, "values in dst borrow argument 2 (item)"), calls)
    testing.expect_value(t, strings.count(calls, "values in m borrow"), 0)
}
