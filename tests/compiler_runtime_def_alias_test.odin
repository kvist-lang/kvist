package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
runtime_def_alias_reads_the_imported_binding :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-runtime-def-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/dep", dir)) == nil) { return }
    dep := fmt.tprintf("%s/dep/dep.kvist", dir)
    entry := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(dep, `(package dep)
(defn value [] -> int 7)
(def item (value))
(def fixed 4)
(def Size int)`) == nil) { return }
    if !testing.expect(t, os.write_entire_file_from_string(entry, `(package main)
(import d "./dep")
(def item d.item)
(def next-item: int item)
(def imported ([]int [d.item]))
(def fixed d.fixed)
(def Size d.Size)
(defn main [] (println next-item fixed (Size 3) imported[0]))`) == nil) { return }

    output, failure, ok := kvist.compile_path(entry)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, ok, failure.message) { return }
    testing.expect(t, strings.contains(output, "fixed :: d__fixed"), output)
    testing.expect(t, strings.contains(output, "Size :: d__Size"), output)
    testing.expect(t, strings.contains(output, "item: int\n"), output)
    testing.expect(t, strings.contains(output, "d__item = d__value()\n    item = d__item\n    next_item = item"), output)
    testing.expect_value(t, strings.count(output, "= d__value()"), 1)
    testing.expect(t, strings.contains(output, "__kvist_storage_imported = [1]int{d__item}"), output)

    graph, issue, packaged := kvist.compile_path_with_package_artifacts(entry)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, packaged, issue.message) { return }
    defer kvist.package_emit_result_delete(&graph)
    testing.expect(t, strings.contains(graph.root.output, "item = kvp_"), graph.root.output)
    testing.expect(t, strings.contains(graph.root.output, "__kvist_storage_imported = [1]int{kvp_"), graph.root.output)
    testing.expect(t, strings.contains(graph.root.output, ".d__item}\n    imported = __kvist_storage_imported[:]"), graph.root.output)
    testing.expect(t, strings.contains(graph.root.output, ".d__item\n    next_item = item"), graph.root.output)

    generation, problem, compiled := kvist.compile_eval_path_with_map(entry, "imported[0]", repl_generation = true)
    defer kvist.compile_error_delete(&problem)
    if !testing.expect(t, compiled, problem.message) { return }
    defer delete(generation.output)
    defer kvist.source_map_slice_delete(generation.source_map)
    defer kvist.compile_warning_slice_delete(generation.warnings)
    testing.expect(t, strings.contains(generation.output, "__kvist_storage_imported: [1]int"), generation.output)
    testing.expect(t, strings.contains(generation.output, "imported__repl_storage = __kvist_storage_imported[:]"), generation.output)
}

@(test)
runtime_data_alias_retains_the_original_value :: proc(t: ^testing.T) {
    source := `(package main)
(import edn "kvist:edn")
(def config (edn.read "{:answer 42}"))
(def saved-config config)`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "saved_config = kvist_data_retain(config)"))
    testing.expect(t, strings.contains(output, "kvist_data_release(saved_config)\n    kvist_data_release(config)"))
}

@(test)
runtime_def_alias_stays_immutable :: proc(t: ^testing.T) {
    source := `(package main)
(defn seed [] -> int 7)
(def item (seed))
(def copy-item item)
(defn main [] (set! copy-item 9))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "cannot mutate immutable def copy-item"), err.message)
}

@(test)
runtime_def_alias_never_infers_a_second_native_owner :: proc(t: ^testing.T) {
    for sample in ([][2]string{
        {"[dynamic]int", "([dynamic]int [1 2])"},
        {"string", `"hello"`},
        {"Box", "(Box 1 (make [dynamic]int 0))"},
        {"Hidden", "(Hidden (zero []int))"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Box [id: int items: [dynamic]int])
(def Hidden (distinct []int))
(defn seed [] -> %s %s)
(def original (seed))
(def duplicate original)`, sample[0], sample[1])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "cannot alias runtime def original"), err.message)
    }
}

@(test)
runtime_def_alias_keeps_distinct_scalar_fields :: proc(t: ^testing.T) {
    source := `(package main)
(def Attribute (distinct int))
(defenum Kind [Open Closed])
(defstruct Rule [kind: Kind field: Attribute])
(defn make-rule [] -> Rule (Rule .Open (Attribute 7)))
(def by-project (make-rule))
(def rule by-project)
(defn main [] (println rule.field))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "field: Attribute"), output)
    testing.expect(t, strings.contains(output, "rule = by_project"), output)
    testing.expect_value(t, strings.count(output, "= make_rule()"), 1)
}

@(test)
runtime_def_slice_literals_keep_package_storage :: proc(t: ^testing.T) {
    source := `(package main)
(defn make-value [] -> int 7)
(def n (make-value))
(def ids: []int ([]int [n]))
(def more ([]int [n 9]))
(def contextual: []int [n])
(def fixed 3)
(def constants ([]int [fixed 8]))
(defn main [] (println ids[0] more[0] contextual[0] constants[0]))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    init := strings.index(output, "@(init)")
    seed := strings.index(output, "n = make_value()")
    testing.expect(t, init >= 0 && seed > init, output)
    testing.expect_value(t, strings.count(output, "= make_value()"), 1)
    testing.expect(t, strings.contains(output, "constants :: []int{fixed, 8}"), output)
    storage := strings.index(output, "__kvist_storage_ids: [1]int")
    testing.expect(t, storage >= 0 && storage < init, output)
    for assignment in ([]string{
        "__kvist_storage_ids = [1]int{n}\n    ids = __kvist_storage_ids[:]",
        "__kvist_storage_more = [2]int{n, 9}\n    more = __kvist_storage_more[:]",
        "__kvist_storage_contextual = [1]int{n}\n    contextual = __kvist_storage_contextual[:]",
    }) {
        testing.expect(t, strings.index(output, assignment) > seed, output)
    }
}
