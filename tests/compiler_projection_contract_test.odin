package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// The receiver, a capacity hint and the projection have independent slots.
// The same signature can inspect, transfer or discard a rejected value.
projection_consumer_fixture :: `(import coll "kvist:coll")
(defn choose [rows: (coll.Reducible $C $T), limit: int, $select: (fn [x: T] -> [value: $U, good: bool])] -> [dynamic]U
  (let [out (make [dynamic]U 0 limit)]
    (discard
      (reduce (fn [target: (ptr (dynamic U)), x: T] -> (ptr (dynamic U))
                (let [[value good] (select x)]
                  %s
                  target))
        (addr out) rows))
    out))`

@(test)
projection_cleanup_follows_callback_and_rejected_arm :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for body in ([]string{
        "(when good (append target value))",
        "(if good (append target value) (append target value))",
        "(when good (append target value)) (discard value)",
        "(set! good true) (when good (append target value))",
        "(let [good true] (when good (append target value)))",
        "(when good (append target value)) (discard (select x))",
    }) {
        consumer := fmt.tprintf(projection_consumer_fixture, body)
        source := fmt.tprintf(`(package main)
%s
(defn fresh [n: int] -> [row: [dynamic]int, accepted: bool]
  (return ([dynamic]int [n]) (> n 1)))
(defn demo [xs: []int cutoff: int]
  (let [hits (choose xs 2 fresh) :defer
        more (choose xs 2 (fn [y: int] -> [row: [dynamic]int, matched: bool]
                            (return ([dynamic]int [y]) (> y cutoff)))) :defer]
    (for [hit hits] (delete hit))
    (for [hit more] (delete hit))))`, consumer)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", body, issue.message) { continue }
        want := 2 if body == "(when good (append target value))" else 0
        testing.expectf(t, strings.count(output, "if !kvist_ok { delete(kvist_item)") == want, "%s", body)
    }
}

@(test)
projection_cleanup_rechecks_imported_consumers :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, problem := os.make_directory_temp("", "kvist-projection-contract-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    if !testing.expect(t, os.make_directory(lib) == nil && os.make_directory(cache) == nil) { return }
    source :: `(package main)
(import lib "./lib")
(defn fresh [x: int] -> [out: [dynamic]int, ok: bool]
  (return ([dynamic]int [x]) (> x 0)))
(defn demo [xs: []int]
  (let [hits (lib.choose xs 2 fresh) :defer]
    (for [hit hits] (delete hit))))`
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for checked, i in ([]bool{true, true, false, true}) {
        body := "(when good (append target value))" if checked else "(append target value)"
        code := fmt.tprintf("(package lib)\n%s", fmt.tprintf(projection_consumer_fixture, body))
        if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil) { return }
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expectf(t, strings.contains(graph.root.output, "if !kvist_ok { delete(kvist_item)") == checked, "%d: %s", i, graph.root.output)
    }
}
