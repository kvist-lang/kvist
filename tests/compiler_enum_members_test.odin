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
        testing.expect(t, strings.contains(result, "code := (c__Code.OK if"))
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
