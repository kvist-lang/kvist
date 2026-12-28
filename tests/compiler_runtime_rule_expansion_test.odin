package tests

import "base:runtime"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
runtime_rule_marks_only_its_complete_initializer :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator

    source :: `(package main)
(defmacro probe [value]
  (let [ty (kvist-intrinsic-scalar-literal-type value)]
    (if ty
      (list 'fn '[x: int] '-> ty value)
      (list 'let (vector 'saved value) '(fn [x: int] -> int saved)))))
(defn run [n: int] -> int
  (let [a (probe (let [v n] v))
        b (probe 3)
        c (let [saved n] (fn [x: int] -> int saved))]
    (a n)))`
    forms, issue, parsed := kvist.read_top_forms(source)
    if !testing.expect(t, parsed, issue.message) { return }
    expanded, _, err, ok := kvist.macroexpand_top_forms(forms[:])
    if !testing.expect(t, ok, err.message) { return }
    run := expanded[len(expanded)-1].form
    bindings := run.items[len(run.items)-1].items[1].items
    if !testing.expect_value(t, len(bindings), 6) { return }
    runtime_rule, static_rule, ordinary := bindings[1], bindings[3], bindings[5]
    testing.expect(t, runtime_rule.local_rule)
    testing.expect_value(t, kvist.decl_head_name(runtime_rule), "let")
    testing.expect(t, !runtime_rule.items[2].local_rule)
    testing.expect(t, static_rule.local_rule)
    testing.expect_value(t, kvist.decl_head_name(static_rule), "fn")
    testing.expect(t, !ordinary.local_rule)
}
