package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
build_string_helpers_use_the_import_and_preserve_bytes :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    source := `(package main)
(import "core:strings" :as text)
(defstruct Row [x: int])
(defn part "Select the bytes after the first colon." [s: string] -> string
  (let [i (text.index s ":")]
    (if (and (>= i 0) (text.has_prefix s "id") (text.has_suffix s "!"))
      (slice s (+ i 1) (- (count s) 1))
      s)))
(defn position [s: string, key: string] -> int
  (if (text.contains s key) (text.last_index s key) -1))
(defmacro pick [T f key]
  (let [v (build-call part key)]
    (quasiquote (defn (unquote f) [] -> string (unquote v)))))
(defmacro search [T f key needle]
  (let [v (build-call position key needle)]
    (quasiquote (defn (unquote f) [] -> int (unquote v)))))
`
    examples := [][2]string{
        {`(derive pick Row value "id:Ås!")`, `(defn value [] -> string "Ås")`},
        {`(derive pick Row value "id:!")`, `(defn value [] -> string "")`},
        {`(derive pick Row value "plain")`, `(defn value [] -> string "plain")`},
        {`(derive search Row value "øføf" "f")`, "(defn value [] -> int 5)"},
        {`(derive search Row value "øf" "")`, "(defn value [] -> int 3)"},
        {`(derive search Row value "øf" "x")`, "(defn value [] -> int -1)"},
    }
    for example in examples {
        result, err, ok := kvist.macroexpand_eval_source_with_map(source, example[0])
        defer kvist.compile_error_delete(&err)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        if testing.expect(t, ok, err.message) {
            testing.expect_value(t, strings.trim_space(result.output), example[1])
        }
    }
}

@(test)
build_string_operations_reject_wrong_imports_types_and_bounds :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    for example in ([][2]string{
        {"", "(if (text.has_prefix s \"k\") s s)"},
        {`(import text "core:fmt")`, "(if (text.has_prefix s \"k\") s s)"},
        {`(import text "core:strings")`, "(let [text s] (if (text.contains s s) s s))"},
        {`(import text "core:strings")`, "(if true s (text.clone s))"},
        {`(import text "core:strings")`, "(if (text.has_suffix s 1) s s)"},
        {"", "(if true s (slice s false 1))"},
        {"", "(if true s (odin-call \"cap\" s))"},
        {"", "(if (= (count 1) 0) s s)"},
    }) {
        check_build_label(t, fmt.tprintf("(defn wire [s: string] -> string %s)", example[1]),
                          "build-call requires a pure scalar", false, imports = example[0])
    }
    for bounds in ([]string{"-1", "8", "2 1", "0 8"}) {
        check_build_label(t, fmt.tprintf("(defn wire [s: string] -> string (slice s %s))", bounds),
                          "string slice out of bounds", false)
    }
    check_build_label(t, "(defn wire [s: string] -> string (if (empty? s) (slice s 10) (slice s 5)))", "return \"id\"")
}

@(test)
build_string_conversions_keep_views_until_the_result_is_copied :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    imports :: "(import text \"core:strings\")\n"
    check_build_label(t, `
(defn strip [s: string] -> string
  (text.trim_right_space (text.trim_left_space s)))
(defn wire [s: string] -> string
  (let [first (strip (text.to_lower "  ÆØÅ  "))
        second (strip (text.to_upper s))]
    (if (and (text.equal_fold first "ÆøÅ") (= second "USER-ID"))
      (text.to_lower (slice first 2))
      (text.to_upper second))))
`, "return \"øå\"", imports = imports)
    check_build_label(t, `(defn wire [s: string] -> string
  (slice (text.to_upper s) 10))`, "string slice out of bounds", false, imports)
    for body in ([]string{
        "(text.to_lower s s)", "(text.to_upper 1)", "(text.trim_space true)",
        "(if (text.equal_fold s false) s s)", "(text.to_lower s context.allocator)",
        "(let [text s] (text.to_upper s))",
    }) {
        check_build_label(t, fmt.tprintf("(defn wire [s: string] -> string (if true s %s))", body),
                          "build-call requires a pure scalar", false, imports)
    }
    check_build_label(t, "(defn wire [s: string] -> string (text.to_lower s))",
                      "unsupported call", false, "(import text \"core:fmt\")\n")
}

@(test)
build_string_conversion_charges_utf8_size_across_nested_calls :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    storage: kvist.Build_String_Storage
    defer kvist.build_string_storage_delete(&storage)
    // Odin's Unicode tables differ by version. August and September
    // widen ß, December widens ɑ. Dotless ı narrows on all three.
    for input in ([]string{"ß", "ɑ", "ı"}) {
        reference, err := strings.to_upper(input)
        if !testing.expect(t, err == nil) { return }
        defer delete(reference)
        charge := max(len(input), len(reference))
        trial := kvist.Build_String_Storage{bytes = kvist.BUILD_MAX_CASE_BYTES - charge + 1}
        defer kvist.build_string_storage_delete(&trial)
        before := trial.bytes
        _, failure := kvist.build_convert_case(&trial, .Upper, input)
        testing.expect(t, strings.contains(failure, "1 MiB") && len(trial.buffers) == 0)
        testing.expect_value(t, trial.bytes, before)
        trial.bytes -= 1
        exact, issue := kvist.build_convert_case(&trial, .Upper, input)
        testing.expect(t, issue == "" && exact.text == reference)
        testing.expect_value(t, trial.bytes, kvist.BUILD_MAX_CASE_BYTES)
    }
    storage.bytes = kvist.BUILD_MAX_CASE_BYTES - 2
    value, error := kvist.build_convert_case(&storage, .Upper, "ab")
    testing.expect(t, error == "" && value.text == "AB" && storage.bytes == kvist.BUILD_MAX_CASE_BYTES)
    _, again := kvist.build_convert_case(&storage, .Lower, "A")
    testing.expect(t, again != "")
    empty, empty_error := kvist.build_convert_case(&storage, .Upper, "")
    testing.expect(t, empty_error == "" && empty.text == "")
    // Repeated invocations share a plan, but each live output needs storage.
    source := strings.repeat("a", kvist.BUILD_MAX_CASE_BYTES/2 + 1)
    defer delete(source)
    check_build_label(t, fmt.tprintf(`
(defn down [s: string] -> string (text.to_lower s))
(defn wire [s: string] -> string (down (down "%s")))
`, source), "1 MiB", false, "(import text \"core:strings\")\n")
}
