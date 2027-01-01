package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
qualified_enum_paths_respect_package_exports_and_shadowing :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-enum-paths-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    codes := fmt.tprintf("%s/codes", dir)
    testing.expect(t, os.make_directory_all(codes) == nil)
    lib := `(package codes)
(defenum Error [None Failed])
(defenum Code "Status values" {:OK 200 :Not-Found 404})
(defenum- Private [Hidden])
(defstruct Row [Failed: int])
(defstruct Root [Error: Row])
(defn initial [] -> Error Error.None)
(defn hidden? [] -> bool (= Private.Hidden .Hidden))
(defn param [Error: Row] -> int Error.Failed)
(defn local [row: Row] -> int (let [Error row] Error.Failed))
(defn typed [row: Row] -> int (let [Error: Row row] Error.Failed))`
    lib_path := fmt.tprintf("%s/codes.kvist", codes)
    testing.expect(t, os.write_entire_file_from_string(lib_path, lib) == nil)
    main := fmt.tprintf("%s/main.kvist", dir)
    prefix :: `(package main)
(import c "codes")
`
    source :: prefix + `(defn pick [flag: bool] -> c.Error (if flag c.Error.None c.Error.Failed))
(defn code [] -> c.Code c.Code.Not-Found)
(defn read [c: c.Root] -> int c.Error.Failed)
(defn read-local [input: c.Root] -> int (let [c input] c.Error.Failed))`
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    output, failure, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, ok, failure.message) { return }
    testing.expect(t, strings.contains(output, "return c__Error.Failed"))
    testing.expect(t, strings.contains(output, "return c__Code.Not_Found"))
    testing.expect(t, strings.contains(output, "return c__Error.None"))
    testing.expect(t, strings.contains(output, "c__Private.Hidden"))
    testing.expect_value(t, strings.count(output, "return c.Error.Failed"), 2)
    testing.expect_value(t, strings.count(output, "return Error.Failed"), 3)

    when kvist.EXHAUSTIVE_CASE {
        classify :: prefix + `(defn classify [err: c.Error] -> c.Code
  (let [code (case err .None c.Code.OK .Failed c.Code.Not-Found)]
    code))`
        testing.expect(t, os.write_entire_file_from_string(main, classify) == nil)
        result, issue, valid := kvist.compile_path(main)
        defer delete(result)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, valid, issue.message) { return }
        testing.expect(t, strings.contains(result, ": c__Code = (c__Code.OK if"))
        testing.expect(t, strings.contains(result, "code := kvist_thread_"))
        testing.expect(t, strings.contains(result, "invalid enum value in exhaustive case"))
    }

    for member in ([]string{"Private.Hidden", "Row.Failed", "Error.Unknown", "Error.None.extra", "Code.Not_Found", "Failed"}) {
        bad := fmt.tprintf("%s(defn bad [] (println c.%s))", prefix, member)
        testing.expect(t, os.write_entire_file_from_string(main, bad) == nil)
        result, issue, accepted := kvist.compile_path(main)
        defer delete(result)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !accepted, member)
        testing.expect_value(t, issue.message, fmt.tprintf("source package member is private or undefined: c.%s", member))
    }
}

@(test)
qualified_enum_aliases_follow_only_public_members :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-enum-alias-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"a", "b", "cache"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    entry := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    origin := fmt.tprintf("%s/a/model.kvist", dir)
    facade := fmt.tprintf("%s/b/api.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(origin, `(package a)
(defenum State [Ready Failed])
(defenum Code {:Not-Found 404})
(defenum- Private [Hidden])
(defstruct Row [Ready: int])
(def row (Row 1))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(facade, `(package b)
(import a "../a")
(def State a.State)
(def LookupStatus a.Code)
(def- Internal a.State)
(def copy-row a.row)`) == nil)
    prefix :: `(package main)
(import a "./a")
(import b "./b")
`
    source :: prefix + `(defn initial [] -> b.State b.State.Ready)
(defn main [] (println (= (initial) a.State.Ready) b.LookupStatus.Not-Found))`
    testing.expect(t, os.write_entire_file_from_string(entry, source) == nil)
    flat, failure, ok := kvist.compile_path(entry)
    defer delete(flat)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, ok, failure.message) { return }
    testing.expect(t, strings.contains(flat, "b__State :: a__State"), flat)
    testing.expect(t, strings.contains(flat, "return b__State.Ready"), flat)
    testing.expect(t, strings.contains(flat, "b__LookupStatus.Not_Found"), flat)
    graph, issue, valid := kvist.compile_path_with_package_artifacts(entry, cache_dir = cache)
    defer kvist.package_emit_result_delete(&graph)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, valid, issue.message) { return }
    testing.expect(t, strings.contains(graph.root.output, ".b__State.Ready"), graph.root.output)
    for member in ([]string{"Internal.Ready", "State.Unknown", "State.Ready.extra", "LookupStatus.Not_Found", "copy-row.Ready", "Private.Hidden"}) {
        bad := fmt.tprintf("%s(defn main [] (println b.%s))", prefix, member)
        testing.expect(t, os.write_entire_file_from_string(entry, bad) == nil)
        result, problem, accepted := kvist.compile_path(entry)
        defer delete(result)
        defer kvist.compile_error_delete(&problem)
        testing.expect(t, !accepted, member)
        testing.expect_value(t, problem.message, fmt.tprintf("source package member is private or undefined: b.%s", member))
    }
}
