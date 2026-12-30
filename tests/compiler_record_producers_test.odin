package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
record_producers_check_all_returns_and_pointer_effects :: proc(t: ^testing.T) {
    for c in ([]struct { setup, change, rejection: string, safe: bool }{
        {"(fresh 1)", "(set! p^.data[0] 8)", "(fresh 0)", true},
        {"(fresh 1)", "(set! p^.count 1)", "(fresh 0)", true},
        {"(fresh 1)", "(delete p^.data)", "(fresh 0)", false},
        {"(fresh 1)", "(set! p^.data (make [dynamic]int 1))", "(fresh 0)", false},
        {"(fresh 1)", "(let [q p] (delete q^.data))", "(fresh 0)", false},
        {"(fresh 1)", "(set! p^.count 1)", "(Batch :data input)", false},
        {"(Batch :data input)", "(set! p^.count 1)", "(fresh 0)", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Batch [data: [dynamic]int count: int])
(defn fresh [n: int] -> Batch (Batch :data (make [dynamic]int n)))
(defn fill! [p: ^Batch ok: bool] -> bool %s ok)
(defn build [input: [dynamic]int ok: bool] -> [valid: bool out: Batch]
  (let [building %s]
    (when (not (fill! (addr building) ok))
      (return false %s))
    (return true building)))
(defn choose [input: [dynamic]int ok: bool] -> Batch
  (let [[valid value] (build input ok)]
    (when valid (return value)))
  (fresh 2))
(defn inspect [input: [dynamic]int ok: bool] -> int
  (let [selected (choose input ok)] (len selected.data)))`, c.change, c.setup, c.rejection)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { return }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        body := aggregate_handoff_proc_body(result.output, "inspect")
        testing.expectf(t, strings.count(body, "delete(selected.data)") == (c.safe ? 1 : 0), "%v: %s", c, body)
        warned := false
        for warning in result.warnings {
            if strings.contains(warning.message, "fields in result from choose") { warned = true }
        }
        testing.expectf(t, warned == !c.safe, "%v: %v", c, result.warnings)
        if c.safe {
            builder := aggregate_handoff_proc_body(result.output, "build")
            testing.expect(t, strings.count(builder, "delete(building.data)") == 1, builder)
            testing.expect(t, !strings.contains(builder, "defer delete(building.data)"), builder)
        }
    }
}

@(test)
record_producer_rechecks_private_pointer_helper_after_import_edit :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-producer-*", context.allocator)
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
(defn inspect [ok: bool] -> int
  (let [row (lib.step ok)] (len row.items)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for valid, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defstruct Row [items: [dynamic]int])
(defn- fresh [] -> Row (Row :items (make [dynamic]int 1)))
(defn- fill! [r: ^Row] -> bool %s true)
(defn- build [ok: bool] -> [value: Row hit?: bool]
  (when (not ok) (return (fresh) false))
  (let [partial (fresh)]
    (when (not (fill! (addr partial))) (return (fresh) false))
    (return partial true)))
(defn step [ok: bool] -> Row
  (let [[value hit?] (build ok)] (when hit? (return value)))
  (fresh))`, valid ? "(set! r^.items[0] 1)" : "(delete r^.items)")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        body := aggregate_handoff_proc_body(graph.root.output, "inspect")
        testing.expectf(t, strings.count(body, "delete(row.items)") == (valid ? 1 : 0), "step %d: %s", i, body)
    }
}

@(test)
grouped_replacement_needs_a_complete_set_of_independent_writes :: proc(t: ^testing.T) {
    for c in ([]struct { replacement: string, safe: bool }{
        {"(set! p^.b (make [dynamic]int 2)) (set! p^.a (make [dynamic]int 1))", true},
        {"(set! p^.a (make [dynamic]int 1)) (set! p^.b (make [dynamic]int 2))", true},
        {"(set! p^.a (make [dynamic]int 1))", false},
        {"(set! p^.a (make [dynamic]int 1)) (set! p^.a (make [dynamic]int 2))", false},
        {"(set! p^.b input) (set! p^.a (make [dynamic]int 1))", false},
        {"(when stop? (return)) (set! p^.b (make [dynamic]int 2)) (set! p^.a (make [dynamic]int 1))", false},
        {"(set! p^.b (make [dynamic]int 2)) (set! p^.a (make [dynamic]int (len p^.a)))", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Pair [a: [dynamic]int b: [dynamic]int])
(defn fresh [] -> Pair (Pair (make [dynamic]int 1) (make [dynamic]int 2)))
(defn reset! [p: ^Pair input: [dynamic]int stop?: bool]
  (delete p^.a)
  (delete p^.b)
  %s)
(defn sample [input: [dynamic]int stop?: bool]
  (let [pair (fresh) old pair.a[:]]
    (reset! (addr pair) input stop?)
    (println old pair.a pair.b)))`, c.replacement)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { return }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        body := aggregate_handoff_proc_body(result.output, "sample")
        testing.expectf(t, strings.count(body, "defer delete(pair.") == (c.safe ? 2 : 0), "%v: %s", c, body)
        stale, consumed := false, false
        for w in result.warnings {
            if w.code == .Ownership_Borrowed_Escape && source[w.span.start:w.span.end] == "old" { stale = true }
            if w.code == .Ownership_Use_After_Transfer { consumed = true }
        }
        testing.expectf(t, stale && consumed != c.safe, "%v: %v", c, result.warnings)
    }
}
