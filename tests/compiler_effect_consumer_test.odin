package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
result_buffers_check_each_helper_argument_before_cleanup :: proc(t: ^testing.T) {
    helpers :: `(package main)
(defn observe [xs: [dynamic]int] -> int (len xs))
(defn fill [xs: [dynamic]int] (set! xs[0] 42))
(defn relay [xs: [dynamic]int] -> [dynamic]int xs)
(defn finish [xs: [dynamic]int] (delete xs))
(defn forward [x: [dynamic]int] (finish x))
(defn maybe [flag: bool xs: [dynamic]int] (when flag (delete xs)))
(defn guarded [flag: bool xs: [dynamic]int] (when flag (finish xs)))
(defn indirect [xs: [dynamic]int] (let [copy xs] (when (> (len copy) 0) (delete copy))))
(defn choose [keep: [dynamic]int remove: [dynamic]int] (delete remove))
(defn other [xs: []string] (println (len xs)))
(def clean (overload other finish))
(defn read-by-flag [xs: [dynamic]int n: bool] (println (len xs)))
(defn finish-by-index [xs: [dynamic]int n: int] (delete xs))
(def probe (overload read-by-flag finish-by-index))
`
    for sample in ([]struct{use: string, valid: bool}{
        {"(discard (observe out))", true},
        {"(fill out)", true},
        {"(choose :remove ([dynamic]int [1]) :keep out)", true},
        {"(finish out)", false},
        {"(forward out)", false},
        {"(maybe (> n 0) out)", false},
        {"(guarded (> n 0) out)", false},
        {"(finish alias)", false},
        {"(let [finish fill] (finish out))", true},
        {"(indirect out)", false},
        {"(let [tmp (relay out)] (finish tmp))", false},
        {"(let [tmp out] (fill tmp))", true},
        {"(let [tmp out tmp2 tmp] (finish tmp2))", false},
        {"(finish (relay out))", false},
        {"(finish (relay :xs out))", false},
        {"(clean out)", false},
        {"(probe out flag)", true},
        {"(for [_ flag out] (probe out flag))", false},
        {"(choose :remove out :keep ([dynamic]int [1]))", false},
    }) {
        for mode in ([]struct{body, diagnostic, release: string}{
            {`(defn make-row [n: int] -> [dynamic]int
  (let [out ([dynamic]int [n]) alias (relay out) flag (> n 0)] %s out))
(defn collect [xs: []int] -> [dynamic]int (into [dynamic]int (mapcat make-row) xs))`, "mapcat", "defer delete(kvist_xform_"},
            {`(defn make-row [n: int] -> [a: [dynamic]int ok: bool]
  (let [out ([dynamic]int [n]) alias (relay out) flag (> n 0)] %s (return out true)))
(defn count-row [n: int] -> [size: int ok: bool]
  (let [row (try (make-row n))] (return (len row) true)))`, "try cannot prove cleanup", "delete(row)"},
        }) {
            source := fmt.aprintf(helpers + "%s", fmt.tprintf(mode.body, sample.use))
            defer delete(source)
            output, issue, ok := kvist.compile_source(source)
            defer delete(output)
            defer kvist.compile_error_delete(&issue)
            if sample.valid {
                testing.expectf(t, ok && strings.contains(output, mode.release), "%s %s: %s", mode.diagnostic, sample.use, issue.message)
            } else {
                testing.expectf(t, !ok && strings.contains(issue.message, mode.diagnostic), "%s %s: %s", mode.diagnostic, sample.use, issue.message)
            }
        }
    }
}


@(test)
result_buffers_preserve_slice_lifetimes_across_calls :: proc(t: ^testing.T) {
    for sample in ([]struct{use: string, valid: bool}{
        {"(fill out)", true},
        {"(discard (size out))", true},
        {"(done out)", false},
        {"(maybe (> n 0) out)", false},
    }) {
        source := fmt.aprintf(`(package main)
(defn fill [part: []int] (set! part[0] 42))
(defn size [part: []int] -> int (len part))
(defn done [part: []int] (delete part))
(defn maybe [flag: bool part: []int] (when flag (delete part)))
(defn make-row [n: int] -> []int
  (let [out (make []int 1)] %s out))
(defn collect [xs: []int] -> [dynamic]int (into [dynamic]int (mapcat make-row) xs))`, sample.use)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if sample.valid {
            testing.expectf(t, ok && strings.contains(output, "defer delete(kvist_xform_"), "%s: %s", sample.use, issue.message)
        } else {
            testing.expectf(t, !ok && strings.contains(issue.message, "mapcat"), "%s: %s", sample.use, issue.message)
        }
    }
}

@(test)
result_buffers_recheck_forwarded_cleanup_after_import_changes :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-result-buffer-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    root := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.make_directory(lib) == nil && os.make_directory(cache) == nil) { return }
    source :: `(package main)
(import lib "./lib")
(defn parts [n: int] -> [dynamic]int
  (let [xs ([dynamic]int [n])] (lib.visit xs) xs))
(defn run [rows: []int] -> [dynamic]int (into [dynamic]int (mapcat parts) rows))`
    if !testing.expect(t, os.write_entire_file_from_string(root, source) == nil) { return }
    for reads, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn- use-rows [xs: [dynamic]int] %s)
(defn visit [ys: [dynamic]int] (use-rows ys))`, reads ? "(println (len xs))" : "(delete xs)")
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil) { return }
        graph, issue, ok := kvist.compile_path_with_package_artifacts(root, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        defer kvist.package_emit_result_delete(&graph)
        if !reads {
            testing.expect(t, !ok && strings.contains(issue.message, "mapcat"), issue.message)
        } else if testing.expect(t, ok, issue.message) {
            if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
            testing.expect_value(t, strings.count(graph.root.output, "defer delete(kvist_xform_"), 1)
        }
    }
}
