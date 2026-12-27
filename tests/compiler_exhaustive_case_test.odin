package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
exhaustive_case_is_opt_in_and_evaluates_subject_once :: proc(t: ^testing.T) {
    source := `(package main)
(defenum State [Idle In-Progress])
(defn observe [state: State] -> State state)
(defn label [s: State] -> string
  (case (observe s) .Idle "wait" .In-Progress "work"))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    when kvist.EXPERIMENTAL_EXHAUSTIVE_CASE {
        if !testing.expect(t, ok, err.message) { return }
        testing.expect_value(t, strings.count(output, "observe(s)"), 1)
        testing.expect(t, strings.contains(output, "!= .In_Progress"))
        testing.expect(t, strings.contains(output, "invalid enum value in exhaustive case"))
        testing.expect(t, !strings.contains(output, "return nil"))
    } else {
        testing.expect(t, !ok && strings.contains(err.message, "followed by default"), err.message)
        testing.expect_value(t, err.span.start, strings.index(source, "(case "))
    }
}

@(test)
exhaustive_case_diagnostics_preserve_variant_spelling_and_origin :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXHAUSTIVE_CASE { return }
    for example in ([][4]string{
        {"State", ".Done 3", "non-exhaustive case for State, missing .Idle, .In-Progress", "(case "},
        {"State", ".Idle 1 .Done 3", "non-exhaustive case for State, missing .In-Progress", "(case "},
        {"State", ".Idle 1 .Idle 2 .Done 3", "duplicate case variant .Idle for State", ".Idle 2"},
        {"State", ".Other 1 .Done 3", "unknown case variant .Other for State", ".Other"},
        {"State", ".Idle 1 .In_Progress 2 .Done 3", "unknown case variant .In_Progress for State", ".In_Progress"},
        {"State", ".Idle 1 :else 3", "case without a default expects .Variant labels", ":else"},
        {"int", ".Idle 1 .Done 3", "case without a default requires a known Kvist enum", "(case "},
    }) {
        source := fmt.tprintf(`(package main)
(defenum State [Idle In-Progress Done])
(defn value [s: %s] -> int
  (case s %s))`, example[0], example[1])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, example[1]) { continue }
        testing.expect_value(t, err.message, example[2])
        testing.expect_value(t, err.span.start, strings.index(source, example[3]))
    }
}

@(test)
exhaustive_case_handles_one_variant_and_nested_macro_cases :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXHAUSTIVE_CASE { return }
    source := `(package main)
(defenum Single [Only])
(defenum Code {:OK 200 :Not-Found 404})
(defmacro choose [value]
  (quasiquote (case (unquote value) .OK 200 .Not-Found 404)))
(defn status [one: Single, code: Code] -> int
  (case one .Only (choose code)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "!= .Only"))
    testing.expect(t, strings.contains(output, "!= .Not_Found"))
}

@(test)
exhaustive_case_preserves_ordinary_defaults_and_macro_shadowing :: proc(t: ^testing.T) {
    output, err, ok := kvist.compile_source(`(package main)
(defenum State [Idle Done])
(defn check [s: State] -> bool (case s .Done true false))
(defn literal [k: keyword] -> int (case k :else 1 2))`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, !strings.contains(output, "invalid enum value"))
    testing.expect(t, strings.contains(output, `keyword(":else")`))
    shadowed, failure, valid := kvist.compile_source(`(package main)
(defmacro case [value & clauses] 42)
(defn answer [] -> int (case 0 .Unknown 1))`)
    defer delete(shadowed)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, valid && strings.contains(shadowed, "return 42"), failure.message)
}

@(test)
exhaustive_case_requires_distinct_known_discriminants :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXHAUSTIVE_CASE { return }
    for example in ([][2]string{
        {"0x1", ".Ready and .Working share value 1"},
        {"(+ 1 1)", ".Working has no known integer literal value"},
    }) {
        for fallback in ([]string{"", " 0"}) {
            source := fmt.tprintf(`(package main)
(defenum State {{:Ready 1 :Working %s}})
(defn value [s: State] -> int (case s .Ready 1 .Working 2%s))`, example[0], fallback)
            output, err, ok := kvist.compile_source(source)
            defer delete(output)
            defer kvist.compile_error_delete(&err)
            if fallback == "" {
                testing.expect(t, !ok && strings.contains(err.message, example[1]), err.message)
            } else {
                testing.expect(t, ok, err.message)
            }
        }
    }
}
