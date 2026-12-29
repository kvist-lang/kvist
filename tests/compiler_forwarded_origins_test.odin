package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
named_result_paths_preserve_alternatives_and_shadowing :: proc(t: ^testing.T) {
    // Compile only. Several cases intentionally use a view after deletion.
    for sample in ([]struct{branch, owners: string}{
        {"(return (text.clone \"B\") b true)", "ab"},
        {"(return (text.clone \"B\") a true)", "a"},
        {"(let [a b] (parts :b a :a c))", "ab"},
        {"(let [other a] (parts c other))", "a"},
        {"(let [[a v ok] (parts a b)] (return a v ok))", "ab"},
        {"(parts :b c[:(count b)] :a a)", "ac"},
    }) {
        for owner in ([]string{"a", "b", "c"}) {
            source := fmt.tprintf(`(package main)
(import text "core:strings")
(defn parts [a: []int b: []int] -> [label: string view: []int ok: bool]
  (return (text.clone "A") b[1:] true))
(defn choose [a: []int b: []int c: []int flag: bool] -> [copy: string window: []int ok: bool]
  (when flag (return (parts :a b :b a)))
  %s)
(defn run [flag: bool] -> [n: int ok: bool]
  (let [parts 3
        a ([dynamic]int [2 3]) b ([dynamic]int [4 5]) c ([dynamic]int [6 7])
        [s view] (try (choose :b b[:] :flag flag :c c[:] :a a[:]))]
    (delete %s)
    (return (+ parts (count s) view[0]) true)))`, sample.branch, owner)
            result, issue, compiled := kvist.compile_source_with_map(source)
            defer kvist.compile_error_delete(&issue)
            if !testing.expect(t, compiled, issue.message) { continue }
            defer delete(result.output)
            defer kvist.source_map_slice_delete(result.source_map)
            defer kvist.compile_warning_slice_delete(result.warnings)
            testing.expect_value(t, strings.count(result.output, "delete(s)"), 1)
            testing.expect_value(t, strings.count(result.output, "delete(view)"), 0)
            expected := 1 if strings.contains(sample.owners, owner) else 0
            testing.expectf(t, len(result.warnings) == expected, "%s after deleting %s: %v", sample.branch, owner, result.warnings)
            for warning in result.warnings {
                testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
                testing.expect_value(t, warning.span.start, strings.index(source, "view[0]"))
            }
        }
    }
}

@(test)
named_result_reports_keep_cleanup_and_origin_separate :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-possible-origin-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    source :: `(package main)
(import text "core:strings")
(defn parts [a: []int b: []int flag: bool] -> [label: string view: []int ok: bool]
  (return (text.clone "prefix") b[1:] flag))
(defn route [x: []int y: []int branch: bool] -> [copy: string window: []int ok: bool]
  (if branch (parts :b x :a y :flag branch)
             (return (text.clone "other") y branch)))
(defn demo [pass?: bool xs: []int ys: []int] -> [n: int good: bool]
  (let [[s v] (try (route :branch pass? :y ys[:] :x xs[:]))]
    (return (+ (count s) v[0]) true)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    rows, issue, ok := kvist.editor_symbols_source(path, source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if testing.expect(t, ok, issue.message) {
        testing.expect(t, strings.contains(rows, "proc\tparts\t3\t7\tresult-owned=0;result-borrowed=1:1\t"), rows)
        testing.expect(t, strings.contains(rows, "proc\troute\t5\t7\tresult-owned=0;result-may-borrow=1:0;result-may-borrow=1:1\t"), rows)
    }
    calls, err, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect_value(t, strings.count(calls, "result window may borrow argument"), 2)
    for detail in ([]string{"result window may borrow argument 2 (ys)", "result window may borrow argument 3 (xs)", "result copy requires delete"}) {
        testing.expect(t, strings.contains(calls, detail), calls)
    }
    lifetimes, failure, explained := kvist.lifetimes_path(path)
    defer delete(lifetimes)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, explained, failure.message) { return }
    for detail in ([]string{"result copy: owned, requires delete", "result window: may borrow x", "result window: may borrow y"}) {
        testing.expect(t, strings.contains(lifetimes, detail), lifetimes)
    }
}

@(test)
named_result_mixed_ownership_never_guesses_a_destructor :: proc(t: ^testing.T) {
    for choice in ([]string{"(if flag a (make []int 2))", "(if flag (make []int 2) a)"}) {
        header := fmt.tprintf(`(package main)
(defn read [a: []int flag: bool] -> [window: []int ok: bool]
  (return %s flag))
(defn relay [x: []int flag: bool] -> [items: []int ok: bool] (read :flag flag :a x))
`, choice)
        symbols, err, ok := kvist.symbols_source(header)
        defer delete(symbols)
        defer kvist.compile_error_delete(&err)
        if testing.expect(t, ok, err.message) {
            testing.expect_value(t, strings.count(symbols, "result-uncertain=0;result-may-borrow=0:0"), 2)
        }
        source := fmt.tprintf(`%s(defn fail [a: []int flag: bool] -> [n: int ok: bool]
  (let [s (try (relay a flag))] (return (count s) true)))`, header)
        output, issue, compiled := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !compiled && strings.contains(issue.message, "try cannot prove cleanup for result 1"), issue.message)
    }
}

@(test)
forwarded_result_origin_invalidates_an_unchanged_caller :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-route-cache-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(lib) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(defn pick [x: []int y: []int flag: bool] -> [name: string data: []int good: bool]
  (if flag (lib.parts :b y :a x) (lib.parts :a x :b y)))
(defn inspect [flag: bool]
  (let [xs ([dynamic]int [1]) ys ([dynamic]int [2])
        [label view _] (pick :y ys[:] :x xs[:] :flag flag)]
    (delete ys)
    (println view[0] label)
    (delete xs)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for key, i in ([]string{"b", "b", "a", "a", "b"}) {
        code := fmt.tprintf(`(package lib)
(import strings "core:strings")
(defn- leaf [p: []int q: []int] -> [label: string view: []int ok: bool]
  (return (strings.clone "label") p[:] true))
(defn parts [a: []int b: []int] -> [s: string data: []int good: bool]
  (let [[text chunk ok] (leaf :q b :p %s)] (return text chunk ok)))`, key)
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&failure)
        if !testing.expect(t, ok, failure.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 || i == 3 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expectf(t, len(graph.root.warnings) == (1 if key == "b" else 0), "step %d: %v", i, graph.root.warnings)
        calls, err, valid := kvist.lifetimes_calls_path(path)
        defer delete(calls)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, valid, err.message) { return }
        expected := "1 (ys)" if key == "b" else "2 (xs)"
        testing.expect(t, strings.contains(calls, fmt.tprintf("result data borrows argument %s", expected)), calls)
        testing.expect_value(t, strings.count(calls, "result name requires delete"), 1)
    }
}
