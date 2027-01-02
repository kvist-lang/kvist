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

@(test)
try_unique_overload_checks_nested_record_text_on_all_exits :: proc(t: ^testing.T) {
    for sample in ([]struct{value: string, safe: bool}{
        {`"static"`, true},
        {`(strings.clone "partial")`, false},
        {`input`, false},
    }) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(def Handle (distinct rawptr))
(defenum Read-Error [Ok Missing])
(defstruct Row [db: Handle id: int])
(defstruct Key [tag: Read-Error text: string])
(defstruct View [db: Handle key: Key])
(defn by-id [db: Handle id: int] -> [row: Row status: Read-Error] (return (Row db id) .Ok))
(defn by-name [db: Handle name: string] -> [row: Row status: Read-Error] (return (Row) .Missing))
(def lookup (overload by-name by-id))
(defn key [s: string] -> Key (Key .Ok s))
(defn by-row [x: Row input: string] -> [v: View status: Read-Error]
  (when (= x.id 0) (return (View x.db (key %s)) .Missing))
  (let [checked (try (by-id x.db x.id))]
    (return (View checked.db (key "")) .Ok)))
(defn by-view [x: View input: string] -> [n: int status: Read-Error] (return 0 .Ok))
(def select (overload by-row by-view))
(defn fetch [db: Handle id: int] -> [n: int issue: Read-Error]
  (let [item (try (lookup db id)) result (try (select item "input"))]
    (return (len result.key.text) .Ok)))`, sample.value)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == sample.safe, "%s %s", sample.value, issue.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(code, " := lookup(db, id)"), 1)
            testing.expect_value(t, strings.count(code, " := select(item,"), 1)
        } else {
            testing.expect(t, strings.contains(issue.message, "known result signature"), issue.message)
        }
    }
}

@(test)
try_unique_overload_rejects_nested_buffers_and_ambiguous_handles :: proc(t: ^testing.T) {
    for sample in ([]struct{ty, other: string}{
        {"[dynamic]int", "string"},
        {"Handle", "i64"},
    }) {
        source := fmt.tprintf(`(package main)
(def Handle (distinct rawptr))
(defstruct Leaf [value: %s])
(defstruct Outer [leaf: Leaf])
(defn small [id: int] -> [value: Outer ok: bool] (return (Outer) true))
(defn other [id: %s] -> [value: Outer ok: bool] (return (Outer) true))
(def lookup (overload small other))
(defn run [] -> bool (let [x (try (lookup 1))] true))`, sample.ty, sample.other)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "known result signature"), issue.message)
    }
}

@(test)
try_unique_overload_uses_selected_member_cleanup_and_borrow_checks :: proc(t: ^testing.T) {
    for sample in ([]struct{body, arg, diagnostic: string}{
        {`(return ([dynamic]int [7]) false)`, `(pick 1 xs)`, ""},
        {`(when (= id 0) (return input true)) (return ([dynamic]int [7]) false)`, `(pick 1 xs)`, "try cannot prove cleanup"},
        {`(return ([dynamic]int [7]) false)`, `(pick "key" (strings.clone "temporary"))`, "owned reader argument"},
    }) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(defn by-id [id: int input: [dynamic]int] -> [items: [dynamic]int ok: bool] %s)
(defn by-name [name: string input: string] -> [text: string ok: bool] (return input true))
(def pick (overload by-name by-id))
(defn run [xs: [dynamic]int] -> [n: int ok: bool]
  (let [selected (try %s)]
    (return (len selected) true)))`, sample.body, sample.arg)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if sample.diagnostic != "" {
            testing.expectf(t, !ok && strings.contains(issue.message, sample.diagnostic), "%s %s", sample.arg, issue.message)
        } else if testing.expect(t, ok, issue.message) {
            testing.expect_value(t, strings.count(code, "delete(selected)"), 1)
        }
    }
}

@(test)
try_unique_overload_rechecks_later_producers_after_lowering :: proc(t: ^testing.T) {
    // The caller sees a later declaration before its inner try has an
    // explicit failure return. That exit can transfer a partial record.
    code, issue, ok := kvist.compile_source(`(package main)
(import strings "core:strings")
(defstruct Row [val: string])
(defn extra [id: string] -> [row: Row ok: bool] (return (Row) false))
(def pick (overload by-id extra))
(defn run [id: int] -> [n: int good: bool]
  (let [x (try (pick id))] (return (len x.val) true)))
(defn check [id: int] -> [n: int ok: bool] (return id false))
(defn by-id [id: int] -> [row: Row ok: bool]
  (set! row (Row (strings.clone "partial")))
  (let [n (try (check id))]
    (return (Row) true)))`)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "try cannot prove cleanup"), issue.message)
}

@(test)
try_overload_forwards_only_proven_unchanged_record_arguments :: proc(t: ^testing.T) {
    for sample in ([]struct{body, forward: string, safe: bool}{
        {`a (try (walk item 1)) b (try (walk a 1))`, `(return (Outer x) true)`, true},
        {`a (try (walk item 1)) n 2 b (try (walk :n n :x a))`, `(return (Outer x) true)`, true},
        {`b (try (walk unknown 1))`, `(return (Outer x) true)`, false},
        {`a (try (walk item 1)) b (try (walk unknown 1))`, `(return (Outer x) true)`, false},
        {`a (try (walk item 1)) ptr (addr a) b (try (walk a 1))`, `(return (Outer x) true)`, false},
        {`a (try (walk item 1)) a unknown b (try (walk a 1))`, `(return (Outer x) true)`, false},
        {`a (try (walk item 1)) b (try (walk a 1))`, `(set! x.text (strings.clone "new")) (return (Outer x) true)`, false},
        {`a (try (walk item 1)) b (try (walk a 1))`, `(when (= n 0) (return (Outer (View (strings.clone "bad"))) false)) (return (Outer x) true)`, false},
    }) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(defstruct Item [id: int])
(defstruct View [text: string])
(defstruct Outer [source: View])
(defn start [x: Item n: int] -> [v: View ok: bool] (return (View "static") true))
(defn follow [x: View n: int] -> [rows: Outer ok: bool] %s)
(def walk (overload start follow))
(defn run [item: Item unknown: View] -> [n: int good: bool]
  (let [%s]
    (return (len b.source.text) true)))`, sample.forward, sample.body)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if sample.safe {
            if testing.expectf(t, ok, "%s %s", sample.body, issue.message) {
                testing.expect_value(t, strings.count(code, " := walk("), 2)
            }
        } else {
            testing.expectf(t, !ok && strings.contains(issue.message, "known result signature"), "%s %s %s", sample.body, sample.forward, issue.message)
        }
    }
}
