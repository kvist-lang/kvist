package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Compile only. A reallocation could make the last read invalid at runtime.
check_borrow_growth :: proc(t: ^testing.T, body, expected_read: string, destroy := false) {
    source := fmt.aprintf(`(package main)
(import arr "kvist:arr")
(defn pass [v: $T] -> T v)
(defn work [b: bool]
  (let [xs (arr.dynamic int [1 2 3]) %s
        view (arr.slice xs 0 1)]
    %s))`, "" if destroy else ":defer", body)
    defer delete(source)

    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect(t, len(result.warnings) == (0 if expected_read == "" else 1), body)
    if expected_read == "" || len(result.warnings) != 1 { return }
    w := result.warnings[0]
    testing.expect_value(t, w.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect(t, w.span.start == strings.last_index(source, expected_read), body)
    if destroy {
        testing.expect_value(t, w.confidence, kvist.Compile_Warning_Confidence.Definite)
        testing.expect(t, strings.contains(w.message, "used after owner"), w.message)
    } else {
        testing.expect_value(t, w.confidence, kvist.Compile_Warning_Confidence.Conservative)
        testing.expect(t, strings.contains(w.message, "growth of `xs`"), w.message)
    }
}

@(test)
compile_borrow_growth_warns_at_use :: proc(t: ^testing.T) {
    bodies := []string{
        "(arr.push! xs 4) (println view[0])",
        "(append (mut xs) 4) (println view[0])",
        "(append (addr xs) 4) (println view[0])",
        "(reserve (mut xs) 64) (println view[0])",
        "(resize (mut xs) 64) (println view[0])",
        "(when b (arr.push! xs 4)) (println view[0])",
        "(arr.push! xs 4) (when b (set! view xs[:])) (println view[0])",
        "(for [n ([]int [1 2])] (println view[0]) (arr.push! xs n))",
    }
    for body in bodies {
        check_borrow_growth(t, body, "view[0]")
    }
    check_borrow_growth(t, "(let [alias view] (arr.push! xs 4) (println alias[0]))", "alias[0]")
    check_borrow_growth(t, "(let [sub view[:]] (arr.push! xs 4) (println sub[0]))", "sub[0]")
    check_borrow_growth(t, "(arr.push! xs 4) (let [alias view] (println alias[0]))", "alias[0]")
    check_borrow_growth(t, "(arr.push! xs 4) (delete xs) (println view[0])", "view[0]", true)
}

@(test)
compile_borrow_growth_follows_unchanged_generic_arguments :: proc(t: ^testing.T) {
    check_borrow_growth(t, "(let [a (pass view)] (arr.push! xs 4) (println a[0]))", "a[0]")
    check_borrow_growth(t, "(let [a (pass xs[:1])] (arr.push! xs 4) (println a[0]))", "a[0]")
    check_borrow_growth(t, "(arr.push! xs 4) (set! view (pass xs[:1])) (println view[0])", "")
    when kvist.CORE_COLLECTIONS {
        check_borrow_growth(t, "(let [a (identity (pass view))] (arr.push! xs 4) (println a[0]))", "a[0]")
        check_borrow_growth(t, "(let [a (identity xs)[:1]] (arr.push! xs 4) (println a[0]))", "a[0]")
    }
}

@(test)
compile_borrow_growth_preserves_current_views :: proc(t: ^testing.T) {
    bodies := []string{
        "(arr.push! xs view[0])",
        "(arr.push! xs 4) (println xs[0])",
        "(arr.push! xs 4) (set! view xs[:1]) (println view[0])",
        "(arr.push! xs 4) (set! view ([]int [])) (println view)",
        "(arr.push! xs 4) (let [view (arr.slice xs 0 1)] (println view[0]))",
        "(if b (arr.push! xs 4) (println view[0]))",
        "(let [xs (arr.dynamic int [1]) :defer] (arr.push! xs 4) (println view[0]))",
        "(let [ys (arr.dynamic int [1]) :defer] (arr.push! ys 4) (println view[0]))",
    }
    for body in bodies {
        check_borrow_growth(t, body, "")
    }
}

@(test)
compile_borrow_growth_respects_declarations_and_escaping_views :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")
(defn reserve [xs: ^[dynamic]int n: int] (println n))
(defn read []
  (let [xs (arr.dynamic int [1]) :defer
        view xs[:]]
    (reserve (mut xs) 12)
    (println view[0])))
(defn escaped [] -> []int
  (let [xs (arr.dynamic int [1])
        view (arr.slice xs 0 1)]
    (arr.push! xs 4)
    view))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    if testing.expect_value(t, len(result.warnings), 1) {
        w := result.warnings[0]
        testing.expect_value(t, w.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect(t, strings.contains(w.message, "escapes owner"), w.message)
    }
}
