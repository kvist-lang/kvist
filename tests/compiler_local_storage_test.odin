package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Compile each invalid return independently. A hard error stops at the first
// bad result, and the declaration site must survive the compiler's arena.
check_local_escape :: proc(t: ^testing.T, source, owner, at: string) {
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, !ok, source) { return }
    testing.expect_value(t, result.output, "")
    testing.expect_value(t, err.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect_value(t, source[err.span.start:err.span.end], at)
    testing.expect(t, strings.contains(err.message, owner) && strings.contains(err.message, "owned copy"), err.message)
    if !testing.expect(t, err.note != nil, source) { return }
    testing.expect(t, err.note.span.start < err.span.start && err.note.line > 0, source)
    formatted := kvist.format_compile_error("example.kvist", source, err)
    defer delete(formatted)
    testing.expect(t, strings.contains(formatted, "error[KVO005/invalid-borrow-lifetime]"), formatted)
    testing.expect(t, strings.contains(formatted, "note: local storage originates here"), formatted)
}

@(test)
borrowed_views_of_local_arrays_expire_without_a_destructor :: proc(t: ^testing.T) {
    header :: `(package main)
(defstruct Window [items: []int])
`
    check_local_escape(t, header + `(defn full [] -> []int
  (let [local-buffer ([3]int [1 2 3])] local-buffer[:]))`, "local-buffer", "local-buffer[:]")
    check_local_escape(t, header + `(defn indirect [] -> []int
  (let [buf ([3]int [1 2 3]) view buf[1:] alias view]
    (return alias)))`, "buf", "alias")
    check_local_escape(t, header + `(defn copy-of-array [] -> []int
  (let [buf ([3]int [1 2 3]) local buf]
    (slice local 1)))`, "local", "(slice local 1)")
    check_local_escape(t, header + `(defn reslice [] -> Window
  (let [buf ([3]int [1 2 3]) view buf[1:]]
    (Window :items view[:1])))`, "buf", "view[:1]")
    check_local_escape(t, header + `(defn literal [] -> []int
  (let [items ([]int [1 2 3])] items))`, "items", "items")
    check_local_escape(t, header + `(defn replaced [input: []int] -> []int
  (let [temp input] (set! temp ([]int [1 2])) temp))`, "temp", "temp")
    check_local_escape(t, header + `(defn contextual [input: []int] -> []int
  (let [items input] (set! items [1 2]) items))`, "items", "items")
    check_local_escape(t, header + `(defn contextual-field [input: []int] -> Window
  (let [w (Window input)] (set! w.items [1 2]) w))`, "w.items", "w")
    check_local_escape(t, header + `(defn saved [input: []int] -> []int
  (let [items: []int [1 2 3] previous items]
    (set! items input[:])
    previous))`, "items", "previous")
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
    header :: `(package main)
(defstruct Pair [left: []int, right-side: []int])
(defstruct Window [items: []int])
`
    check_local_escape(t, header + `(defn named [input: []int] -> Pair
  (let [buf ([2]int [3 4]) view buf[:] w (Pair :right-side input :left view) alias w]
    (set! w.left input)
    (return alias)))`, "buf", "alias")
    check_local_escape(t, header + `(defn projected [input: []int] -> []int
  (let [buf ([2]int [3 4]) w (Pair input buf[:])] w.right-side[1:]))`, "buf", "w.right-side[1:]")
    check_local_escape(t, header + `(defn swapped [input: []int] -> []int
  (let [buf ([2]int [3 4]) w (Pair buf[:] input)]
    (set! w (Pair w.right-side w.left))
    w.right-side))`, "buf", "w.right-side")
    check_local_escape(t, header + `(defn assignment [input: []int] -> Window
  (let [buf ([2]int [3 4]) w (Window input)] (set! w.items buf[:]) w))`, "buf", "w")
    check_local_escape(t, header + `(defn literal [] -> Window
  (let [w (Window :items [1 2])] w))`, "w.items", "w")
    check_local_escape(t, header + `(defn field-copy [] -> []int
  (let [buf ([2]int [3 4]) w (Window buf[:]) saved w.items]
    (set! w.items ([]int []))
    saved))`, "buf", "saved")
    result, err, ok := kvist.compile_source_with_map(header + `(defn invalid-delete []
  (let [buf ([2]int [3 4]) w (Window buf[:])] (delete w.items)))`)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if testing.expect_value(t, len(result.warnings), 1) {
        warning := result.warnings[0]
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Delete_Borrowed)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Definite)
        testing.expect(t, strings.contains(warning.message, "buf"), warning.message)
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

@(test)
expression_blocks_and_callbacks_cannot_return_local_views :: proc(t: ^testing.T) {
    header :: `(package main)
(defstruct Batch [ops: [2]int n: int])
(defn total [items: []int] -> int (len items))
`
    // An argument's let becomes an immediately called procedure. Its
    // array is gone by the time total receives the result.
    check_local_escape(t, header + `(defn demo [p: Batch] -> int
  (total (let [ops p.ops] (slice ops 0 p.n))))`, "ops", "(slice ops 0 p.n)")
    check_local_escape(t, header + `(defn demo [p: Batch] -> int
  (total (let [p p] p.ops[:])))`, "p.ops", "p.ops[:]")
    check_local_escape(t, header + `(defn main []
  (let [tail (fn [] -> []int (let [buf ([2]int [1 2])] buf[:]))]
    (println (tail))))`, "buf", "buf[:]")
    check_local_escape(t, header + `(defn bad [input: Batch] -> []int
  (let [copy input view copy.ops[:]] view))`, "copy.ops", "view")

    source :: header + `(defn used [p: Batch] -> int
  (let [ops p.ops] (total (slice ops 0 p.n))))
(defn by-value [p: Batch] -> Batch
  (let [copy p] (set! copy.ops [3 4]) copy))
(defn by-address [p: ^Batch] -> []int
  (let [ptr p] ptr^.ops[:]))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
}

@(test)
local_escape_diagnostic_survives_eval_and_package_edits :: proc(t: ^testing.T) {
    body :: `(defn suffix [xs: []int] -> []int
  (let [buf ([2]int [1 2])] buf[:]))`
    _, err, ok := kvist.compile_eval_source_with_map("(package main)", body)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, !ok && err.note != nil, err.message) { return }
    testing.expect_value(t, err.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect_value(t, err.note.line, 2)
    testing.expect_value(t, err.note.column, 9)

    dir, problem := os.make_directory_temp("", "kvist-escape-cache-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    file := fmt.tprintf("%s/lib.kvist", lib)
    if !testing.expect(t, os.make_directory(lib) == nil && os.make_directory(cache) == nil) { return }
    source :: `(package main)
(import lib "./lib")
(defn run [xs: []int] -> int (len (lib.suffix xs)))`
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for invalid, i in ([]bool{false, false, true, true, false}) {
        code := "(package lib)\n" + body if invalid else "(package lib)\n(defn suffix [xs: []int] -> []int xs[:])"
        if !testing.expect(t, os.write_entire_file_from_string(file, code) == nil) { return }
        graph, issue, compiled := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        defer if compiled { kvist.package_emit_result_delete(&graph) }
        if !testing.expectf(t, compiled == !invalid, "step %d: %s", i, issue.message) { return }
        if invalid {
            testing.expect_value(t, issue.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            if !testing.expect(t, issue.note != nil, issue.message) { return }
            testing.expect_value(t, issue.note.line, 3)
            testing.expect_value(t, issue.note.column, 9)
            testing.expect(t, strings.has_suffix(issue.source_path, "lib/lib.kvist"), issue.source_path)
            testing.expect_value(t, issue.note.source_path, issue.source_path)
        } else if i == 1 {
            testing.expect(t, graph.packages_reused >= 2)
        }
    }
}

@(test)
slice_literal_prefix_cannot_escape_its_storage :: proc(t: ^testing.T) {
    check_local_escape(t, `(package main)
(defn bad [n: int] -> []int
  (let [prefix (slice ([]int [1 2 3]) 0 n)] prefix))`, "slice literal", "prefix")
    source := `(package main)
(defn bad [n: int] -> []int (slice ([]int [1 2 3]) n))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, !ok) { return }
    testing.expect_value(t, err.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    if testing.expect(t, err.note != nil) {
        testing.expect_value(t, source[err.note.span.start:err.note.span.end], "([]int [1 2 3])")
    }
}
