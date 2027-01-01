package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// The record changes result and parameter names, and argument positions, on
// the way to read. Only the final projection needs a string ownership proof.
PROJECTION_CALLS :: `(package %s)
(import strings "core:strings")
(defstruct Row [text: string])
(defn pick [present: bool item: Row] -> [value: Row ok: bool]
  %s)
(defn relay [r: Row hit: bool] -> [selected: Row found: bool]
  (return (pick hit r)))
(defn read [found: bool source: Row] -> [text: string ok: bool]
  (let [[row ok] (relay source found)] (return row.text ok)))
`

@(test)
projection_calls_follow_forwarded_record_fields :: proc(t: ^testing.T) {
    for body in ([]string{
        "(if present (return item true) (return (Row) false))",
        "(if (not present) (return (Row) false) (return item true))",
    }) {
        source := fmt.tprintf(PROJECTION_CALLS + `
(defn consume [source: Row present: bool] -> [n: int ok: bool]
  (let [s (try (read present source))] (return (len s) true)))`, "main", body)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", body, issue.message) { continue }
        testing.expect(t, !strings.contains(output, "delete(s)"), output)
        rows, err, inspected := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(rows)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, inspected, err.message) { continue }
        testing.expect(t, strings.contains(rows, "\tread\tborrow\tread\t"), rows)
        testing.expect(t, strings.contains(rows, "\tread\tresult text may borrow argument 2 (source) field text"), rows)
    }
}

@(test)
projection_calls_recheck_imported_record_fields :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-projection-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/lib/rows.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(defn consume [source: lib.Row present: bool] -> [n: int ok: bool]
  (let [s (try (lib.read present source))] (return (len s) true)))`
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    for cloned, i in ([]bool{false, false, true, false}) {
        fallback := "(Row (strings.clone item.text))" if cloned else "(Row)"
        body := fmt.tprintf("(if present (return item true) (return %s false))", fallback)
        lib := fmt.tprintf(PROJECTION_CALLS, "lib", body)
        testing.expect(t, os.write_entire_file_from_string(path, lib) == nil)
        inputs := [?]kvist.Import_Fingerprint{{path, 2 if cloned else 1}}
        for root in ([]string{cache, ""}) {
            graph, issue, ok := kvist.compile_path_with_package_artifacts(
                main, nil, root, imports_key = "graph", import_inputs = inputs[:],
            )
            defer kvist.compile_error_delete(&issue)
            defer kvist.package_emit_result_delete(&graph)
            if cloned {
                testing.expectf(t, !ok && strings.contains(issue.message, "try cannot prove cleanup for result 1"), "edit %d cache %s: %s", i, root, issue.message)
                continue
            }
            if !testing.expectf(t, ok, "edit %d cache %s: %s", i, root, issue.message) { continue }
            if i == 1 && root == cache { testing.expect(t, graph.packages_reused >= 2) }
            testing.expect(t, !strings.contains(graph.root.output, "delete(s)"), graph.root.output)
        }
    }
}

// Compile only. The owner is deliberately released before the use.
@(test)
projection_calls_report_a_stale_field_after_try :: proc(t: ^testing.T) {
    source := fmt.tprintf(PROJECTION_CALLS + `
(defn consume [present: bool] -> [n: int ok: bool]
  (let [owner (strings.clone "abc")
        view (try (read present (Row owner[0:])))]
    (delete owner)
    (return (len view) true)))`, "main", "(if present (return item true) (return (Row) false))")
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, ok, issue.message) || !testing.expect_value(t, len(result.warnings), 1) { return }
    warning := result.warnings[0]
    testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect_value(t, source[warning.span.start:warning.span.end], "view")
}
