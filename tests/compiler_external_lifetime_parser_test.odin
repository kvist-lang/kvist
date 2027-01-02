package tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
external_lifetime_preserves_keyword_result :: proc(t: ^testing.T) {
    output, err, ok := kvist.compile_source(`(package main) (defn tag [] -> keyword :lifetime)`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, `return keyword(":lifetime")`), output)
}

@(test)
external_lifetime_signature_slots :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn view [unused: int backing-store: rawptr] -> rawptr :lifetime [:view backing-store] backing-store)
(defn read [db: rawptr] -> [ok: bool db-view: rawptr] :lifetime [:view db-view db] (return true db))
(defn release [unused: int memory: (ptr rawptr)] :lifetime [:end memory] (return))
(defn ordinary [x: int] -> int x)`
    forms, err, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, err.message) { return }
    program, issue, ok := kvist.parse_program(forms[:])
    when !kvist.EXTERNAL_OWNERS {
        testing.expect(t, !ok && strings.contains(issue.message, "KVIST_EXPERIMENTAL_EXTERNAL_OWNERS=true"), issue.message)
        testing.expect_value(t, source[issue.span.start:issue.span.end], ":lifetime")
    } else {
        if !testing.expect(t, ok, issue.message) { return }
        expected := [?]kvist.External_Lifetime{{2, 1}, {1, 2}, {2, 0}, {}}
        if !testing.expect_value(t, len(program.decls), 1+len(expected)) { return }
        for slots, i in expected {
            decl := program.decls[i+1].proc_decl
            testing.expect_value(t, decl.external_lifetime, slots)
            testing.expect_value(t, len(decl.body), 1)
        }
    }
}

@(test)
external_lifetime_rejects_bad_signatures :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    cases := [?]struct{tail, message: string}{
        {":lifetime", "missing :lifetime"},
        {":lifetime [] x", "expects a [:view"},
        {":lifetime (:end x) x", "expects a [:view"},
        {":lifetime [:other x] x", "unknown :lifetime operation"},
        {":lifetime [:end] x", "one pointer parameter"},
        {":lifetime [:end x] x", "requires a pointer"},
        {":lifetime [:view x] x", "requires a result"},
        {"-> int :lifetime [:view :x] x", "expects a parameter name"},
        {"-> int :lifetime [:view y] x", "unknown :lifetime source"},
        {"-> int :lifetime [:view a x] x", "one source parameter"},
        {"-> [a: int b: int] :lifetime [:view x] x", "expects a result name"},
        {"-> [a: int b: int] :lifetime [:view c x] x", "unknown :view result"},
        {"-> int :lifetime [:view x] :lifetime [:view x] x", "only one :lifetime"},
        {"-> int :lifetime [:view x]", "proc body is empty"},
    }
    for example in cases {
        source := fmt.tprintf("(package main) (defn demo [x: int] %s)", example.tail)
        forms, err, read := kvist.read_top_forms(source)
        if !testing.expect(t, read, err.message) { continue }
        _, issue, ok := kvist.parse_program(forms[:])
        testing.expectf(t, !ok && strings.contains(issue.message, example.message), "%s: %s", example.tail, issue.message)
        testing.expect(t, issue.span.end > issue.span.start)
    }
}

@(test)
external_lifetime_import_cache_tracks_contract :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    dir, problem := os.make_directory_temp("", "kvist-lifetime-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/lib/views.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(defn consume [a: rawptr b: rawptr] -> bool (!= (lib.pick a b) nil))`
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    // Keep the body, types and argument names fixed. Only the source slot changes.
    for name, i in ([]string{"a", "a", "b", "b", "missing"}) {
        lib := fmt.tprintf("(package lib) (defn pick [a: rawptr b: rawptr] -> rawptr :lifetime [:view %s] nil)", name)
        testing.expect(t, os.write_entire_file_from_string(path, lib) == nil)
        inputs := [?]kvist.Import_Fingerprint{{path, u64(1+i/2)}}
        graph, issue, ok := kvist.compile_path_with_package_artifacts(
            main, nil, cache, imports_key = "graph", import_inputs = inputs[:],
        )
        defer kvist.compile_error_delete(&issue)
        defer kvist.package_emit_result_delete(&graph)
        if name == "missing" {
            testing.expect(t, !ok && strings.contains(issue.message, "unknown :lifetime source"), issue.message)
            continue
        }
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, graph.packages_reused, 2 if i%2 == 1 else 0)
    }
}
