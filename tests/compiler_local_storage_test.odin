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
(defn contextual [input: []int] -> []int
  (let [items input] (set! items [1 2]) items))
(defn contextual-field [input: []int] -> Window
  (let [w (Window input)] (set! w.items [1 2]) w))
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
        {"items", "items"},
        {"w.items", "w"},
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

@(test)
local_slice_fields_follow_struct_copies_and_replacements :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Pair [left: []int, right-side: []int])
(defstruct Window [items: []int])
(defn named [input: []int] -> Pair
  (let [buf ([2]int [3 4]) view buf[:] w (Pair :right-side input :left view) alias w]
    (set! w.left input)
    (return alias)))
(defn projected [input: []int] -> []int
  (let [buf ([2]int [3 4]) w (Pair input buf[:])] w.right-side[1:]))
(defn swapped [input: []int] -> []int
  (let [buf ([2]int [3 4]) w (Pair buf[:] input)]
    (set! w (Pair w.right-side w.left))
    w.right-side))
(defn assignment [input: []int] -> Window
  (let [buf ([2]int [3 4]) w (Window input)] (set! w.items buf[:]) w))
(defn literal [] -> Window
  (let [w (Window :items [1 2])] w))
(defn field-copy [] -> []int
  (let [buf ([2]int [3 4]) w (Window buf[:]) saved w.items]
    (set! w.items ([]int []))
    saved))
(defn invalid-delete []
  (let [buf ([2]int [3 4]) w (Window buf[:])] (delete w.items)))`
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

    spans := []string{"alias", "w.right-side[1:]", "w.right-side", "w", "w", "saved", "w.items"}
    testing.expect_value(t, len(result.warnings), len(spans))
    if len(result.warnings) != len(spans) { return }
    for warning, index in result.warnings {
        code := kvist.Compile_Warning_Code.Ownership_Borrowed_Escape
        if index == len(spans)-1 { code = .Ownership_Delete_Borrowed }
        testing.expect_value(t, warning.code, code)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Definite)
        testing.expect_value(t, source[warning.span.start:warning.span.end], spans[index])
        owner := "w.items" if index == 4 else "buf"
        testing.expect_value(t, strings.contains(warning.message, owner), true)
    }
}

@(test)
local_slice_fields_keep_branch_uncertainty_and_independent_lifetimes :: proc(t: ^testing.T) {
    source := `(package main)
(import slice "core:slice")
(defstruct Pair [left: []int, right: []int])
(defstruct Window [items: []int])
(defn branch [input: []int, flag: bool] -> Window
  (let [buf ([2]int [3 4]) w (if flag (Window buf[:]) (Window input))] w))
(defn branch-field [input: []int, flag: bool] -> Window
  (let [buf ([2]int [3 4]) w (Window (if flag buf[:] input))] w))
(defn branch-replacement [input: []int, flag: bool] -> Window
  (let [buf ([2]int [3 4]) w (Window input)]
    (set! w (if flag (Window buf[:]) (Window input)))
    w))
(defn cross-scope [input: []int]
  (let [w (Window input)]
    (let [buf ([2]int [3 4])] (set! w.items buf[:]))
    (println w)))
(defn field-replaced [input: []int] -> Pair
  (let [buf ([2]int [3 4]) p (Pair buf[:] input)] (set! p.left input) p))
(defn record-replaced [input: []int] -> Pair
  (let [buf ([2]int [3 4]) p (Pair input buf[:])] (set! p (Pair :left input)) p))
(defn independent [input: []int] -> []int
  (let [buf ([2]int [3 4]) p (Pair input buf[:])] p.left))
(defn copied [] -> Window
  (let [buf ([2]int [3 4]) w (Window (slice.clone buf[:]))] w))
(defn transferred [] -> Window
  (let [buf ([dynamic]int [1 2 3]) w (Window buf[:])] w))`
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
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Conservative)
        testing.expect_value(t, strings.contains(warning.message, "local storage of `buf`"), true)
    }
}
