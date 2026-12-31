package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
storage_effects_agree_on_cleanup_and_inspection :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, problem := os.make_directory_temp("", "kvist-storage-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    source :: `(package main)
(defn insert! [dst: (ptr (map int int)) n: int] -> (ptr (map int int))
  (set! (deref dst)[n] n)
  dst)
(defn build [xs: []int ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    (discard (reduce insert! (addr out) xs))
    (when (not ok) (delete out) (return nil false))
    (return out true)))
(defn relay [ok: bool xs: []int] -> [index: (map int int) valid: bool]
  (build :ok ok :xs xs))
(defn put! [key: int dst: (ptr (map int int))]
  (set! (deref dst)[key] 4))
(defn fresh [n: int] -> [present: bool scores: (map int int)]
  (let [out (make (map int int))]
    (put! :dst (addr out) :key n)
    (when (< n 0) (delete out) (return false nil))
    (return true out)))
(defn inspect [xs: []int ok: bool]
  (let [[one _] (relay ok xs)
        [two _] (build xs ok) :defer
        [_ three] (fresh 1)]
    (println (len one) (len two) (len three))))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    caller := aggregate_handoff_proc_body(result.output, "inspect")
    for name in ([]string{"one", "two", "three"}) {
        testing.expectf(t, strings.count(caller, fmt.tprintf("delete(%s)", name)) == 1, "%s: %s", name, caller)
    }
    for warning in result.warnings { testing.expect(t, false, warning.message) }
    calls, issue, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, valid, issue.message) { return }
    details, failure, explained := kvist.lifetimes_path(path)
    defer delete(details)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, explained, failure.message) { return }
    for slot in ([]string{"table", "index", "scores"}) {
        testing.expect(t, strings.contains(calls, fmt.tprintf("result %s requires delete", slot)), calls)
        testing.expect(t, strings.contains(details, fmt.tprintf("result %s: owned, requires delete", slot)), details)
    }
}

@(test)
storage_effects_reject_escapes_and_alternate_owners :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    // Compile only. These controls intentionally include invalid ownership.
    for change in ([]string{
        `(when item.stop (odin "delete(dst^)"))`,
        "(set! item.saved^ dst)",
        "(set! (deref dst) item.other)",
        "(delete (deref dst))",
        "(when item.stop (return item.saved^))",
        "(let [alias dst] (set! item.saved^ alias))",
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Item [saved: (ptr (ptr (map int int))) other: (map int int) stop: bool])
(defn update! [dst: (ptr (map int int)) item: Item] -> (ptr (map int int))
  (set! (deref dst)[1] 1)
  %s
  dst)
(defn build [xs: []Item ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    (discard (reduce update! (addr out) xs))
    (when (not ok) (delete out) (return nil false))
    (return out true)))
(defn inspect [xs: []Item]
  (let [[table _] (build xs true)] (println (len table))))`, change)
        expect_unproven_storage(t, source, change)
    }
    for change in ([]string{
        `(when ok (odin "delete(out)"))`,
        "(when (not ok) (delete out))",
        "(defer (delete out))",
        "(when (not ok) (delete out) (return other false))",
        "(set! out other)",
        "(let [alias out] (delete alias))",
    }) {
        source := fmt.tprintf(`(package main)
(defn build [other: (map int int) ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    %s
    (when (not ok) (return nil false))
    (return out true)))
(defn inspect [other: (map int int)]
  (let [[table _] (build other true)] (println (len table))))`, change)
        expect_unproven_storage(t, source, change)
    }
    // The predicate has a visible membership read too. That read alone
    // cannot prove that the descriptor survives the rest of the body.
    for change in ([]string{
        `(when (odin "len(dst^) == 0") (odin "delete(dst^)"))`,
        `(when (opaque? (deref dst)) (set! (deref dst)[2] 3))`,
    }) {
        source := fmt.tprintf(`(package main)
(defn opaque? [m: (map int int)] -> bool
  (when (odin-contains m 1) (odin "delete(m)"))
  true)
(defn fill! [dst: (ptr (map int int))]
  (set! (deref dst)[1] 2)
  %s)
(defn build [ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    (fill! (addr out))
    (when (not ok) (delete out) (return nil false))
    (return out true)))
(defn inspect []
  (let [[table _] (build true)] (println (len table))))`, change)
        expect_unproven_storage(t, source, change)
    }
}

expect_unproven_storage :: proc(t: ^testing.T, source, change: string) {
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expectf(t, ok, "%s: %s", change, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    caller := aggregate_handoff_proc_body(result.output, "inspect")
    testing.expectf(t, !strings.contains(caller, "delete(table)"), "%s: %s", change, caller)
    expected := kvist.Compile_Warning_Code.Ownership_Automatic_Cleanup_Skipped
    if change == "(set! out other)" { expected = .Ownership_Overwrite }
    found := false
    for warning in result.warnings {
        if warning.code == expected { found = true }
    }
    testing.expectf(t, found, "missing warning for %s", change)
}

@(test)
storage_effects_recheck_selected_adapter_and_callback_after_edits :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, problem := os.make_directory_temp("", "kvist-storage-edits-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(lib) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    testing.expect(t, os.write_entire_file_from_string(path, `(package main)
(import lib "./lib")
(defn inspect [xs: []int]
  (let [[table _] (lib.build (lib.Stream xs) true)]
    (println (len table))))`) == nil)
    for edit, i in ([]string{"", "", "step", "", "adapter", ""}) {
        code := fmt.tprintf(`(package lib)
(import c "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct Stream [items: []int])
(defn- visit [step: (fn [a: $A x: int] -> [value: A done?: bool]) init: A stream: Stream] -> A
  %s
  (c.reduce-slice step init stream.items))
(extend-type Stream c.Reducible (reduce-step visit))
(defn- add! [dst: (ptr (map int int)) n: int] -> (ptr (map int int))
  %s
  (set! (deref dst)[n] n)
  dst)
(defn build [xs: Stream ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    (discard (reduce add! (addr out) xs))
    (when (not ok) (delete out) (return nil false))
    (return out true)))`,
            "(println init)" if edit == "adapter" else "",
            "(delete (deref dst))" if edit == "step" else "")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&failure)
        if !testing.expectf(t, ok, "step %d: %s", i, failure.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        caller := aggregate_handoff_proc_body(graph.root.output, "inspect")
        testing.expectf(t, strings.count(caller, "delete(table)") == (1 if edit == "" else 0), "step %d: %s", i, caller)
    }
}
