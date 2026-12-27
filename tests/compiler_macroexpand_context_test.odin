package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
macroexpand_path_resolves_siblings_imports_and_retained_forms :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-expand-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    sibling := fmt.tprintf("%s/other.kvist", dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    for file in ([][2]string{
        {main, `(package sample)
(import a "lib")
(defn- helper [x: int] -> int (+ x 100))`},
        {sibling, `(package sample)
(defmacro twice [n] (quasiquote (+ (unquote n) (unquote n))))`},
        {fmt.tprintf("%s/lib/lib.kvist", dir), `(package lib)
(defn- helper [x: int] -> int (+ x 10))
(defmacro expand [n] (quasiquote (helper (unquote n))))`},
    }) {
        if !testing.expect(t, os.write_entire_file_from_string(file[0], file[1]) == nil) { return }
    }

    retained := `(defmacro again [n] (quasiquote (twice (unquote n))))`
    for pair in ([][2]string{
        {"(twice 9)", "(+ 9 9)"},
        {"(again 4)", "(+ 4 4)"},
        {"(a.expand (helper 1))", "(a__helper (helper 1))"},
        {"(let [a (Row 2)] a.age)", "(let [a (Row 2)] a.age)"},
    }) {
        result, issue, ok := kvist.macroexpand_eval_path_with_map(main, pair[0], retained)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.trim_space(result.output), pair[1])
        if testing.expect(t, len(result.source_map) > 0) {
            testing.expect(t, result.source_map[0].source_span.source == .Eval, pair[0])
        }
    }
    for query in ([]string{"(a.helper 1)", "(a.missing 1)"}) {
        _, issue, ok := kvist.macroexpand_eval_path_with_map(main, query)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "private or undefined"), query)
        testing.expect(t, issue.span.source == .Eval)
    }

    // The editor buffer may deliberately differ from the package on disk.
    source := `(package sample) (defmacro twice [n] (quasiquote (* 2 (unquote n))))`
    result, issue, ok := kvist.macroexpand_eval_source_with_map(source, "(twice 9)", main)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok, issue.message)
    testing.expect_value(t, strings.trim_space(result.output), "(* 2 9)")
}
