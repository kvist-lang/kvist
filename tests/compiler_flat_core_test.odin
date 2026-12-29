package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
flat_core_follows_expanded_calls_and_procedure_values :: proc(t: ^testing.T) {
    for declaration in ([]string{
        "(defmacro choose [xs] `(c.select-keys ~xs [1 2]))",
        "(def pick c.select-keys) (defn choose [xs: map[int]int] -> map[int]int (pick xs ([]int [1 2])))",
    }) {
        source := strings.concatenate({`(package main)
(import c "kvist:core")
`, declaration, `
(defn main []
  (let [m (map[int]int {1 4}) selected (choose m)]
    (println (count selected))))`})
        defer delete(source)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expect_value(t, strings.count(result.output, "c__select_keys ::"), 1)
        testing.expect(t, !strings.contains(result.output, "c__update_vals"))
        offset := strings.index(result.output, "fmt.println(len(selected))")
        if !testing.expect(t, offset >= 0) { return }
        line := strings.count(result.output[:offset], "\n")+1
        entry, found := kvist.source_map_entry_for_generated_line(result.source_map[:], line)
        if !testing.expect(t, found) { return }
        testing.expect(t, strings.contains(source[entry.source_span.start:entry.source_span.end], "(count selected)"))
    }
}

@(test)
flat_core_keeps_the_used_capture_without_its_template :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:core" :refer [update-vals])
(defn main []
  (let [add 2 m (map[int]int {1 4 3 1})
        result (update-vals m (fn [x: int] -> int (+ x add)))]
    (println (get result 1 -1))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "core__update_vals__kvist_capture_"), 2)
    testing.expect(t, !strings.contains(output, "core__update_vals ::"))
    testing.expect(t, !strings.contains(output, "core__select_keys"))
}

@(test)
flat_core_preserves_unreferenced_user_package_declarations :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-local-core-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/core", dir)) == nil) { return }
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/core/core.kvist", dir),
        `(package core) (defn unused [item: $T] -> T item)`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import ours "./core")
(import c "kvist:core")
(defn main [] (println (c.empty? ([]int [1]))))`) == nil)
    output, issue, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "ours__unused :: proc("))
    testing.expect(t, !strings.contains(output, "c__select_keys"))
    testing.expect(t, !strings.contains(output, "c__update_vals"))
}
