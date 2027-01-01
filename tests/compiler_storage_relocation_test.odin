package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Compile only. Check both the caller's read and the event that explains it.
@(test)
storage_relocation_is_a_parameter_effect :: proc(t: ^testing.T) {
    for sample in ([]struct{helper, call: string, moved, stale: bool}{
        {"(reserve p 64)", "(grow (mut xs) (mut ys))", true, true},
        {"(when true (resize p 64))", "(grow (addr xs) (mut ys))", true, true},
        {"(append p 1)", "(grow :q (mut ys) :p (mut xs))", true, true},
        {"(reserve p 64)", "(grow (mut xs) (mut ys)) (set! view xs[:])", true, false},
        {"(reserve q 64)", "(grow (mut xs) (mut ys))", false, false},
        {"(set! (deref p)[0] 2)", "(grow (mut xs) (mut ys))", false, false},
        {"(let [p q] (reserve p 64))", "(grow (mut xs) (mut ys))", false, false},
        {"(bounce p q)", "(grow (mut xs) (mut ys))", false, false},
        {"(bounce p q) (reserve p 64)", "(grow (mut xs) (mut ys))", true, true},
    }) {
        source := fmt.tprintf(`(package main)
(defn grow [p: ^[dynamic]int q: ^[dynamic]int] %s)
(defn bounce [p: ^[dynamic]int q: ^[dynamic]int] (grow p q))
(defn example []
  (let [xs (make [dynamic]int 1) :defer
        ys (make [dynamic]int 1) :defer
        view xs[:]]
    %s
    (println view[0])))`, sample.helper, sample.call)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok, "%s: %s", sample.helper, err.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expectf(t, len(result.warnings) == (1 if sample.stale else 0), "%s: %v", sample.helper, result.warnings)
        for w in result.warnings {
            testing.expect_value(t, w.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, w.span.start, strings.last_index(source, "view[0]"))
        }
        rows, issue, inspected := kvist.lifetimes_locals_source("example.kvist", source)
        defer kvist.compile_error_delete(&issue)
        defer delete(rows)
        if !testing.expect(t, inspected, issue.message) { continue }
        event :: "\t8\t5\texample\txs\t5\t9\tinvalidate\tstorage may move"
        testing.expectf(t, strings.contains(rows, event) == sample.moved, "%s: %s", sample.helper, rows)
    }
}

@(test)
storage_relocation_follows_imported_generic_calls_after_edits :: proc(t: ^testing.T) {
    dir, issue := os.make_directory_temp("", "kvist-growth-*", context.allocator)
    if !testing.expect(t, issue == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"lib", "cache"}) {
        testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, name)) == nil)
    }
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/lib/growth.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    source :: `(package main)
(import lib "lib")
(defn example []
  (let [xs (make [dynamic]int 1) :defer view xs[:]]
    (lib.relay (mut xs))
    (println view[0])))`
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    for grows, i in ([]bool{false, true, false}) {
        body := "(reserve a 64)" if grows else "(println mode)"
        lib := fmt.tprintf(`(package lib)
(defn- inner [mode: keyword a: ^[dynamic]$T] %s)
(defn relay [p: ^[dynamic]$T] (inner :example p))`, body)
        testing.expect(t, os.write_entire_file_from_string(path, lib) == nil)
        inputs := [?]kvist.Import_Fingerprint{{path, u64(i+1)}}
        for root in ([]string{cache, ""}) {
            result, err, ok := kvist.compile_path_with_package_artifacts(
                main, nil, root, imports_key = "graph", import_inputs = inputs[:],
            )
            defer kvist.compile_error_delete(&err)
            if !testing.expect(t, ok, err.message) { continue }
            defer kvist.package_emit_result_delete(&result)
            testing.expectf(t, len(result.root.warnings) == (1 if grows else 0), "edit %d cache %s: %v", i, root, result.root.warnings)
            for w in result.root.warnings {
                testing.expect_value(t, w.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
                testing.expect_value(t, w.span.start, strings.last_index(source, "view[0]"))
            }
        }
    }
}
