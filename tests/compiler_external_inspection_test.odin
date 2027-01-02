package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// The lifetime row describes the same source call, declaration and emitted
// symbol as the ordinary dispatch row. Only its kind and detail differ.
expect_inspected_lifetime :: proc(t: ^testing.T, rows, site, kind, detail: string, group := false) {
    dispatch := "group" if group else "direct"
    marker := fmt.tprintf("\t%s\t%s\t", site, dispatch)
    start := strings.index(rows, marker)
    if !testing.expectf(t, start >= 0, "missing %s in %s", marker, rows) { return }
    end := strings.index(rows[start:], "\n")
    if !testing.expect(t, end >= 0, rows) { return }
    row := rows[start:start+end]
    fields := strings.split(row, "\t")
    defer delete(fields)
    if !testing.expect_value(t, len(fields), 11) { return }
    testing.expect_value(t, fields[10], "resolved by Odin" if group else "")
    expected := fmt.tprintf("\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n",
        site, kind, fields[5], fields[6], fields[7], fields[8], fields[9], detail)
    testing.expectf(t, strings.contains(rows, expected), "missing %s", expected)
    testing.expect_value(t, strings.count(rows, fmt.tprintf("\t%s\t%s\t", site, kind)), 1)
}

@(test)
external_inspection_preserves_calls_and_source_arguments :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    source :: external_view_fixture + `(defn relay [flag: bool input: Ticket] -> [item: Ticket ok: bool]
  (return (advance input) flag))
(defn reset-if [pool: ^Pool flag: bool] (when flag (flush pool)))
(defn check [flag: bool]
  (let [pool (Pool) right (Pool) writer (Pool)
        current (acquire (addr pool))
        [n saved] (copy-to :destination (addr right) :input current)
        old-ticket (pass current flag)
        [next ok] (relay :flag flag :input old-ticket)]
    (println n ok (inspect saved) (inspect next))
    (release-all (addr pool))
    (flush (addr right))
    (reset-if :flag flag :pool (addr writer))))`
    rows, issue, ok := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(rows, "\t19\t18\tacquire\tdirect\tacquire\t"), rows)
    testing.expect(t, strings.contains(rows, "main.kvist\t4\t7\tacquire\t\n"), rows)
    previous := -1
    for sample in ([]struct{site, kind, detail: string}{
        {"19\t18\tacquire", "view", "result borrows argument 1 (pool)"},
        {"20\t20\tcopy-to", "view", "result output borrows argument 1 (right)"},
        {"21\t21\tpass", "view", "result may borrow argument 1 (current)"},
        {"22\t20\trelay", "view", "result item may borrow argument 2 (old-ticket)"},
        {"24\t6\trelease-all", "end", "ends lifetime of argument 1 (pool)"},
        {"25\t6\tflush", "end", "ends lifetime of argument 1 (right)"},
        {"26\t6\treset-if", "end", "may end lifetime of argument 2 (writer)"},
    }) {
        expect_inspected_lifetime(t, rows, sample.site, sample.kind, sample.detail)
        position := strings.index(rows, fmt.tprintf("\t%s\t%s\t", sample.site, sample.kind))
        testing.expect(t, position > previous, sample.site)
        previous = position
    }
    testing.expect(t, !strings.contains(rows, "\tinspect\tview\t") && !strings.contains(rows, "\tinspect\tend\t"), rows)
}

@(test)
external_inspection_keeps_ambiguous_calls_on_the_group :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for agree in ([]bool{false, true}) {
        source := fmt.tprintf(external_view_fixture + `(defn narrow [a: Ticket b: Ticket n: int] -> Ticket :lifetime [:view a] a)
(defn wide [a: Ticket b: Ticket n: i64] -> Ticket :lifetime [:view %s] %s)
(def lookup (overload narrow wide))
(defn small [p: ^Pool n: int] (release-all p))
(defn large [p: ^Pool n: i64] %s)
(def reset (overload small large))
(defn check [left: Ticket right: Ticket]
  (let [pool (Pool) value (lookup left right 1)]
    (reset (addr pool) 1)
    (println value)))`, "a" if agree else "b", "a" if agree else "b", "(flush p)" if agree else "(println n)")
        rows, issue, ok := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(rows)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        for name in ([]string{"lookup", "reset"}) {
            testing.expect(t, strings.contains(rows, fmt.tprintf("\t%s\tgroup\t%s\t", name, name)), rows)
            testing.expect(t, !strings.contains(rows, fmt.tprintf("\t%s\tselected\t", name)), rows)
        }
        testing.expect_value(t, strings.count(rows, "\tlookup\tview\t"), 1 if agree else 0)
        if agree {
            expect_inspected_lifetime(t, rows, "21\t28\tlookup", "view", "result borrows argument 1 (left)", true)
        }
        expect_inspected_lifetime(t, rows, "22\t6\treset", "end",
            "ends lifetime of argument 1 (pool)" if agree else "may end lifetime of argument 1 (pool)", true)
    }
}

@(test)
external_inspection_ignores_shadowed_and_unrelated_calls :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    source :: external_view_fixture + `(defn replace [p: ^Pool] (set! p^.n 1))
(defn neutral [input: Ticket] -> Ticket (zero Ticket))
(defn local [acquire: (fn [p: ^Pool] -> Ticket) flush: (fn [p: ^Pool])]
  (let [pool (Pool) ticket (acquire (addr pool))]
    (flush (addr pool))
    (replace (addr pool))
    (println (neutral ticket))))`
    rows, issue, ok := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(rows, "\treplace\tdirect\treplace\t"), rows)
    testing.expect(t, strings.contains(rows, "\tneutral\tdirect\tneutral\t"), rows)
    testing.expect(t, !strings.contains(rows, "\t17\t29\tacquire\t") && !strings.contains(rows, "\t18\t6\tflush\t"), rows)
    testing.expect(t, !strings.contains(rows, "\treplace\tend\t") && !strings.contains(rows, "\tneutral\tview\t"), rows)
}

@(test)
external_inspection_follows_private_import_edits :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    dir, err := os.make_directory_temp("", "kvist-inspect-expiry-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil)
    path := fmt.tprintf("%s/lib/pool.kvist", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    source :: `(package main)
(import lib "./lib")
(defn check [flag: bool]
  (let [my-pool (lib.Pool)]
    (lib.relay flag (addr my-pool))))`
    for edit in ([]struct{body, detail: string}{
        {"(println flag)", ""},
        {"(when flag (close p))", "may end lifetime of argument 2 (my-pool)"},
        {"(close p)", "ends lifetime of argument 2 (my-pool)"},
        {"(println flag)", ""},
    }) {
        lib := fmt.tprintf(`(package lib)
(defstruct Pool [n: int])
(defn- close [p: ^Pool] :lifetime [:end p] (set! p^.n 0))
(defn- hidden [p: ^Pool flag: bool] %s)
(defn relay [flag: bool p: ^Pool] (hidden p flag))`, edit.body)
        if !testing.expect(t, os.write_entire_file_from_string(path, lib) == nil) { return }
        rows, issue, ok := kvist.lifetimes_calls_source(main, source)
        defer delete(rows)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect(t, strings.contains(rows, "\t5\t6\tlib.relay\tdirect\trelay\t"), rows)
        testing.expect(t, strings.contains(rows, "pool.kvist\t5\t7\tlib__relay\t\n"), rows)
        if edit.detail == "" {
            testing.expect(t, !strings.contains(rows, "\tend\t"), rows)
        } else {
            expect_inspected_lifetime(t, rows, "5\t6\tlib.relay", "end", edit.detail)
        }
    }
}

@(test)
external_inspection_reports_each_possible_source :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    source :: external_view_fixture + `(defn choose [flag: bool a: Ticket b: Ticket] -> Ticket (if flag a b))
(defn check [flag: bool left: Ticket right: Ticket]
  (println (choose flag :b right :a left))
  (println (choose flag left (advance right))))`
    rows, issue, ok := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(rows, "\tchoose\tview\t"), 4)
    for detail in ([]string{"2 (right)", "3 (left)", "2 (left)", "3"}) {
        testing.expect(t, strings.contains(rows, fmt.tprintf("\tchoose\tresult may borrow argument %s\n", detail)), rows)
    }
}
