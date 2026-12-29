package tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
named_result_arguments_are_scoped_to_the_selected_call :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn parts [source: []int n: int] -> [a: []int b: []int]
  (return source[1:] (make []int n)))
(defn demo [xs: []int] -> [first: []int second: []int]
  (parts :n 2 :source xs))`
    forms, issue, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, issue.message) { return }
    program, problem, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, problem.message) { return }
    ir, err, ok := kvist.lower_program(program)
    if !testing.expect(t, ok, err.message) { return }
    e := kvist.Emitter{decls = ir.decls[:], direct_returns = ir.direct_returns}
    call := ir.decls[2].proc_decl.body[0]
    args := call.items[1:]
    fact, found := e.direct_returns[&args[0]]
    if !testing.expect(t, found && len(fact.arguments) == 2) { return }
    testing.expect_value(t, fact.arguments[0], 4)
    testing.expect_value(t, fact.arguments[1], 2)
    fn := &e.decls[1].proc_decl
    for indexed in ([]bool{true, false}) {
        if !indexed { e.direct_returns = nil }
        selected, resolved := kvist.named_result_call_decl(&e, call)
        if !testing.expect(t, resolved && selected == fn) { return }
        first := kvist.direct_named_result(&e, selected, args, 0)
        testing.expect(t, first.kind == .Borrowed && first.slot == 4)
        second := kvist.direct_named_result(&e, selected, args, 1)
        testing.expect(t, second.kind == .Owned_Delete && second.slot == 0)
    }
    e.direct_returns = ir.direct_returns
    kvist.bind_local_type(&e, "parts", "proc(source: []int, n: int) -> (a: []int, b: []int)")
    _, shadowed := kvist.named_result_call_decl(&e, call)
    testing.expect(t, !shadowed)
    testing.expect(t, kvist.direct_named_result(&e, fn, args, 1).kind == .Unknown)
}

@(test)
named_call_reports_and_checks_the_same_owner_per_result :: proc(t: ^testing.T) {
    // Compile only. The source intentionally reads a view after deletion.
    dir, err := os.make_directory_temp("", "kvist-named-results-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    source := `(package main)
(import text "core:strings")
(defn inspect [source: []int other: []int ok?: bool] -> [copy: string view: []int ok: bool]
  (return (text.clone "prefix") source[1:] ok?))
(defn read [pass?: bool] -> [n: int ok: bool]
  (let [xs ([dynamic]int [1 2])
        ys ([dynamic]int [3 4])
        [buf window] (try (inspect :ok? pass? :other ys[:] :source xs[:]))]
    (delete ys)
    (delete xs)
    (return (+ (len buf) window[0]) true)))`
    path := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    result, failure, compiled := kvist.compile_path_with_map(path)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, compiled, failure.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect_value(t, len(result.warnings), 1) { return }
    warning := result.warnings[0]
    testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect_value(t, warning.span.start, strings.index(source, "window[0]"))
    testing.expect(t, strings.contains(warning.message, "xs"), warning.message)
    testing.expect_value(t, strings.count(result.output, "delete(buf)"), 1)
    testing.expect_value(t, strings.count(result.output, "delete(window)"), 0)
    offset := strings.index(result.output, "inspect(source = (xs)[:], other = (ys)[:], ok_p = pass_p)")
    if !testing.expect(t, offset >= 0, result.output) { return }
    line := strings.count(result.output[:offset], "\n")+1
    entry, mapped := kvist.source_map_entry_for_generated_line(result.source_map[:], line)
    if !testing.expect(t, mapped) { return }
    testing.expect_value(t, source[entry.source_span.start:entry.source_span.end], "(inspect :ok? pass? :other ys[:] :source xs[:])")
    calls, issue, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, valid, issue.message) { return }
    testing.expect_value(t, strings.count(calls, "\t8\t28\tinspect\t"), 3)
    testing.expect(t, strings.contains(calls, "\t3\t7\tinspect\tresult view borrows argument 3 (xs)"), calls)
    testing.expect(t, strings.contains(calls, "\t3\t7\tinspect\tresult copy requires delete"), calls)
    testing.expect(t, !strings.contains(calls, "kvist_try_"))
}

@(test)
native_case_checks_arm_local_payloads_and_the_default :: proc(t: ^testing.T) {
    header :: `(package main)
(import strings "core:strings")
(defstruct Box [text: string])
(defunion Event [item: Box other: int])
(defn wrapped [s: string] -> Event (Event :item (Box s)))
(defn result [] -> string
  (let [storage (strings.clone "ADA") :defer event `
    for variant in ([]string{"(Event :item (Box storage))", "(wrapped storage)"}) {
        for arm in ([]struct {expression: string, valid: bool}{
            {`(case event (Box box) box.text "")`, false},
            {`(case event (Box box) (let [alias box.text] alias) "")`, false},
            {`(case event (Box box) (strings.clone box.text) "")`, true},
            {`(case event (Box box) (let [box "safe"] box) "")`, true},
            {`(case event (Box _) "" storage)`, false},
            {`(case event (Box box) (if (= box.text "ADA") "a" "b") "")`, true},
        }) {
            source := fmt.tprintf("%s%s] %s))", header, variant, arm.expression)
            output, issue, ok := kvist.compile_source(source)
            defer delete(output)
            defer kvist.compile_error_delete(&issue)
            testing.expectf(t, ok == arm.valid, "%s %s %s", variant, arm.expression, issue.message)
            if !arm.valid { testing.expect(t, strings.contains(issue.message, "returned value depends on"), arm.expression) }
        }
    }
}

@(test)
named_result_cache_rechecks_body_changes_and_reordered_inputs :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-mixed-origin-*", context.allocator)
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
(defn inspect []
  (let [xs ([dynamic]int [1]) ys ([dynamic]int [2])
        [label view _] (lib.parts :b ys[:] :a xs[:])]
    (delete ys)
    (println view[0] label)
    (delete xs)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for origin, i in ([]string{"b", "b", "a", "a", "b"}) {
        code := fmt.tprintf(`(package lib)
(import strings "core:strings")
(defn parts [a: []int b: []int] -> [label: string view: []int ok: bool]
  (return (strings.clone "prefix") %s true))`, origin)
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&failure)
        if !testing.expect(t, ok, failure.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 || i == 3 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expect_value(t, len(graph.root.warnings), 1 if origin == "b" else 0)
        calls, err, valid := kvist.lifetimes_calls_path(path)
        defer delete(calls)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, valid, err.message) { return }
        expected := "1 (ys)" if origin == "b" else "2 (xs)"
        testing.expect(t, strings.contains(calls, fmt.tprintf("result view borrows argument %s", expected)), calls)
        testing.expect_value(t, strings.count(calls, "result label requires delete"), 1)
    }
}
