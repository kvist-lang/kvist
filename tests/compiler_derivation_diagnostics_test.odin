package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
derivation_notes_require_member_syntax :: proc(t: ^testing.T) {
    // Ordinary macros keep their existing arity even in an opt-in build.
    ordinary := `(package main)
(defmacro reject [x] (error "bad" x))
(defn check [] -> int (reject 1))`
    output, err, ok := kvist.compile_source(ordinary)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && err.note == nil && strings.contains(err.message, "error expects one argument"), err.message)

    when !kvist.EXPERIMENTAL_DERIVATION { return }
    for pair in ([][2]string{
        {`(error "bad")`, "bad"},
        {`(error "bad" T)`, "error location must come from"},
        {`(error "bad" '[value int])`, "error location must come from"},
        {`(error "bad" (symbol "value"))`, "error location must come from"},
        {`(error "bad" (struct-fields T))`, "error location must come from"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Item [value: int])
(defmacro reject [T f] %s)
(derive reject Item check)`, pair[0])
        code, failure, success := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&failure)
        testing.expect(t, !success && failure.note == nil && strings.contains(failure.message, pair[1]), failure.message)
        testing.expect_value(t, failure.span.start, strings.index(source, "(derive"))
    }
}

@(test)
derivation_notes_track_syntax_through_macro_helpers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    for test in ([][4]string{
        {"(nth (struct-fields T) 1)", "Item", "payload: (map string int)", "field declared here"},
        {"(first (nth (struct-fields T) 1))", "Item", "payload:", "field declared here"},
        {"(nth (nth (struct-fields T) 1) 1)", "Item", "(map string int)", "field declared here"},
        {"(nth (enum-variants T) 1)", "Status", ":Not-Found", "enum variant declared here"},
    }) {
        source := fmt.tprintf("%s(defmacro inspect [T f] (reject %s))", `(package main)
(defstruct Item [id: int
                 payload: (map string int)])
(defenum Status {:OK 200 :Not-Found 404})
(defmacro reject [member] (error "unsupported" member))
`, test[0])
        query := fmt.tprintf("(derive inspect %s check)", test[1])
        _, failure, ok := kvist.macroexpand_eval_source_with_map(source, query)
        defer kvist.compile_error_delete(&failure)
        if !testing.expect(t, !ok && failure.note != nil, failure.message) { continue }
        testing.expect(t, failure.span.source == .Eval)
        testing.expect(t, failure.note.span.source == .File)
        testing.expect_value(t, failure.note.message, test[3])
        span := failure.note.span
        testing.expect_value(t, source[span.start:span.end], test[2])
        line, column, _, _ := kvist.source_position(source, span.start)
        message := kvist.format_eval_compile_error("input.kvist", source, query, failure)
        defer delete(message)
        testing.expect(t, strings.contains(message, "input.kvist:<eval>:1:1:"), message)
        testing.expect(t, strings.contains(message, fmt.tprintf("input.kvist:%d:%d: note: %s", line, column, test[3])), message)
    }
}

@(test)
derivation_member_parse_errors_point_to_the_invalid_declaration :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    source := `(package main)
(defstruct Invalid [name: string
                    name: int])
(defmacro inspect [T f] (struct-fields T))
(derive inspect Invalid validate)`
    code, err, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, !ok && err.note != nil, err.message) { return }
    testing.expect(t, strings.contains(err.message, "duplicate defstruct field"))
    testing.expect_value(t, err.span.start, strings.index(source, "(derive"))
    testing.expect_value(t, err.note.span.start, strings.index(source, "name: int"))
    testing.expect_value(t, err.note.source_line, "                    name: int])")
}
