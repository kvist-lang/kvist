package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
generated_package_procedures_follow_the_invocation_scope :: proc(t: ^testing.T) {
    dir, issue := os.make_directory_temp("", "kvist-generated-members-*", context.allocator)
    if !testing.expect(t, issue == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"generator", "left", "right"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    for file in ([][2]string{
        {"generator/defs.kvist", `(package generator)
(defmacro- emit [target scale]
  (forms
    (quasiquote (defn- adjust [x: int] -> int (* x (unquote scale))))
    (quasiquote (defn (unquote target) [x: int] -> int (adjust x)))))
(defmacro install [label scale]
  (let [target (symbol (str "apply-" (name label)))]
    (quasiquote (emit (unquote target) (unquote scale)))))`},
        {"left/defs.kvist", `(package left)
(import g "../generator")
(g.install rule 2)`},
        {"left/sibling.kvist", `(package left)
(defn forward [n: int] -> int (apply-rule n))
(defn shadow [apply-rule: int] -> int apply-rule)`},
        {"right/defs.kvist", `(package right)
(import "../generator" :as gen :refer [install])
(install rule 4)`},
        {"main.kvist", `(package main)
(import "left" :as l :refer [apply-rule])
(import r "right")
(defn main []
  (println (l.forward 1) (apply-rule 2) (r.apply-rule 3) (l.shadow 8)))`},
    }) {
        path := fmt.tprintf("%s/%s", dir, file[0])
        if !testing.expect(t, os.write_entire_file_from_string(path, file[1]) == nil) { return }
    }
    output, err, ok := kvist.compile_path(fmt.tprintf("%s/main.kvist", dir))
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for part in ([]string{
        "l__adjust :: proc(", "r__adjust :: proc(",
        "return l__adjust(x)", "return r__adjust(x)",
        "return l__apply_rule(n)", "return apply_rule",
        "l__apply_rule(2)", "r__apply_rule(3)",
    }) { testing.expect(t, strings.contains(output, part), part) }
}

@(test)
generated_package_procedures_validate_visibility_after_expansion :: proc(t: ^testing.T) {
    dir, issue := os.make_directory_temp("", "kvist-generated-visibility-*", context.allocator)
    if !testing.expect(t, issue == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    lib := fmt.tprintf("%s/lib/lib.kvist", dir)
    declarations :: `(package lib)
(defmacro- install [target]
  (quasiquote (defn- (unquote target) [] -> int 7)))
(install secret)`
    if !testing.expect(t, os.write_entire_file_from_string(lib, declarations) == nil) { return }
    path := fmt.aprintf("%s/main.kvist", dir)
    defer delete(path)
    for name in ([]string{"secret", "missing"}) {
        for qualifier in ([]string{"l.", ""}) {
            source := fmt.aprintf("(package main)\n(import \"lib\" :as l :refer [%s])\n(defn main [] (%s%s))", name, qualifier, name)
            defer delete(source)
            if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
            output, err, ok := kvist.compile_path(path)
            defer delete(output)
            defer kvist.compile_error_delete(&err)
            testing.expect(t, !ok, source)
            testing.expect_value(t, err.source_path, path)
            testing.expect_value(t, err.span.start, strings.last_index(source, "[] (")+4)
            testing.expect_value(t, err.message, fmt.tprintf("source package member is private or undefined: l.%s", name))
        }
    }
}

@(test)
generated_package_constants_bind_in_the_invoking_package :: proc(t: ^testing.T) {
    dir, issue := os.make_directory_temp("", "kvist-generated-constants-*", context.allocator)
    if !testing.expect(t, issue == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"lib", "app", "other"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    for file in ([][2]string{
        {"lib/lib.kvist", `(package lib)
(defstruct Field [id: int ident: string])
(defmacro attribute [key id]
  (quasiquote (def (unquote key) (Field (unquote id) "rank"))))
(defmacro declare [key value]
  (let [at (symbol (str (name key) "-at"))]
    (forms
      (quasiquote (def- offset (unquote value)))
      (quasiquote (def (unquote key) offset))
      (quasiquote (defn (unquote at) [id: int] -> int (+ id (unquote key)))))))`},
        {"app/app.kvist", `(package app)
(import g "../lib")
(g.declare rank 7)
(g.attribute field 7)
(def sort-id field.id)`},
        {"other/app.kvist", `(package other)
(import g "../lib")
(g.declare rank 9)`},
        {"app/tools.kvist", `(package app)
(def limit: int rank)
(defn field-id [] -> int field.id)
(defn local [field: int] -> int field)
(defvar initial: int rank)
(defn shadow [rank: int] -> int rank)`},
    }) {
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/%s", dir, file[0]), file[1]) == nil) { return }
    }
    path := fmt.aprintf("%s/main.kvist", dir)
    defer delete(path)
    for use in ([]string{"a.rank (a.rank-at 8) b.rank (b.rank-at 8) a.limit a.initial (a.shadow 2) a.field a.sort-id (a.field-id)", "(a.rank-at 8)", "a.offset"}) {
        source := fmt.tprintf("(package main)\n(import a \"app\")\n(import b \"other\")\n(defn main [] (println %s))", use)
        if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
        output, err, ok := kvist.compile_path(path)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if use == "a.offset" {
            testing.expect(t, !ok && err.message == "source package member is private or undefined: a.offset", err.message)
            testing.expect_value(t, err.source_path, path)
            testing.expect_value(t, err.span.start, strings.index(source, "a.offset"))
            continue
        }
        if !testing.expect(t, ok, err.message) { continue }
        for part in ([]string{
            "a__rank :: a__offset", "b__rank :: b__offset", "a__rank_at(8)",
            "return (id) + (a__rank)", "return (id) + (b__rank)", "return rank",
            "a__limit: int : a__rank", "a__initial: int = a__rank",
            "a__sort_id :: a__field.id", "return a__field.id", "return field",
        }) {
            testing.expectf(t, strings.contains(output, part), "%s missing from %s", part, output)
        }
    }
}

@(test)
generated_binding_fields_follow_nested_constructors_and_cache_edits :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-generated-field-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"fields", "accounts", "cache"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    entry := fmt.tprintf("%s/main.kvist", dir)
    model := fmt.tprintf("%s/fields/fields.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    accounts := fmt.tprintf("%s/accounts/accounts.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(accounts, `(package accounts)
(import f "../fields")
(f.defref owner 3)`) == nil) { return }
    for field, i in ([]string{"key", "key", "tag", "tag", "key"}) {
        schema := fmt.tprintf(`(package fields)
(defstruct Link [%s: int])
(defmacro attr [id] (quasiquote (Link (unquote id))))
(defmacro defref [binding id]
  (let [key (symbol (str (name binding) "-attr"))]
    (forms
      (quasiquote (def (unquote key) (attr (unquote id))))
      (quasiquote (def- hidden (attr (unquote id)))))))`, field)
        if !testing.expect(t, os.write_entire_file_from_string(model, schema) == nil) { return }
        for path in ([]string{"owner-attr.key", "hidden.key", "owner-attr.unknown"}) {
            source := fmt.tprintf(`(package main)
(import a "./accounts")
(defn read [key: int] -> int key)
(defn main [] (println (read a.%s)))`, path)
            if !testing.expect(t, os.write_entire_file_from_string(entry, source) == nil) { return }
            flat, issue, valid := kvist.compile_path(entry)
            defer delete(flat)
            defer kvist.compile_error_delete(&issue)
            graph, failure, ok := kvist.compile_path_with_package_artifacts(entry, cache_dir = cache)
            defer kvist.package_emit_result_delete(&graph)
            defer kvist.compile_error_delete(&failure)
            if field != "key" || path != "owner-attr.key" {
                message := fmt.tprintf("source package member is private or undefined: a.%s", path)
                testing.expect(t, !valid && issue.message == message, issue.message)
                testing.expect(t, !ok && failure.message == message, failure.message)
                testing.expect_value(t, failure.span.start, strings.index(source, fmt.tprintf("a.%s", path)))
                continue
            }
            if !testing.expect(t, valid, issue.message) || !testing.expect(t, ok, failure.message) { return }
            if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
            testing.expect(t, strings.contains(flat, "read(a__owner_attr.key)"), flat)
            testing.expect(t, strings.contains(graph.root.output, ".a__owner_attr.key)"), graph.root.output)
        }
    }
}

@(test)
generated_package_names_use_the_callers_spelling_and_scope :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-generated-names-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"gen", "lib"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    for file in ([][2]string{
        {"gen/gen.kvist", `(package gen)
(defmacro install [prefix type]
  (let [bind (symbol (str "bind-" (name prefix)))
        view (symbol (str (name type) "View"))]
    (forms (quasiquote (defn (unquote bind) [] -> int 42))
           (quasiquote (defstruct- Private [value: int]))
           (quasiquote (defstruct (unquote view) [row: (unquote type)])))))`},
        {"lib/schema.kvist", `(package lib)
(import g "../gen")
(defstruct Invoice [value: int])
(g.install invoice Invoice)
(defn invoice [] -> int (bind-invoice))`},
        {"lib/client.kvist", `(package lib)
(defstruct Page [item: InvoiceView])
(defn- hidden [] -> Private (Private 0))
(defn preview [] -> InvoiceView (InvoiceView (Invoice (invoice))))`},
    }) {
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/%s", dir, file[0]), file[1]) == nil) { return }
    }
    main := fmt.tprintf("%s/main.kvist", dir)
    for name in ([]string{"InvoiceView", "Private"}) {
        source := fmt.tprintf(`(package main)
(import b "lib")
(defn main [] (println (b.preview) (b.%s (b.Invoice 1))))`, name)
        if !testing.expect(t, os.write_entire_file_from_string(main, source) == nil) { return }
        output, issue, ok := kvist.compile_path(main)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if name == "Private" {
            testing.expect(t, !ok && issue.message == "source package member is private or undefined: b.Private", issue.message)
            continue
        }
        if !testing.expect(t, ok, issue.message) { return }
        for part in ([]string{
            "b__bind_invoice :: proc(", "return b__bind_invoice()",
            "b__InvoiceView :: struct", "row: b__Invoice", "item: b__InvoiceView",
            "-> b__Private", "-> b__InvoiceView", "return b__InvoiceView{b__Invoice{b__invoice()}}",
            "b__InvoiceView{b__Invoice{1}}",
        }) { testing.expectf(t, strings.contains(output, part), "%s missing from %s", part, output) }
    }
}
