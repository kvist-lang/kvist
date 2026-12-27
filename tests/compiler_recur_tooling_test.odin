package tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
loop_rewrite_respects_sequential_bindings_and_shadowing :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    aliases := []kvist.Alias_Prefix{{alias = "lib", prefix = "child"}}
    index := kvist.index_rewrite_locals({"seed", "run"})
    for template in ([]bool{false, true}) {
        body := "(loop [seed: int (seed 0) lib (lib.start seed) n lib.size] (recur seed lib (+ n 1)))"
        source := fmt.tprintf("(defn run [] -> int %s)", body)
        if template { source = fmt.tprintf("(defmacro run [] (quasiquote %s))", body) }
        forms, issue, parsed := kvist.read_top_forms(source)
        if !testing.expect(t, parsed, issue.message) { return }
        rewritten, err, ok := kvist.rewrite_package_top_form(forms[0], &index, nil, aliases, "pkg")
        if !testing.expect(t, ok, err.message) { continue }
        loop_form := rewritten.form.items[len(rewritten.form.items)-1]
        if template { loop_form = loop_form.items[1] }
        testing.expect_value(t, kvist.macro_form_text(loop_form),
            "(loop [seed: int (pkg__seed 0) lib (child__start seed) n lib.size] (recur seed lib (+ n 1)))")
    }
}

@(test)
loop_and_recur_can_still_name_ordinary_calls :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    index := kvist.index_rewrite_locals({"loop", "recur"})
    forms, _, parsed := kvist.read_top_forms(`(defn f [] -> int (loop [1 2 3] (recur 4)))
(defn g [loop: (fn [xs: []int n: int] -> int) recur: (fn [n: int] -> int)] -> int
  (loop [1 2 3] (recur 4)))`)
    if !testing.expect(t, parsed) { return }
    for form, i in forms {
        rewritten, err, ok := kvist.rewrite_package_top_form(form, &index, nil, nil, "pkg")
        if !testing.expect(t, ok, err.message) { continue }
        call := rewritten.form.items[len(rewritten.form.items)-1]
        if i == 0 {
            testing.expect_value(t, kvist.macro_form_text(call), "(pkg__loop [1 2 3] (pkg__recur 4))")
        } else {
            testing.expect(t, call.items[0].local_call && call.items[2].items[0].local_call)
            testing.expect_value(t, kvist.macro_form_text(call), "(loop [1 2 3] (recur 4))")
        }
    }
}

@(test)
loop_references_resolve_in_initializer_order :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-loop-refs-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    source := `(package main)
(defn walk [n: int] -> int
  (loop [n (+ n 1) sum n]
    (if (= n 0) sum (recur (- n 1) (+ sum n)))))`
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for query in ([]struct{line, column, count: int, site: string}{
        {2, 13, 1, "main.kvist:3:15"},
        {3, 10, 4, "main.kvist:3:24"},
        {4, 12, 4, "main.kvist:3:24"},
    }) {
        uses, err, ok := kvist.references_path(path, "n", {root = dir, line = query.line, column = query.column})
        defer delete(uses)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect(t, strings.count(uses, "\n") == query.count && strings.contains(uses, query.site), uses)
    }
}

@(test)
loop_generated_bindings_with_shared_spans_see_the_previous_scope :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, parsed := kvist.read_top_forms(`(loop [f (f 1) n (f 2)] (recur f (f n)))`)
    if !testing.expect(t, parsed) { return }
    form := forms[0].form
    for &item in form.items[1].items { item.span = form.span }
    alias := kvist.Alias_Prefix{alias = "lib", prefix = "lib", allow_unqualified_exports = true}
    append(&alias.exports, "f")
    append(&alias.refer_names, "f")
    output, issue, ok := kvist.rewrite_form_symbols(form, nil, {alias}, "")
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, kvist.macro_form_text(output), "(loop [f (lib__f 1) n (f 2)] (recur f (f n)))")
    testing.expect(t, output.items[1].items[3].items[0].local_call)
    testing.expect(t, output.items[2].items[2].items[0].local_call)
}

@(test)
loop_template_restores_interpolated_bindings_before_checking_package_members :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_HYGIENE { return }
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, parsed := kvist.read_top_forms(`(defmacro run [name]
  (quasiquote (loop [(unquote name) 42 n lib.field] (+ lib.field n))))`)
    if !testing.expect(t, parsed) { return }
    index := kvist.index_rewrite_locals({"run"})
    aliases := []kvist.Alias_Prefix{{alias = "lib", prefix = "library", raw_prefix = "library"}}
    definition, err, ok := kvist.rewrite_package_top_form(forms[0], &index, nil, aliases, "pkg")
    if !testing.expect(t, ok, err.message) { return }
    template := definition.form.items[3].items[1]
    for target in ([]string{"lib", "other"}) {
        params := []kvist.Macro_Binding{{name = "name", value = kvist.macro_form_value({kind = .Symbol, text = target})}}
        output, issue, valid := kvist.macro_quasiquote_form(template, nil, params)
        if target == "lib" {
            if !testing.expect(t, valid, issue.message) { return }
            testing.expect_value(t, kvist.macro_form_text(output), "(loop [lib 42 n lib.field] (+ lib.field n))")
        } else {
            testing.expect(t, !valid && strings.contains(issue.message, "member is private or undefined"))
        }
    }
}
