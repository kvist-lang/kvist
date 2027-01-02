package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
mixed_cleanup_uses_argument_slots_for_calls_and_lifetimes :: proc(t: ^testing.T) {
    for args in ([]string{"a b", ":scratch b :items a", "a :scratch b"}) {
        source := fmt.tprintf(`(package main)
(defn- fresh [] -> [dynamic]int (make [dynamic]int 2))
(defn- release [items: [dynamic]int scratch: [dynamic]int]
  (set! items[0] 42)
  (delete scratch))
(defn main []
  (let [a (fresh) b (fresh)]
    (release %s)
    (println a[0])))`, args)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expect_value(t, len(result.warnings), 0)
        testing.expect_value(t, strings.count(result.output, "(&a, &kvist_owner_"), 1)
        testing.expect_value(t, strings.count(result.output, "(&b, &kvist_owner_"), 0)
        rows, err, inspected := kvist.lifetimes_locals_source("main.kvist", source)
        defer delete(rows)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, inspected, err.message) { return }
        testing.expect(t, strings.contains(rows, "\tmain\ta\t7\t9\tcleanup-needed\t"), rows)
        testing.expect(t, strings.contains(rows, "\tmain\tb\t7\t19\tdelete\t"), rows)
        testing.expect_value(t, strings.count(rows, "\tdelete\t"), 1)
    }
}

@(test)
mixed_cleanup_still_rejects_use_after_consumption :: proc(t: ^testing.T) {
    for sample in ([][2]string{{"a b", "b"}, {":scratch b :items a", "b"}, {"a a", "a"}}) {
        source := fmt.tprintf(`(package main)
(defn- fresh [] -> [dynamic]int (make [dynamic]int 2))
(defn- release [items: [dynamic]int scratch: [dynamic]int]
  (set! items[0] 0)
  (delete scratch))
(defn main []
  (let [a (fresh) b (fresh)]
    (release %s)
    (println %s[0])))`, sample[0], sample[1])
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        diagnosed := false
        for w in result.warnings {
            if w.code == .Ownership_Use_After_Transfer && strings.contains(w.message, fmt.tprintf("local %s ", sample[1])) {
                diagnosed = true
            }
        }
        testing.expect(t, diagnosed, sample[0])
    }
}

@(test)
mixed_cleanup_rechecks_a_changed_imported_body :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-mixed-*", context.allocator)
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
(defn- fresh [] -> [dynamic]int (make [dynamic]int 2))
(defn main []
  (let [a (fresh) b (fresh)]
    (lib.release a b)
    (println a[0])))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for clears, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn release [items: [dynamic]int scratch: [dynamic]int]
  %s (delete scratch))`, clears ? "(set! items[0] 0)" : "(delete items)")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expect_value(t, strings.count(graph.root.output, "(&a, &kvist_owner_"), clears ? 1 : 0)
    }
}

@(test)
record_reader_with_cleanup_name_preserves_the_caller_buffer :: proc(t: ^testing.T) {
    for sample in ([]struct { body: string, reader: bool }{
        {"(= 1 q.n)", true},
        {"(when (= 1 q.n) (delete q.items)) true", false},
        {"(= 1 (count q.items))", true},
        {"(= 1 q.items[0])", true},
        {"(for [n q.items] (when (= n 1) (return true))) false", true},
        {"(size? :q q)", true},
        {"(= 1 (len q.items))", true},
        {"(let [len local-size] (= 1 (len q.items)))", false},
        {"(let [cap local-size] (= 1 (cap q.items)))", false},
        {"(let [len local-size] (= 1 (count q.items)))", false},
        {"(let [size? local-check] (size? q))", false},
        {"(size? q) (inspect-query &q) true", false},
        {"(size? q) (inspect-items &q.items) true", false},
        {"(size? q) (delete q.items) true", false},
        {"(when (size? q) (delete q.items)) true", false},
        {"(let [a q.items] (delete a) true)", false},
        {"(when (size? q) (odin \"delete(q.items)\")) true", false},
        {"(dispose? q)", false},
        {"(forward? q)", false},
        {"true", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Query [items: [dynamic]int n: int])
(defn make-query [] -> Query (Query ([dynamic]int [1]) 1))
(defn size? [q: Query] -> bool (= 1 (count q.items)))
(defn local-size [xs: [dynamic]int] -> int 1)
(defn local-check [q: Query] -> bool true)
(defn inspect-query [p: ^Query] (println 1))
(defn inspect-items [p: ^[dynamic]int] (println 1))
(defn dispose? [q: Query] -> bool (delete q.items) true)
(defn forward? [q: Query] -> bool (dispose? q))
(defn track-release [q: Query] -> bool %s)
(defn project [q: Query] -> bool (track-release q))
(defn evaluate [q: Query active: bool] -> bool (if active (project q) false))
(defn main []
  (let [branch (make-query)]
    (println (evaluate branch true))))`, sample.body)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        count := strings.count(result.output, "defer delete(branch.items)")
        testing.expectf(t, count == (sample.reader ? 1 : 0), "%s: %d cleanups", sample.body, count)
        testing.expectf(t, len(result.warnings) == (sample.reader ? 0 : 1), "%s: %v", sample.body, result.warnings)
        for warning in result.warnings {
            testing.expect(t, warning.code == .Ownership_Automatic_Cleanup_Skipped &&
                           strings.contains(warning.message, "branch.items"), warning.message)
        }
    }
}

@(test)
record_reader_rechecks_the_imported_predicate_body :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-reader-*", context.allocator)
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
(defn project [q: lib.Query] -> bool (lib.track-release q))
(defn evaluate [q: lib.Query active: bool] -> bool (if active (project q) false))
(defn main []
  (let [branch (lib.make-query)] (println (evaluate branch true))))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for reads, i in ([]bool{true, true, false, true}) {
        // Keep the signature stable even when the body becomes opaque.
        code := fmt.tprintf(`(package lib)
(defstruct Query [items: [dynamic]int])
(defn make-query [] -> Query (Query ([dynamic]int [1])))
(defn size? [q: Query] -> bool %s)
(defn track-release [q: Query] -> bool (size? q))`,
            reads ? "(= 1 (count q.items))" : `(odin "delete(q.items)") true`)
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expect_value(t, strings.count(graph.root.output, "defer delete(branch.items)"), reads ? 1 : 0)
    }
}

@(test)
returned_record_read_checks_each_exit_and_the_last_use :: proc(t: ^testing.T) {
    Sample :: struct {before, after, result: string, read: bool, argument: string}
    for sample in ([]Sample{
        {"", "", "(if ok copy.items[0] (count copy.items))", true, "hit"},
        {"", "n copy.items[0]", "(+ n 1)", true, "hit"},
        {"", "", "(delete owner.items) copy.items[0]", false, "hit"},
        {"", "", "(delete copy.items) owner.items[0]", false, "hit"},
        {"third owner", "", "(delete third.items) copy.items[0]", false, "hit"},
        {"third owner", "", "(drop-items third) copy.items[0]", false, "hit"},
        {"", "", "(when ok (delete owner.items)) copy.items[0]", false, "hit"},
        {"", "n (drop-and-read copy)", "owner.items[0]", false, "hit"},
        {"", "", "(set! copy.items[0] 8) owner.items[0]", false, "hit"},
        {"third owner", "", "copy.items[0]", false, "(drop-and-test third)"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Row [items: [dynamic]int])
(defn make-row [] -> Row (Row ([dynamic]int [7])))
(defn drop-items [r: Row] (delete r.items))
(defn drop-and-read [r: Row] -> int (delete r.items) 1)
(defn drop-and-test [r: Row] -> bool (delete r.items) true)
(defn choose [r: Row hit: bool] -> [ok: bool out: Row]
  (if hit (return true r) (return false r)))
(defn read-row [hit: bool] -> int
  (let [owner (make-row) %s
        [ok copy] (choose :r owner :hit %s) %s]
    %s))`, sample.before, sample.argument, sample.after, sample.result)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        count := strings.count(result.output, "defer delete(owner.items)")
        testing.expectf(t, count == (sample.read ? 1 : 0), "%v: %d cleanups", sample, count)
        testing.expect_value(t, strings.count(result.output, "defer delete(copy.items)"), 0)
        warned := false
        for w in result.warnings {
            if w.code == .Ownership_Use_After_Transfer && strings.contains(w.message, "owner.items") { warned = true }
        }
        testing.expectf(t, sample.read ? len(result.warnings) == 0 : warned, "%v: %v", sample, result.warnings)
    }
}

@(test)
returned_record_read_rechecks_the_imported_lookup :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-returned-record-*", context.allocator)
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
(defn read-row [row: lib.Row hit: bool] -> int
  (let [[copy ok] (lib.lookup :hit hit :row row)]
    (if ok copy.items[0] (count copy.items))))
(defn main []
  (let [owner (lib.build)] (println (read-row owner true))))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for read, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defstruct Row [items: [dynamic]int])
(defn build [] -> Row (Row ([dynamic]int [7])))
(defn lookup [row: Row hit: bool] -> [out: Row ok: bool]
  (when hit (return row true))
  %s
  (return row false))`, read ? "" : "(delete row.items)")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expectf(t, strings.count(graph.root.output, "defer delete(owner.items)") == (read ? 1 : 0),
                        "step %d: %s", i, graph.root.output)
    }
}

@(test)
returned_record_read_keeps_later_conditional_cleanup :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Row [items: [dynamic]int])
(defn build [] -> Row (Row ([dynamic]int [7])))
(defn lookup [row: Row hit: bool] -> [out: Row ok: bool]
  (when hit (return row true))
  (return row false))
(defn observe [row: Row hit: bool] -> int
  (let [[copy ok] (lookup row hit)
        n copy.items[0]]
    (when ok (delete row.items))
    n))
(defn test [hit: bool] -> int
  (let [owner (build) result (observe owner hit)] result))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 1)
    for warning in result.warnings {
        testing.expect(t, warning.code == .Ownership_Automatic_Cleanup_Skipped &&
                       strings.contains(warning.message, "owner.items"), warning.message)
    }
    testing.expect_value(t, strings.count(result.output, "defer delete(owner.items)"), 0)
}

@(test)
record_callback_checks_field_use_independently_of_helper_name :: proc(t: ^testing.T) {
    for helper in ([]string{"check-accounts", "closed-accounts", "release"}) {
        for consume in ([]bool{false, true}) {
            body := "(let [n d.n] (delete d.ids) n)" if consume else "d.n"
            source := fmt.tprintf(`(package main)
(defstruct Draft [n: int ids: []int])
(defn %s [d: Draft] -> int %s)
(defn validate [d: Draft] -> int (%s d))
(defn run [f: (fn [x: Draft] -> int)] -> int (f (Draft :n 7)))
(defn main [] (println (run validate)))`, helper, body, helper)
            result, issue, ok := kvist.compile_source_with_map(source)
            defer kvist.compile_error_delete(&issue)
            if consume {
                testing.expectf(t, !ok && strings.contains(issue.message, "callback consumes parameter d"),
                                "%s: %s", helper, issue.message)
                continue
            }
            if !testing.expectf(t, ok, "%s: %s", helper, issue.message) { continue }
            defer delete(result.output)
            defer kvist.source_map_slice_delete(result.source_map)
            defer kvist.compile_warning_slice_delete(result.warnings)
            testing.expect_value(t, len(result.warnings), 0)
        }
    }
}

@(test)
cleanup_hints_distinguish_words_from_parts_of_visible_names :: proc(t: ^testing.T) {
    // Forwarding a nested record is outside the scalar read proof.
    // A complete cleanup word still gets the conservative fallback.
    for sample in ([]struct { name: string, hint: bool }{
        {"closed-accounts", false}, {"disclosed", false}, {"freeze", false},
        {"released", false}, {"destroyed-count", false},
        {"close-accounts", true}, {"track-release!", true},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Snapshot [n: int])
(defstruct Draft [after: Snapshot ids: []int])
(defn score [state: Snapshot] -> int state.n)
(defn %s [d: Draft] -> int (score d.after))
(defn validate [d: Draft] -> int (%s d))
(defn run [f: (fn [x: Draft] -> int)] -> int (f (Draft :after (Snapshot 7))))
(defn main [] (println (run validate)))`, sample.name, sample.name)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        rejected := !ok && strings.contains(issue.message, "callback consumes parameter d")
        testing.expectf(t, sample.hint ? rejected : ok, "%s: %s", sample.name, issue.message)
    }
}
