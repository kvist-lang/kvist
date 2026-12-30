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
