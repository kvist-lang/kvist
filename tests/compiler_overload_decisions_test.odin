package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Both calls still reach Odin as l__select. Their private declarations
// supply different result types, including the receiver of the second call.
@(test)
overload_decisions_follow_imported_index_and_try :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-overload-decisions-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/lib/rows.kvist", dir)
    source :: `(package main)
(import l "lib")
(defn run [ids: l.Ids] -> [n: int ok: bool]
  (let [[rows _] (l.select ids[(l.Key 1)])
        more (try (l.select rows))]
    (return more.m true)))`
    if !testing.expect(t, os.write_entire_file_from_string(main, source) == nil) { return }
    for members in ([]string{"by-id by-rows", "by-rows by-id"}) {
        lib := fmt.tprintf(`(package lib)
(defstruct Key [id: int])
(def Ids (map Key int))
(defstruct Rows [n: int])
(defstruct More [m: int])
(defn- by-id [id: int] -> [rows: Rows ok: bool] (return (Rows id) true))
(defn- by-rows [input: Rows] -> [more: More ok: bool] (return (More input.n) true))
(def select (overload %s))`, members)
        if !testing.expect(t, os.write_entire_file_from_string(path, lib) == nil) { return }
        output, issue, ok := kvist.compile_path(main)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.count(output, " := l__select("), 2)

        info, problem, inspected := kvist.lifetimes_calls_path(main)
        defer delete(info)
        defer kvist.compile_error_delete(&problem)
        if !testing.expect(t, inspected, problem.message) { continue }
        testing.expect_value(t, strings.count(info, "\tl.select\tgroup\tselect\t"), 2)
        testing.expect_value(t, strings.count(info, "\tl.select\tsignature\t"), 2)
        testing.expect(t, !strings.contains(info, "\tl.select\tselected\t"), info)
        for row in ([]string{
            "\t4\t19\tl.select\tsignature\tby-id\t",
            "rows.kvist\t6\t8\tl__select\tresults (l__Rows, bool)\n",
            "\t5\t20\tl.select\tsignature\tby-rows\t",
            "rows.kvist\t7\t8\tl__select\tresults (l__More, bool)\n",
        }) {
            testing.expectf(t, strings.contains(info, row), "%s: %s", row, info)
        }
    }
}

// The two signatures agree on the result types but borrow different
// inputs. The selector cannot own the text. Only its chosen helper
// determines whether releasing s before the last read is safe.
@(test)
overload_decisions_supply_one_ownership_contract :: proc(t: ^testing.T) {
    for sample in ([]struct{binding, member: string, slot, warnings: int}{
        {`[view ok] (read id s "x")`, "label", 2, 1},
        {`view (try (read id "x" s))`, "label", 2, 0},
        {`view (try (read key "x" s))`, "title", 3, 1},
        {`[view ok] (read key s "x")`, "title", 3, 0},
    }) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(defstruct Key [id: int])
(defn label [id: int a: string b: string] -> [text: string ok: bool] (return a true))
(defn title [key: Key a: string b: string] -> [text: string ok: bool] (return b true))
(def read (overload title label))
(defn width [id: int key: Key] -> [n: int ok: bool]
  (let [s (strings.clone "abc") %s]
    (delete s)
    (return (len view) true)))`, sample.binding)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok, "%s: %s", sample.binding, issue.message) { continue }
        testing.expectf(t, len(result.warnings) == sample.warnings, "%s: %v", sample.binding, result.warnings)
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[warning.span.start:warning.span.end], "view")
        }
        testing.expect(t, !strings.contains(result.output, "delete(view)"), result.output)

        info, problem, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(info)
        defer kvist.compile_error_delete(&problem)
        if !testing.expect(t, inspected, problem.message) { continue }
        testing.expect_value(t, strings.count(info, "\tread\tborrow\t"), 1)
        testing.expect(t, strings.contains(info, fmt.tprintf("\tread\tborrow\t%s\t", sample.member)), info)
        testing.expect(t, strings.contains(info, fmt.tprintf("\tread\tresult text borrows argument %d", sample.slot)), info)
    }
}

@(test)
overload_decisions_keep_uncertain_owners_unresolved :: proc(t: ^testing.T) {
    for sample in ([]struct{first, second, actual: string}{
        {"int", "i64", "int"},
        {"Key", "Rich", "Rich"},
        {"int", "any", "int"},
        {"Key", "$T", "Key"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Key [id: int])
(defstruct Rich [key: Key :using])
(defn left [id: %s a: string b: string] -> [s: string ok: bool] (return a true))
(defn right [id: %s a: string b: string] -> [s: string ok: bool] (return b true))
(def read (overload left right))
(defn width [x: %s a: string b: string] -> int
  (let [[view ok] (read x a b)] (len view)))`, sample.first, sample.second, sample.actual)
        info, problem, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(info)
        defer kvist.compile_error_delete(&problem)
        if !testing.expectf(t, inspected, "%v: %s", sample, problem.message) { continue }
        testing.expect(t, strings.contains(info, "\tread\tgroup\tread\t"), info)
        testing.expect_value(t, strings.count(info, "\t8\t20\tread\t"), 1)
    }
}

@(test)
overload_decisions_preserve_explicit_default_selection :: proc(t: ^testing.T) {
    source :: `(package main)
(defn value [] -> int 9)
(defn narrow [id: int extra: int :default 3] -> [n: int ok: bool] (return (+ id extra) true))
(defn wide [id: string] -> [n: int ok: bool] (return (len id) true))
(def read (overload narrow wide))
(defn width [x: int] -> [n: int ok: bool]
  (let [n (try (read x)) m (try (read (value)))] (return (+ n m) true)))`
    info, problem, inspected := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(info)
    defer kvist.compile_error_delete(&problem)
    if !testing.expect(t, inspected, problem.message) { return }
    testing.expect_value(t, strings.count(info, "\tread\tselected\tnarrow\t"), 2)
    testing.expect(t, !strings.contains(info, "\tread\tgroup\t"), info)
}

// A common tuple is enough for try, even though there is no unique
// member to name. The result labels differ, but the types agree.
@(test)
overload_decisions_separate_common_results_from_a_unique_member :: proc(t: ^testing.T) {
    for members in ([]string{"narrow wide", "wide narrow"}) {
        source := fmt.tprintf(`(package main)
(defn narrow [x: int] -> [n: int ok: bool] (return x true))
(defn wide [x: i64] -> [size: int hit: bool] (return (int x) true))
(def read (overload %s))
(defn run [id: int] -> [n: int ok: bool]
  (let [value (try (read id))] (return value true)))`, members)
        info, problem, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(info)
        defer kvist.compile_error_delete(&problem)
        if !testing.expect(t, inspected, problem.message) { continue }
        testing.expect(t, strings.contains(info, "\tread\tgroup\tread\t"), info)
        testing.expect(t, !strings.contains(info, "\tread\tsignature\t"), info)
        testing.expect(t, !strings.contains(info, "\tread\tselected\t"), info)
    }
}

@(test)
overload_decisions_apply_omitted_defaults_before_try :: proc(t: ^testing.T) {
    for members in ([]string{"by-id by-key", "by-key by-id"}) {
        source := fmt.tprintf(`(package main)
(defstruct Key [id: int])
(defn by-id [id: int extra: int :default 3] -> [n: int ok: bool] (return (+ id extra) true))
(defn by-key [key: Key] -> [n: int ok: bool] (return key.id true))
(def read (overload %s))
(defn width [id: int] -> [n: int ok: bool]
  (let [n (try (read id))] (return n true)))`, members)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect(t, strings.contains(output, "by_id(id, 3)"), output)
        info, problem, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(info)
        defer kvist.compile_error_delete(&problem)
        if !testing.expect(t, inspected, problem.message) { continue }
        testing.expect(t, strings.contains(info, "\tread\tselected\tby-id\t"), info)
        testing.expect(t, !strings.contains(info, "\tread\tgroup\t"), info)
    }
}
