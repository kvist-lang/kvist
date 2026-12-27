package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
borrowed_views_of_local_arrays_expire_without_a_destructor :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Window [items: []int])
(defn full [] -> []int
  (let [local-buffer ([3]int [1 2 3])] local-buffer[:]))
(defn indirect [] -> []int
  (let [buf ([3]int [1 2 3]) view buf[1:] alias view]
    (return alias)))
(defn copy-of-array [] -> []int
  (let [buf ([3]int [1 2 3]) local buf]
    (slice local 1)))
(defn reslice [] -> Window
  (let [buf ([3]int [1 2 3]) view buf[1:]]
    (Window :items view[:1])))
(defn literal [] -> []int
  (let [items ([]int [1 2 3])] items))
(defn replaced [input: []int] -> []int
  (let [temp input] (set! temp ([]int [1 2])) temp))
(defn saved [input: []int] -> []int
  (let [items: []int [1 2 3] previous items]
    (set! items input[:])
    previous))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    expected := []struct {owner, span: string}{
        {"local-buffer", "local-buffer[:]"},
        {"buf", "alias"},
        {"local", "(slice local 1)"},
        {"buf", "view[:1]"},
        {"items", "items"},
        {"temp", "temp"},
        {"items", "previous"},
    }
    testing.expect_value(t, len(result.warnings), len(expected))
    if len(result.warnings) != len(expected) { return }
    for warning, index in result.warnings {
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Definite)
        testing.expect_value(t, source[warning.span.start:warning.span.end], expected[index].span)
        testing.expect_value(t, strings.contains(warning.message, expected[index].owner), true)
        testing.expect_value(t, strings.contains(warning.message, "owned copy"), true)
    }
    testing.expect_value(t, strings.contains(result.output, "delete("), false)
}

@(test)
local_borrow_audit_preserves_mixed_paths_and_inferred_owners :: proc(t: ^testing.T) {
    source := `(package main)
(defn suffix [items: []int] -> []int items[1:])
(defn choose [input: []int, flag: bool] -> []int
  (let [external input[:] buf ([3]int [1 2 3])
        selected (if flag external buf[1:])]
    selected))
(defn sometimes [input: []int, flag: bool] -> []int
  (let [view input buf ([3]int [1 2 3])]
    (when flag (set! view buf[:]))
    view))
(defn conditional-set [input: []int, flag: bool] -> []int
  (let [view input buf ([3]int [1 2 3])]
    (set! view (if flag buf[:] input))
    view))
(defn call [] -> []int
  (let [buf ([3]int [1 2 3])] (suffix buf[:])))
(defn bound-call [] -> []int
  (let [buf ([3]int [1 2 3]) view (suffix buf[:])] view))
(defn cross-scope []
  (let [view: []int ([]int [])]
    (let [buf ([3]int [1 2 3])] (set! view buf[:]))
    (println view)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 6)
    for warning in result.warnings {
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Conservative)
        testing.expect_value(t, strings.contains(warning.message, "local storage of `buf`"), true)
    }
}

@(test)
local_storage_values_clones_and_caller_views_are_safe :: proc(t: ^testing.T) {
    source := `(package main)
(import slice "core:slice")
(defn by-value [] -> [3]int
  (let [buf ([3]int [1 2 3]) other buf] other))
(defn borrowed [input: []int] -> []int
  (let [buf input view buf[1:]] view))
(defn reassigned [input: []int] -> []int
  (let [buf ([]int [1 2 3])]
    (set! buf input[:])
    buf))
(defn empty [] -> []int
  (let [buf ([]int [])] buf))
(defn local-use [] -> int
  (let [buf ([3]int [1 2 3]) view buf[1:]] view[0]))
(defn copied [] -> []int
  (let [buf ([3]int [1 2 3]) view buf[1:]] (slice.clone view)))
(defn main []
  (let [xs (copied) :defer] (println xs)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "return slice.clone(view)"), true)
    testing.expect_value(t, strings.count(result.output, "delete("), 1)
    testing.expect_value(t, strings.contains(result.output, "defer delete(xs)"), true)
}

@(test)
deleting_stack_views_never_suggests_deleting_the_array :: proc(t: ^testing.T) {
    source := `(package main)
(defn invalid-free []
  (let [buf ([2]int [1 2]) view buf[:]] (delete view))
  (let [buf ([]int [1 2])] (delete buf))
  (let [buf ([]int [1 2]) :defer] (println buf))
  (let [buf ([2]int [1 2]) view buf[:] :defer] (println view)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 4)
    for warning in result.warnings {
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Delete_Borrowed)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Definite)
        testing.expect_value(t, strings.contains(warning.message, "local storage of `buf`"), true)
        testing.expect_value(t, strings.contains(warning.message, "delete the owner"), false)
    }
}
