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
(defn by-wide-id [id: i64] -> %s (return))
(def lookup (overload by-id by-wide-id))
(defn fetch [] -> bool (let [x (try (lookup 1))] true))`, sample.first, sample.second)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "known result signature"), issue.message)
    }
}

@(test)
overload_argument_shapes_preserve_captures_and_try :: proc(t: ^testing.T) {
    for members in ([]string{"pair-int pair-text", "pair-text pair-int"}) {
        source := fmt.tprintf(`(package main)
(defn read-first [xs: []int] -> int xs[0])
(defn pair-int [x: int] -> [v: int ok: bool] (return x true))
(defn pair-text [x: string] -> [v: string ok: bool] (return x true))
(def pair (overload %s))
(defn probe [id: int] -> [v: int ok: bool]
  (let [selected (try (pair id))] (return selected true)))
(defn main []
  (let [[n _] (pair 41)
        value (read-first (let [x (+ n 1)] ([dynamic]int [x])))]
    (println value)))`, members)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect_value(t, strings.count(output, " := pair(41)"), 1)
        testing.expect_value(t, strings.count(output, " := pair(id)"), 1)
        testing.expect(t, strings.contains(output, "proc(n: int) -> [dynamic]int"), output)
    }
}

@(test)
overload_scalar_and_record_preserve_imported_collection_results :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-overload-record-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/lib", dir)) == nil) { return }
    source :: `(package main)
(import l "lib")
(defn size [id: int] -> [n: int ok: bool]
  (let [members (try (l.select id))]
    (return (count members) true)))
(defn main []
  (let [[members ok] (l.select 3)
        values (into (make [dynamic]int) members) :defer
        [n valid] (size 4)
        [ids _] (l.preview (l.Local 1))
        [rows _] (l.select ids[(l.Local 1)])
        [more _] (l.select rows)]
    (defer (delete ids))
    (println ok (count members) (len values) valid n (count more))))`
    path := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for members in ([]string{"by-id by-rows", "by-rows by-id"}) {
        lib := fmt.tprintf(`(package lib)
(import "kvist:coll" :as coll)
(import "kvist:protocols" :refer [extend-type])
(defstruct Local [id: int])
(def Assigned (map Local int))
(defn preview [key: Local] -> [ids: Assigned ok: bool]
  (let [ids (make Assigned)]
    (set! ids[key] 5)
    (return ids true)))
(defstruct Rows [n: int])
(defstruct More [m: int])
(defn- more-size [xs: More] -> int xs.m)
(extend-type More coll.Counted (count more-size))
(defn- size [xs: Rows] -> int xs.n)
(defn- visit [step: (fn [acc: $A item: int] -> [value: A done?: bool]) init: A xs: Rows] -> A
  (let [acc init left xs.n]
    (while (> left 0)
      (let [[result done?] (step acc left)]
        (when done? (return result))
        (set! acc result)
        (dec! left)))
    acc))
(extend-type Rows coll.Counted (count size))
(extend-type Rows coll.Reducible (reduce-step visit))
(defn by-id [x: int] -> [rows: Rows ok: bool] (return (Rows x) true))
(defn by-rows [x: Rows] -> [rows: More ok: bool] (return (More x.n) true))
(def select (overload %s))`, members)
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib/lib.kvist", dir), lib) == nil) { return }
        output, issue, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        testing.expect_value(t, strings.count(output, " := l__select("), 4)
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
        state, stdout, stderr, exec_err := os.process_exec(
            {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
            context.allocator,
        )
        defer delete(stdout)
        defer delete(stderr)
        if !testing.expect(t, exec_err == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
        testing.expect_value(t, string(stdout), "true 3 3 true 4 5\n")
    }
}
