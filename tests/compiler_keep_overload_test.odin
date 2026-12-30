package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
keep_overloads_follow_the_pipeline_input :: proc(t: ^testing.T) {
    source :: `(package main)
(defn from-int [x: int] -> [v: int ok: bool] (return (* 2 x) (> x 0)))
(defn from-bool [x: bool] -> [v: int ok: bool] (return 7 x))
(defn at-index [i: int x: bool] -> [v: int ok: bool] (return (+ 1 i) x))
(defn positive? [x: int] -> bool (> x 0))
(def pick (overload from-int from-bool at-index))
(def selected (keep pick))
(defn run [xs: []int pick: int from-int: int] -> int
  (+ (transduce selected + 0 xs)
     (transduce (comp (map positive?) selected) + 0 xs)))
(defn indexed [xs: []bool] -> int (transduce (keep-indexed pick) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "return from_int(kvist_a)"))
    testing.expect(t, strings.contains(output, ":= from_bool(kvist_xform_"))
    testing.expect(t, strings.contains(output, ":= at_index(kvist_xform_"))
    testing.expect(t, !strings.contains(output, ":= pick("))
    when kvist.EXPERIMENTAL_EXTENSIONS {
        step :: `(package main)
(defstruct Row [key: int])
(defn build [n: int] -> [v: Row ok: bool] (return (Row n) true))
(defn other [b: bool] -> int 0)
(def pick (overload other build))
(defn run [xs: []int] -> int (transduce (comp (keep pick) (distinct-by .key) (map .key)) + 0 xs))`
        code, issue, valid := kvist.compile_source(step)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, valid && strings.contains(code, "make(map[int]bool)"), issue.message)
    }
}

@(test)
keep_overloads_validate_the_selected_callback :: proc(t: ^testing.T) {
    for sample in ([]struct{member, op, item, diagnostic: string}{
        {"[x: int] -> int x", "keep", "int", "ambiguous callback pick for int"},
        {"[x: bool] -> int 0", "keep", "bool", "must return [value: T ok: bool]"},
        {"[x: bool] -> [v: int ok: int] (return 1 0)", "keep", "bool", "must return [value: T ok: bool]"},
        {"[x: bool] -> int 0", "keep", "string", "no overload of pick accepts string"},
        {"[i: i64 x: int] -> int x", "keep-indexed", "int", "no overload of pick accepts (int, int)"},
        {"[x: [dynamic]int] -> [v: int ok: bool] (delete x) (return 1 true)", "keep", "[dynamic]int", "callback consumes parameter x"},
    }) {
        source := fmt.tprintf(`(package main)
(defn valid [x: int] -> [v: int ok: bool] (return x true))
(defn other %s)
(def pick (overload valid other))
(defn run [xs: []%s] -> int (transduce (%s pick) + 0 xs))`, sample.member, sample.item, sample.op)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, source) { continue }
        testing.expect(t, strings.contains(err.message, sample.diagnostic), err.message)
        testing.expect_value(t, source[err.span.start:err.span.end], "pick")
    }
}

@(test)
keep_overloads_track_private_package_members :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-keep-group-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(lib) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    prefix :: `(package main)
(import lib "./lib")
(def selected (keep lib.`
    suffix :: `))
(defn run [xs: [][dynamic]int] -> [dynamic][dynamic]int
  (into [dynamic][dynamic]int selected xs))`
    testing.expect(t, os.write_entire_file_from_string(path, prefix + "pick" + suffix) == nil)
    for fresh, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn- address [n: int] -> int n)
(defn- read-row [xs: [dynamic]int] -> [v: [dynamic]int ok: bool]
  (return %s (> (len xs) 0)))
(def pick (overload address read-row))`, fresh ? "(make [dynamic]int 3)" : "xs")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, err, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expect(t, strings.contains(graph.root.output, "lib__read_row(kvist_item)"), graph.root.output)
        testing.expect_value(t, strings.count(graph.root.output, "delete(kvist_xform_"), 1 if fresh else 0)
    }
    calls, issue, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, valid, issue.message)
    testing.expect(t, strings.contains(calls, "\tlib.pick\tselected\t") && strings.contains(calls, "\tlib__read_row\tkeep"), calls)
    testing.expect(t, os.write_entire_file_from_string(path, prefix + "read-row" + suffix) == nil)
    graph, err, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
    defer kvist.compile_error_delete(&err)
    if ok { kvist.package_emit_result_delete(&graph) }
    testing.expect(t, !ok && strings.contains(err.message, "private or undefined"), err.message)
}

@(test)
keep_overloads_preserve_borrow_checks :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: scratch_adapter + `
(defn choose [x: []int] -> [v: []int ok: bool] (return x true))
(defn scalar [x: int] -> int x)
(def pick (overload scalar choose))
(def selected (keep pick))
`
    source :: prefix + `(defn bad [] -> [dynamic][]int (into [dynamic][]int selected (Scratch 3)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "borrowed reduction item"), err.message)

    cursor :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string :next read (Scan (string log.events)))
(coll.reducible-from entries)
(defn keep-line [s: string] -> [v: string ok: bool] (return s true))
(defn scalar [x: int] -> int x)
(def pick (overload scalar keep-line))
(defn select-line [a: string s: string] -> string s)
(defn bad [input: Log] -> string
  (let [log input] (defer (delete log.events)) `
    check_reduction_borrow(t, cursor, `(transduce (keep pick) select-line "" log)))`, "log.events")
}
