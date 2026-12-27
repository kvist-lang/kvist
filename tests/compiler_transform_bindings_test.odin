package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
transform_def_reuses_inline_lowering :: proc(t: ^testing.T) {
    declarations :: `(package main)
(def Limit 2)
(defn paid? [x: int] -> bool (> x 1))
(defn twice [x: int] -> int (* x 2))
`
    consumer :: `(defn total [xs: []int] -> int
  (let [Limit 1]
    (transduce `
    tail :: ` + 0 xs)))`
    inline :: declarations + consumer + "(comp (filter paid?) (map twice) (take 2))" + tail
    named :: declarations + `(def copied selected)
(def selected (comp qualifying doubled cap))
(def- qualifying (filter paid?))
(def doubled (map twice))
(def cap (take Limit))
` + consumer + "copied" + tail
    original, issue, compiled := kvist.compile_source(inline)
    defer delete(original)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, compiled, issue.message) { return }
    output, err, ok := kvist.compile_source(named)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, output, original)
}

@(test)
transform_def_respects_ordinary_calls_and_type_aliases :: proc(t: ^testing.T) {
    source := `(package main)
(def Box (distinct int))
(def chosen (comp 3))
(def offset (take 3))
(defn comp [x: int] -> int (+ x 1))
(defn take [x: int] -> int (* 2 x))
(defn get [] -> int (+ chosen offset))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for text in ([]string{"Box :: distinct int", "comp(3)", "take(3)"}) {
        testing.expect(t, strings.contains(output, text), output)
    }
}

@(test)
transform_def_rejects_dynamic_limits_even_through_named_steps :: proc(t: ^testing.T) {
    for source in ([]string{
        "(package main)\n(defn quota [] -> int 2)\n(def top (take (quota)))",
        "(package main)\n(defvar limit: int 1)\n(def- later (comp (drop limit)))",
        "(package main)\n(defn quota [] -> int 2)\n(deftransform per-use (take (quota)))\n(def top (comp per-use))",
    }) {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "requires a static limit"), err.message)
        testing.expect(t, strings.contains(err.message, "deftransform"), err.message)
        limit := "(quota)" if strings.contains(source, "(quota)") else "limit"
        testing.expect_value(t, err.span.start, strings.last_index(source, limit))
    }
    original :: `(package main)
(defn quota [] -> int 2)
(deftransform per-use (take (quota)))
(defn total [xs: []int] -> int (transduce per-use + 0 xs))`
    output, err, ok := kvist.compile_source(original)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, ":= quota()"), output)
}

@(test)
transform_def_symbols_preserve_docs_and_visibility :: proc(t: ^testing.T) {
    source := `(package main)
(def- cap "First two" (take 2))
(def pick (comp cap))
(deftransform skip (drop 1))
(def ordinary 5)`
    output, err, ok := kvist.symbols_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for text in ([]string{"transform\tcap\t2\t7\tprivate\t\tFirst two", "transform\tpick\t", "transform\tskip\t", "const\tordinary\t"}) {
        testing.expect(t, strings.contains(output, text), output)
    }
}

@(test)
transform_def_eval_and_repl_need_no_storage_slot :: proc(t: ^testing.T) {
    definition :: "(def repl-pick (take 2))"
    output, err, ok := kvist.compile_eval_source("(package main)", definition)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, !strings.contains(output, "repl_pick :"), output)
    for expr, i in ([]string{definition, "(transduce repl-pick + 0 ([]int [1 2 3]))"}) {
        result, issue, compiled := kvist.compile_eval_path_with_map(
            "examples/collections/higher-order.kvist", expr,
            repl_generation = true,
            repl_session_source = definition if i == 1 else "",
        )
        defer delete(result.output)
        defer kvist.compile_error_delete(&issue)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expect(t, compiled, issue.message) { continue }
        testing.expect(t, !strings.contains(result.output, "repl_pick :"))
        if i == 1 { testing.expect(t, strings.contains(result.output, "kvist_xform_")) }
    }
}
