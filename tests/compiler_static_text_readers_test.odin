package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

STATIC_TEXT_READERS :: `(package main)
(import strings "core:strings")
(defn left [a: string b: string hit: bool] -> [v: string ok: bool] (return a hit))
(defn right [a: string b: string hit: bool] -> [v: string ok: bool] (return b hit))
(defn fixed [a: string b: string hit: bool] -> [v: string ok: bool] (return "constant" hit))
(defn f [a: string b: string hit: bool] -> [v: string ok: bool] (return b hit))
(defn relay [$f: (fn [a: string b: string hit: bool] -> [v: string ok: bool])
             a: string b: string hit: bool other: string] -> string
  (or-else (f a b hit) other))
(defn pass [$reader: (fn [a: string b: string hit: bool] -> [v: string ok: bool])
            a: string b: string hit: bool other: string] -> string
  (let [v (relay reader b a hit other)] v))
(defn choose [a: string b: string hit: bool] -> string
  (if hit (relay right a b hit "") (relay left a b hit "")))
`

// Compile only. A warning must point to the use of v after the delete.
@(test)
static_text_readers_follow_selected_body_and_fallback :: proc(t: ^testing.T) {
    for sample in ([]struct{expr: string, warnings: int}{
        {`(relay left s "x" true "")`, 1},
        {`(relay right s "x" true "")`, 0},
        {`(relay fixed s s true "")`, 0},
        {`(relay right "x" s true "")`, 1},
        {`(relay left "x" "y" false s)`, 1},
        {`(pass right s "x" true "")`, 1},
        {`(pass left s "x" true "")`, 0},
        {`(pass fixed "x" "y" false s)`, 1},
        // Same relay, result slot and parameter mask, different readers.
        {`(choose s "x" false)`, 1},
        {`(choose "x" s true)`, 1},
    }) {
        source := fmt.tprintf(`%s(defn main [] (let [s (strings.clone "abc") v %s] (delete s) (println v)))`, STATIC_TEXT_READERS, sample.expr)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok && len(result.warnings) == sample.warnings, "%s %s %v", sample.expr, issue.message, result.warnings) { continue }
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[warning.span.start:warning.span.end], "v")
            testing.expect(t, strings.contains(warning.message, "`s`"), warning.message)
        }
    }
}

@(test)
static_text_readers_respect_shadowing_and_copies :: proc(t: ^testing.T) {
    source :: STATIC_TEXT_READERS + `
(defn shadow [$f: (fn [a: string b: string hit: bool] -> [v: string ok: bool])
              a: string b: string hit: bool other: string] -> string
  (let [f right] (or-else (f a b hit) other)))
(defn unknown [$left: (fn [a: string b: string hit: bool] -> [v: string ok: bool])]
  (let [s (strings.clone "abc") v (relay left s "x" true "")]
    (delete s)
    (println v)))
(defn copy [hit: bool] -> string
  (let [s (strings.clone "abc") :defer fallback (strings.clone "miss") :defer
        v (pass right s "x" hit fallback)]
    (strings.clone v)))
(defn main []
  (unknown right)
  (let [s (strings.clone "abc") v (shadow left s "x" true "")
        a (copy true) :defer b (copy false) :defer]
    (delete s)
    (println v a b)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expectf(t, len(result.warnings) == 0, "%v", result.warnings)
    testing.expect(t, !strings.contains(result.output, "delete(v)"))
}

@(test)
static_text_readers_reject_discarded_owners :: proc(t: ^testing.T) {
    header :: STATIC_TEXT_READERS + `
(defn fresh [a: string b: string hit: bool] -> [v: string ok: bool]
  (return (strings.clone a) hit))
(defn mixed [a: string b: string hit: bool] -> [v: string ok: bool]
  (return (if hit b (strings.clone a)) hit))
(defn ignore [$f: (fn [a: string b: string hit: bool] -> [v: string ok: bool])
              a: string b: string hit: bool other: string] -> string
  (let [f right] (or-else (f a b hit) other)))
`
    for sample in ([]struct{wrapper, reader: string, valid: bool}{
        {"relay", "fresh", false},
        {"pass", "fresh", false},
        {"relay", "mixed", false},
        {"pass", "mixed", false},
        {"ignore", "fresh", true},
    }) {
        source := fmt.tprintf(`%s(defn main [] (println (%s %s "a" "b" false "miss")))`, header, sample.wrapper, sample.reader)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == sample.valid, "%s %s %s", sample.wrapper, sample.reader, issue.message) || ok { continue }
        testing.expect(t, strings.contains(issue.message, "owned string result"), issue.message)
        testing.expect_value(t, source[issue.span.start:issue.span.end], sample.reader)
    }
}

@(test)
static_text_readers_protect_temporary_inputs :: proc(t: ^testing.T) {
    for sample in ([]struct{expr, message, site: string}{
        {`(or-else (reader a hit) (strings.clone "miss"))`, "owned fallback", `(strings.clone "miss")`},
        {`(or-else (reader (strings.clone a) hit) "")`, "owned reader argument", `(strings.clone a)`},
    }) {
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(defn relay [$reader: (fn [a: string hit: bool] -> [v: string ok: bool]) a: string hit: bool] -> string
  %s)`, sample.expr)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, !ok, output) { continue }
        testing.expect(t, strings.contains(issue.message, sample.message), issue.message)
        testing.expect_value(t, source[issue.span.start:issue.span.end], sample.site)
    }
}
