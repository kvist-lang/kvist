package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
source_import_identity_uses_the_importer_even_without_a_directory :: proc(t: ^testing.T) {
    // A bare entry path has an empty dirname. Exercise the process's
    // current directory without changing it underneath concurrent tests.
    dir, err := os.make_directory_temp(".", "kvist-identity-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    _, name := os.split_path(dir)
    model := fmt.tprintf("%s/model", dir)
    if !testing.expect(t, os.make_directory_all(model) == nil) { return }
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/adapter", dir)) == nil) { return }
    absolute, path_err := os.get_absolute_path(model, context.allocator)
    if !testing.expect(t, path_err == nil) { return }
    defer delete(absolute)
    for pair in ([][2]string{
        {"main.kvist", fmt.tprintf("./%s/model", name)},
        {fmt.tprintf("%s/adapter/wrap.kvist", name), "../model"},
        {"main.kvist", absolute},
    }) {
        resolved, issue, ok := kvist.resolve_source_import_path(pair[0], pair[1])
        if !testing.expect(t, ok, issue.message) { return }
        defer delete(resolved)
        testing.expect_value(t, resolved, absolute)
    }
}

@(test)
source_import_identity_preserves_aliases_and_distinct_roots :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-models-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for child in ([]string{"model", "other", "adapter"}) {
        if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, child)) == nil) { return }
    }
    for file in ([][2]string{
        {"model/value.kvist", `(package model) (defstruct Value [x: int])`},
        {"other/value.kvist", `(package model) (defstruct Value [x: int])`},
        {"adapter/wrap.kvist", `(package adapter)
(import m "../model")
(defn read [v: m.Value] -> int v.x)`},
        {"sibling.kvist", `(package main)
(import direct "model")
(defn make-value [] -> direct.Value (direct.Value 7))`},
    }) {
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/%s", dir, file[0]), file[1]) == nil) { return }
    }
    entry := fmt.tprintf("%s/main.kvist", dir)
    source :: `(package main)
(import a "./adapter")
(import direct "./model")
(import another "./other")
(defn main [] (println (a.read (make-value)) (another.Value 8)))`
    if !testing.expect(t, os.write_entire_file_from_string(entry, source) == nil) { return }
    output, issue, ok := kvist.compile_path(entry)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "__Value :: struct"), 2)
    // Whichever file is discovered first chooses the package prefix.
    ty := "a__m__Value" if strings.contains(output, "a__m__Value :: struct") else "direct__Value"
    testing.expect(t, strings.contains(output, fmt.tprintf("a__read :: proc(v: %s)", ty)))
    testing.expect(t, strings.contains(output, fmt.tprintf("make_value :: proc() -> %s", ty)))
    testing.expect(t, strings.contains(output, "another__Value :: struct"))

    conflict :: `(package main)
(import direct "./other")`
    if !testing.expect(t, os.write_entire_file_from_string(entry, conflict) == nil) { return }
    rejected, failure, accepted := kvist.compile_path(entry)
    defer delete(rejected)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, !accepted)
    testing.expect(t, strings.contains(failure.message, "import alias refers to different paths in package: direct"), failure.message)
}
