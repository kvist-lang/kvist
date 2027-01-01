package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
qualified_binding_fields_follow_package_exports_and_edits :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-binding-fields-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"billing", "values", "cache"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    cache := fmt.tprintf("%s/cache", dir)
    entry := fmt.tprintf("%s/main.kvist", dir)
    types := fmt.tprintf("%s/billing/types.kvist", dir)
    values := fmt.tprintf("%s/values/values.kvist", dir)
    lib := fmt.tprintf("%s/billing/billing.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(values, `(package values)
(defstruct Number [id: int])`) == nil)
    testing.expect(t, os.write_entire_file_from_string(lib, `(package billing)
(import v "../values")
(def terms (Days (v.Number 6)))
(def- secret (Days (v.Number 9)))
(defvar current: Days)
(defstruct Holder [terms: Days])`) == nil)

    prefix :: `(package main)
(import b "./billing")
(import v "./values")
`
    source :: prefix + `(defn read [] -> v.Number b.terms.key)
(defn current [] -> v.Number b.current.key)
(defn shadow [b: b.Holder] -> v.Number b.terms.key)
(defn main [] (println (read)))`
    testing.expect(t, os.write_entire_file_from_string(entry, source) == nil)
    for field, i in ([]string{"key", "key", "tag", "tag", "key"}) {
        model := fmt.tprintf(`(package billing)
(import v "../values")
(defstruct Days [%s: v.Number])`, field)
        testing.expect(t, os.write_entire_file_from_string(types, model) == nil)
        flat, issue, valid := kvist.compile_path(entry)
        defer delete(flat)
        defer kvist.compile_error_delete(&issue)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(entry, cache_dir = cache)
        defer kvist.package_emit_result_delete(&graph)
        defer kvist.compile_error_delete(&failure)
        if field != "key" {
            message :: "source package member is private or undefined: b.terms.key"
            testing.expect(t, !valid && issue.message == message, issue.message)
            testing.expect(t, !ok && failure.message == message, failure.message)
            continue
        }
        if !testing.expect(t, valid, issue.message) || !testing.expect(t, ok, failure.message) { return }
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        for binding in ([]string{"terms", "current"}) {
            testing.expect(t, strings.contains(flat, fmt.tprintf("return b__%s.key", binding)), flat)
            testing.expect(t, strings.contains(graph.root.output, fmt.tprintf(".b__%s.key", binding)), graph.root.output)
        }
        testing.expect(t, strings.contains(flat, "return b.terms.key"), flat)
        testing.expect(t, strings.contains(graph.root.output, "return b.terms.key"), graph.root.output)
    }
    for member in ([]string{"secret.key", "terms.tag", "missing.key", "Days.key", "terms.v", "v.Number"}) {
        bad := fmt.tprintf("%s(defn bad [] (println b.%s))", prefix, member)
        testing.expect(t, os.write_entire_file_from_string(entry, bad) == nil)
        flat, issue, ok := kvist.compile_path(entry)
        defer delete(flat)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok, member)
        testing.expect_value(t, issue.message, fmt.tprintf("source package member is private or undefined: b.%s", member))
    }
}

@(test)
local_binding_fields_keep_their_package_prefix :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-local-binding-fields-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"values", "fields", "accounts"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    for source in ([][2]string{
        {"values/values.kvist", `(package values)
(defstruct Text [id: int])
(defn unique [key: Text] -> int key.id)`},
        {"fields/fields.kvist", `(package fields)
(import v "../values")
(defstruct Text [key: v.Text name: string])`},
        {"accounts/accounts.kvist", `(package accounts)
(import v "../values")
(import f "../fields")
(def org-number (f.Text (v.Text 2) "account/org-number"))
(def unique-org (v.unique org-number.key))
(defn local [org-number: f.Text] -> int (v.unique org-number.key))
(defn other [x: f.Text] -> int (let [org-number x] (v.unique org-number.key)))`},
        {"main.kvist", `(package main)
(import a "./accounts")
(defn main [] (println a.unique-org (a.local a.org-number) (a.other a.org-number)))`},
    }) {
        path := fmt.tprintf("%s/%s", dir, source[0])
        testing.expect(t, os.write_entire_file_from_string(path, source[1]) == nil)
    }
    entry := fmt.tprintf("%s/main.kvist", dir)
    output, issue, valid := kvist.compile_path(entry)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, valid, issue.message) { return }
    graph, failure, ok := kvist.compile_path_with_package_artifacts(entry)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, ok, failure.message) { return }
    defer kvist.package_emit_result_delete(&graph)
    packaged := ""
    for artifact in graph.artifacts {
        if strings.contains(artifact.output, "a__unique_org =") { packaged = artifact.output }
    }
    for code in ([]string{output, packaged}) {
        testing.expect_value(t, strings.count(code, "__unique(a__org_number.key)"), 1)
        testing.expect_value(t, strings.count(code, "__unique(org_number.key)"), 2)
    }
}

@(test)
imported_record_fields_resolve_after_initializer_expansion :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-expanded-fields-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"values", "fields", "billing", "cache"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    cache := fmt.tprintf("%s/cache", dir)
    entry := fmt.tprintf("%s/main.kvist", dir)
    model := fmt.tprintf("%s/fields/fields.kvist", dir)
    for source in ([][2]string{
        {"values/values.kvist", `(package values)
(defstruct Text [id: int])
(defn- read-text [x: Text] -> int x.id)
(defn- read-int [x: int] -> int x)
(def read (overload read-text read-int))`},
        {"billing/billing.kvist", `(package billing)
(import f "../fields")
(import v "../values")
(def terms (f.attr 6))
(def direct (f.Text (v.Text 7)))
(defvar current: f.Text)
(def- hidden (f.attr 8))`},
    }) {
        path := fmt.tprintf("%s/%s", dir, source[0])
        testing.expect(t, os.write_entire_file_from_string(path, source[1]) == nil)
    }
    prefix :: `(package main)
(import v "./values")
(import b "./billing")
`
    source :: prefix + `(defn main [] (println (v.read b.terms.key) (v.read b.direct.key) (v.read b.current.key)))`
    testing.expect(t, os.write_entire_file_from_string(entry, source) == nil)
    for field, i in ([]string{"key", "key", "tag", "tag", "key"}) {
        schema := fmt.tprintf(`(package fields)
(import v "../values")
(defstruct Text [%s: v.Text])
(defmacro attr [id] ` + "`" + `(Text (v.Text ~id)))`, field)
        testing.expect(t, os.write_entire_file_from_string(model, schema) == nil)
        flat, issue, valid := kvist.compile_path(entry)
        defer delete(flat)
        defer kvist.compile_error_delete(&issue)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(entry, cache_dir = cache)
        defer kvist.package_emit_result_delete(&graph)
        defer kvist.compile_error_delete(&failure)
        if field != "key" {
            message :: "source package member is private or undefined: b.terms.key"
            testing.expect(t, !valid && issue.message == message, issue.message)
            testing.expect(t, !ok && failure.message == message, failure.message)
            continue
        }
        if !testing.expect(t, valid, issue.message) || !testing.expect(t, ok, failure.message) { return }
        if i == 1 { testing.expect(t, graph.packages_reused >= 3) }
        for binding in ([]string{"terms", "direct", "current"}) {
            testing.expect(t, strings.contains(flat, fmt.tprintf("v__read(b__%s.key)", binding)), flat)
            testing.expect(t, strings.contains(graph.root.output, fmt.tprintf(".b__%s.key)", binding)), graph.root.output)
        }
    }
    for member in ([]string{"hidden.key", "terms.id", "terms.key.id", "direct.typo"}) {
        bad := fmt.tprintf("%s(defn main [] (println b.%s))", prefix, member)
        testing.expect(t, os.write_entire_file_from_string(entry, bad) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(entry, cache_dir = cache)
        defer kvist.package_emit_result_delete(&graph)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok, member)
        testing.expect_value(t, issue.message, fmt.tprintf("source package member is private or undefined: b.%s", member))
    }
}

@(test)
imported_for_bindings_shadow_package_declarations_only_in_the_body :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-for-shadow-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/p", dir)) == nil) { return }
    entry := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/p/p.kvist", dir), `(package p)
(defmacro change [x] x)
(def row-index 17)
(defstruct Row [id: int])
(defn show []
  (let [out ([]Row [(Row 42)])]
    (for [change row-index (change out)] (println change.id row-index))
    (println (change row-index))))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(entry, `(package main)
(import p "p")
(defn main [] (p.show))`) == nil)
    output, issue, ok := kvist.compile_path(entry)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "for change, row_index in out {"), output)
    testing.expect(t, strings.contains(output, "fmt.println(change.id, row_index)"), output)
    testing.expect(t, strings.contains(output, "fmt.println(p__row_index)"), output)
}
