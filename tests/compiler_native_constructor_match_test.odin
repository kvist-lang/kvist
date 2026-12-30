package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
native_match_preserves_private_members_and_import_edits :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-pattern-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    model := fmt.tprintf("%s/model/model.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    for part in ([]string{"model", "cache"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, part)) == nil) { return }
    }
    if !testing.expect(t, os.write_entire_file_from_string(model, `(package model)
(defstruct- Hidden [n: int])
(def Secret Hidden)
(defstruct Entry [secret: Hidden value: int])
(defunion Result [hidden: Hidden indirect: Secret visible: Entry])
(def Answer Result)
(defn own [x: Result] -> int
  (match x (Result :hidden (Hidden :n n)) n _ -1))`) == nil) { return }
    source :: `(package main)
(import m "model")
(defn read [x: m.Answer] -> int
  (match x (m.Answer :visible (m.Entry :secret _ :value n)) n _ 0))`
    for i in 0..<2 {
        text := source if i == 0 else source + "\n;; keep the import snapshot"
        if !testing.expect(t, os.write_entire_file_from_string(path, text) == nil) { return }
        profile: kvist.Compile_Profile
        inputs := [?]kvist.Import_Fingerprint{{model, 12}}
        cached, issue, ok := kvist.compile_path_with_package_artifacts(
            path, &profile, cache, imports_key = "pattern", import_inputs = inputs[:],
        )
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&cached)
        testing.expect_value(t, profile.imports_reused, i != 0)
        testing.expect(t, strings.contains(cached.root.output, ".value"), cached.root.output)
    }
    for pattern in ([]string{
        "(m.Answer :hidden _)", "(m.Answer :indirect n)",
        "(m.Answer :visible (m.Entry :secret x))",
    }) {
        query := fmt.tprintf("(match v %s 1 _ 0)", pattern)
        _, issue, ok := kvist.macroexpand_eval_path_with_map(path, query)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "member type is private or unavailable"), issue.message)
        if testing.expect(t, issue.note != nil, query) {
            testing.expect_value(t, issue.note.source_path, model)
        }
    }
    query :: "(match v (m.Answer :visible (m.Entry :value n)) n _ 0)"
    expanded, issue, valid := kvist.macroexpand_eval_source_with_map(source, query, path)
    defer kvist.compile_error_delete(&issue)
    defer delete(expanded.output)
    defer kvist.source_map_slice_delete(expanded.source_map)
    testing.expect(t, valid && strings.contains(expanded.output, "type-case"), issue.message)
}

@(test)
native_match_uses_private_planner_and_bounded_diagnostics :: proc(t: ^testing.T) {
    model :: `(package main)
(defmacro- expand-cases [a b c] (error "caller helper"))
(defmacro- field-row [r k rows] (error "caller field"))
(defstruct Item [live: bool score: int])
(defunion Event [record: Item tick: int])
`
    for sample in ([]struct{patterns, label, site: string}{
        {"(Event :bad _) 0", "unknown Event variant", ":bad"},
        {"(Event :tick .Bad) 0", "expected int pattern", ".Bad"},
        {"(Event :record (Item :score n :live n)) 0", "duplicate capture", "n"},
        {"(Event :record (Item :live true)) 1 (Event :record (Item :live false)) 2 (Event :record _) 3",
         "unreachable arm", "(Event :record _)"},
    }) {
        src := fmt.tprintf("%s(defn probe [x: Event] -> int (match x %s _ -1))", model, sample.patterns)
        output, issue, ok := kvist.compile_source(src)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, !ok && strings.contains(issue.message, sample.label), issue.message) { continue }
        testing.expect_value(t, src[issue.span.start:issue.span.end], sample.site)
        testing.expect(t, !strings.contains(issue.message, "expanding macro"), issue.message)
    }
}

@(test)
native_match_checks_the_subject_before_switching :: proc(t: ^testing.T) {
    for ty in ([]string{"Reply", "Alias", "Other", "int", "$T"}) {
        source := fmt.tprintf(`(package main)
(defunion Reply [value: int failure: string])
(def Alias Reply)
(defunion Other [value: int failure: string])
(defn classify [x: %s] -> int
  (match x (Reply :value n) n _ 0))`, ty)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if ty == "int" || ty == "Other" {
            if !testing.expect(t, !ok, output) { continue }
            testing.expect_value(t, issue.message, fmt.tprintf("match expects a subject of type Reply, got %s", ty))
            testing.expect_value(t, source[issue.span.start:issue.span.end], "(match x (Reply :value n) n _ 0)")
            continue
        }
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.contains(output, "when (type_of("), ty == "$T")
        testing.expect(t, strings.contains(output, "#partial switch"), output)
        testing.expect(t, !strings.contains(output, "__kvist_match_type"), output)
    }
}
