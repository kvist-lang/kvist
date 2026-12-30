package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
package_context_tracks_unanchored_and_unsaved_files :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-inspect-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    sibling := fmt.tprintf("%s/core.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(sibling, `(package widgets)
(import arr "kvist:arr")`) == nil) { return }
    source :: `(package widgets)
(defstruct Row [deps: [dynamic]string])
(defn deps [] -> [dynamic]string (make [dynamic]string))
(defn rows [] -> [dynamic]Row
  (let [out (make [dynamic]Row)]
    (arr.push! out (Row :deps (deps)))
    out))`
    for mode in ([]struct{file, selection: string, directory: bool}{
        {"rows.kvist", "excluded", false},
        {"rows.kvist", "directory", true},
        {"main.kvist", "anchored", false},
    }) {
        input := fmt.tprintf("%s/%s", dir, mode.file)
        context_rows, problem, ok := kvist.package_context_source(input, source, mode.directory)
        defer delete(context_rows)
        defer kvist.compile_error_delete(&problem)
        if !testing.expect(t, ok, problem.message) { return }
        expected := fmt.tprintf("%s\t2\t1\twidgets\t%s\timport\t(import arr \"kvist:arr\")", sibling, mode.selection)
        testing.expect(t, strings.contains(context_rows, expected), context_rows)
        testing.expect_value(t, strings.count(context_rows, input), 1)
        report, issue, valid := kvist.lifetimes_locals_source(input, source, mode.directory)
        defer delete(report)
        defer kvist.compile_error_delete(&issue)
        if mode.selection == "excluded" {
            testing.expect(t, !valid && strings.contains(issue.message, "deps returns an owned result"), issue.message)
        } else {
            testing.expect(t, valid, issue.message)
            testing.expect(t, strings.contains(report, "\trows\tout\t5\t9\tinvalidate\tstorage may move"), report)
            testing.expect(t, !strings.contains(report, sibling))
        }
        testing.expect(t, !os.exists(input))
    }
}

@(test)
directory_context_validates_sibling_packages_without_changing_direct_selection :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-inspection-siblings-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    input := fmt.tprintf("%s/new.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(input, "(package stale) (") == nil) { return }
    main := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(main, "(package other)") == nil) { return }
    source :: "(package current)"
    plain, issue, valid := kvist.package_context_source(input, source)
    defer delete(plain)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, valid, issue.message) { return }
    testing.expect(t, strings.contains(plain, "\tcurrent\tsingle\tfile\tinput\n"))
    testing.expect(t, !strings.contains(plain, main))
    for inspect in ([]proc(string, string, bool) -> (string, kvist.Compile_Error, bool){
        kvist.package_context_source, kvist.lifetimes_locals_source, kvist.requirements_source,
    }) {
        output, problem, ok := inspect(input, source, true)
        defer delete(output)
        defer kvist.compile_error_delete(&problem)
        testing.expect(t, !ok && strings.contains(problem.message, "must declare the same package"), problem.message)
    }
}
