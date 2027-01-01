package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Compile only. A tuple's cleanup marker applies to its first result,
// including after try has introduced its own status binding.
@(test)
borrowed_result_cleanup_checks_the_selected_slot :: proc(t: ^testing.T) {
    for sample in ([]struct{binding, borrowed_call: string}{
        {"s (try (read row)) :defer", "(read row)"},
        {"[s ok] (read row) :defer", "(read row)"},
        {"[s ok] (fixed) :defer", "(fixed)"},
        {"[s ok] (window xs) :defer", "(window xs)"},
        {"[s err] (lookup row) :or-return :errdefer", "(lookup row)"},
        {"[s view ok] (pair row) :defer", ""},
        {"s (try (read row))", ""},
    }) {
        signature, exit := "[n: int ok: bool]", "(return (len s) true)"
        if strings.contains(sample.binding, ":errdefer") {
            signature, exit = "[s: string err: rawptr]", "(return s err)"
        }
        source := fmt.tprintf(`(package main)
(import strings "core:strings")
(defstruct Row [text: string])
(defn read [source: Row] -> [text: string ok: bool] (return source.text true))
(defn fixed [] -> [text: string ok: bool] (return "fixed" true))
(defn window [input: []int] -> [items: []int ok: bool] (return input true))
(defn pair [source: Row] -> [copy: string view: string ok: bool]
  (return (strings.clone source.text) source.text true))
(defn lookup [source: Row] -> [text: string err: rawptr] (return source.text nil))
(defn consume [row: Row xs: []int] -> %s
  (let [%s] %s))`, signature, sample.binding, exit)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok, "%s: %s", sample.binding, issue.message) { continue }
        count := 1 if sample.borrowed_call != "" else 0
        if !testing.expectf(t, len(result.warnings) == count, "%s: %v", sample.binding, result.warnings) { continue }
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Delete_Borrowed)
            testing.expect_value(t, source[warning.span.start:warning.span.end], sample.borrowed_call)
        }
    }
}
