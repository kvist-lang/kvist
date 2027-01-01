package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

CALLABLE_MODEL :: `(package main)
(import p "kvist:protocols")
(defstruct Field [label: string])
(defenum Status [Ok Missing])
(def email (Field "email"))
(defn- lookup-text [field: Field key: int] -> [text: string status: Status]
  (when (= key 0) (return "" .Missing))
  (return field.label .Ok))
`
CALLABLE_REGISTRATION :: `(p.extend-type Field p.Callable (invoke lookup-text))
`

@(test)
callable_values_preserve_results_and_scope :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    source :: CALLABLE_MODEL + CALLABLE_REGISTRATION + `
(defn read-one [attr: Field key: int] -> [text: string status: Status] (attr key))
(defn invoke-other [email: (fn [key: int] -> bool)] -> bool (email 42))
(defn shadow [lookup-text: bool] -> [text: string status: Status] (email 3))
(defn inspect [fields: []Field]
  (for [attr fields] (let [[val flag] (attr 9)] (println val flag))))
(defn main []
  (let [attr email
        [address ok] (email 1)
        [missing status] (attr 0)
        [via read] (read-one email 2)]
    (println address ok missing status via read)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for expected in ([]string{"return lookup_text(attr, key)", "return email(42)", "return email__kvist_invoke(3)",
                              "lookup_text(attr, 9)", "lookup_text(email, 1)",
                              "lookup_text(attr, 0)", "read_one(email, 2)"}) {
        testing.expect(t, strings.contains(output, expected), expected)
    }
}

@(test)
callable_checks_registration_and_arity :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    for sample in ([][2]string{
        {"(p.extend-type Field p.Callable (read lookup-text))", "Callable expects"},
        {"(p.extend-type Field p.Callable (invoke absent))", "named invoke procedure"},
        {"(p.extend-type Status p.Callable (invoke lookup-text))", "concrete Kvist struct"},
        {"(defn bad [x: int] -> int x) (p.extend-type Field p.Callable (invoke bad))", "receiver followed by one argument"},
        {"(defn bad [x: int n: int] -> int n) (p.extend-type Field p.Callable (invoke bad))", "receiver followed by one argument"},
        {CALLABLE_REGISTRATION + CALLABLE_REGISTRATION, "duplicate adoption"},
        {CALLABLE_REGISTRATION + "(defn main [] (email))", "exactly one argument"},
        {CALLABLE_REGISTRATION + "(defn main [] (email 1 2))", "exactly one argument"},
        {CALLABLE_REGISTRATION + "(defn main [] (email true))", "expected int, got bool"},
    }) {
        source := strings.concatenate({CALLABLE_MODEL, sample[0]})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, sample[1]), "%s: %s", sample[0], issue.message)
    }
}

@(test)
callable_adapters_keep_dependencies_acyclic_and_invalidate_callers :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-callable-cache-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for child in ([]string{"cache", "fields", "adapter"}) {
        testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, child)) == nil)
    }
    cache := fmt.tprintf("%s/cache", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    fields := fmt.tprintf("%s/fields/fields.kvist", dir)
    adapter := fmt.tprintf("%s/adapter/adapter.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(fields, `(package fields)
(defstruct Delta [n: int])
(def adjust (Delta 2))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import f "fields")
(import a "adapter")
(defn main [] (println (f.adjust 5)))`) == nil)
    for method, i in ([]string{"plus", "minus", "minus"}) {
        contents := fmt.tprintf(`(package adapter)
(import f "../fields")
(import "kvist:protocols" :refer [extend-type Callable])
(defn- plus [d: f.Delta x: int] -> int (+ x d.n))
(defn- minus [d: f.Delta x: int] -> int (- x d.n))
(extend-type f.Delta Callable (invoke %s))`, method)
        testing.expect(t, os.write_entire_file_from_string(adapter, contents) == nil)
        result, issue, ok := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&result)
        testing.expect(t, strings.contains(result.root.output, fmt.tprintf("a__%s(", method)), result.root.output)
        found := false
        for artifact in result.artifacts {
            if !strings.contains(artifact.output, "f__adjust__kvist_invoke :: proc") { continue }
            found = true
            testing.expect(t, strings.contains(artifact.output, "a__plus :: proc"), artifact.output)
            testing.expect(t, strings.contains(artifact.output, fmt.tprintf("return a__%s(", method)), artifact.output)
        }
        testing.expect(t, found)
        if i == 2 { testing.expect(t, result.packages_reused >= 2) }
    }
}

@(test)
callable_repl_uses_the_same_reader :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    result, issue, ok := kvist.compile_eval_path_with_map(
        "experiments/callable/main.kvist",
        `(let [[address status] (u.email (zero u.User))] (= status .Missing))`,
        repl_generation = true,
    )
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect(t, strings.contains(result.output, "address, status := u__read_text(u__email,"))
}

@(test)
callable_registration_from_imported_macro :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-callable-generator-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/generator", dir)) == nil)
    generator := fmt.tprintf("%s/generator/reader.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(generator,
        "(package generator)\n" +
        "(import \"kvist:protocols\" :refer [Callable extend-type])\n" +
        "(defmacro defreader [type field reader]\n" +
        "  (forms `(defstruct ~type [])\n" +
        "         `(def ~field (~type))\n" +
        "         `(defn ~reader [f: ~type n: int] -> int (+ n 1))\n" +
        "         `(extend-type ~type Callable (invoke ~reader))))") == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import gen "./generator")
(gen.defreader Field f read-value)
(defn main [] (println (f 41)))`) == nil)
    result, issue, ok := kvist.compile_path_with_package_artifacts(main)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer kvist.package_emit_result_delete(&result)
    testing.expect(t, strings.contains(result.root.output, "read_value(f, 41)"), result.root.output)
}

@(test)
imported_transform_errors_point_to_the_consumer :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-query-location-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/fields", dir)) == nil)
    fields := fmt.tprintf("%s/fields/fields.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(fields, `(package fields)
(import "kvist:protocols" :refer [Callable extend-type])
(defstruct Row [n: int])
(defstruct Active [])
(def active? (Active))
(defn- read-active [field: Active row: Row] -> bool (> row.n 0))
(extend-type Active Callable (invoke read-active))
(defn- eligible? [row: Row] -> bool (active? row))
(def ordinary (filter eligible?))
(def selected (filter active?))
(def limited (comp selected (take 1)))
(def preview limited)`) == nil)
    for sample in ([][3]string{
        {"f.selected", "f.selected", "expects Row, got int"},
        {"(comp (drop 1) f.preview)", "f.preview", "expects Row, got int"},
        {"(comp (filter f.active?) f.preview)", "f.active?", "expects Row, got int"},
        {"f.ordinary", "f.ordinary", "expects Row but pipeline has int"},
    }) {
        source := fmt.tprintf(`(package main)
(import f "fields")
(defn run [xs: []int] -> int (transduce %s + 0 xs))`, sample[0])
        testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
        result, issue, ok := kvist.compile_path_with_package_artifacts(main)
        defer kvist.compile_error_delete(&issue)
        if ok { kvist.package_emit_result_delete(&result) }
        if !testing.expect(t, !ok && strings.contains(issue.message, sample[2]), issue.message) { continue }
        testing.expect_value(t, issue.source_path, main)
        testing.expect_value(t, issue.span.start, strings.index(source, sample[1]))
        testing.expect_value(t, issue.span.end, strings.index(source, sample[1])+len(sample[1]))
    }
}

@(test)
callable_generated_receivers_are_distinct_across_packages :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-reader-scope-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for pkg, i in ([]string{"left", "right"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, pkg)) == nil) { return }
        source := fmt.tprintf(`(package %s)
(import "kvist:protocols/readers" :refer [defreader])
(defreader Amount amount read-amount)
(defn- read-amount [field: Amount x: int] -> int (+ x %d))`, pkg, i+1)
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/%s/main.kvist", dir, pkg), source) == nil) { return }
    }
    main := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import a "left")
(import b "right")
(defn main [] (println (a.amount 41) (b.amount 41)))`) == nil) { return }
    result, issue, ok := kvist.compile_path_with_package_artifacts(main)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer kvist.package_emit_result_delete(&result)
    for part in ([]string{"a__read_amount(", "a__amount, 41)", "b__read_amount(", "b__amount, 41)"}) {
        testing.expectf(t, strings.contains(result.root.output, part), "%s missing from %s", part, result.root.output)
    }
}
