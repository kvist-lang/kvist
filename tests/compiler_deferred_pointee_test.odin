package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
deferred_native_pointee_cleanup_follows_the_selected_parameter :: proc(t: ^testing.T) {
    source :: `(package main)
(defn- dispose [seen-items: ^map[int]int] (delete seen-items^))
(defn- finish [tag: int values: ^[dynamic]int] (delete (deref values)))
(defn main []
  (let [m (make (map int int))
        xs (make [dynamic]int 3)
        ys (make [dynamic]int 4)]
    (defer (dispose (addr m)))
    (defer (finish :values &xs :tag 7))
    (defer (finish 1 (mut ys)))
    (set! (get m 1) 2)))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.count(result.output, "defer dispose(&m)"), 1)
    testing.expect_value(t, strings.count(result.output, "defer finish("), 2)
    testing.expect(t, !strings.contains(result.output, "kvist_owner_"), result.output)

    info, issue, known := kvist.lifetimes_source(source)
    defer delete(info)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, known, issue.message) { return }
    testing.expect_value(t, strings.count(info, "deletes the native value it points to"), 2)
}

@(test)
deferred_pointer_observer_keeps_automatic_cleanup :: proc(t: ^testing.T) {
    source :: `(package main)
(defn- inspect [m: ^map[int]int] (println (len m^)))
(defn- replace! [m: ^map[int]int]
  (delete m^)
  (set! m^ (make (map int int))))
(defn main []
  (let [a (make (map int int))
        b (make (map int int))]
    (defer (inspect (addr a)))
    (defer (replace! (addr b)))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "delete(kvist_place^)"), 2)
    testing.expect(t, strings.contains(output, "defer inspect(&a)"), output)
    testing.expect(t, strings.contains(output, "defer replace_bang(&b)"), output)
}

@(test)
deferred_discard_uses_statement_lowering_at_scope_exit :: proc(t: ^testing.T) {
    source :: `(package main)
(defn finalize [s: int] -> i32 (println s) 0)
(defn main []
  (let [s 1]
    (defer (discard (finalize s)))
    (set! s 2)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "defer {\n        _ = finalize(s)\n    }\n    s = 2"), output)
    testing.expect(t, !strings.contains(output, "discard("), output)
}

@(test)
native_pointee_cleanup_invalidates_borrows_when_executed :: proc(t: ^testing.T) {
    source :: `(package main)
(defn- dispose [xs: ^[dynamic]int] (delete xs^))
(defn- safe []
  (let [xs (make [dynamic]int 1) view xs[:]]
    (defer (dispose (addr xs)))
    (println view[0])))
(defn- stale []
  (let [xs (make [dynamic]int 1) view xs[:]]
    (dispose (addr xs))
    (println view[0])))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if testing.expect_value(t, len(result.warnings), 1) {
        warning := result.warnings[0]
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Definite)
        testing.expect_value(t, warning.span.start, strings.last_index(source, "view[0]"))
    }
}

@(test)
shadowed_delete_does_not_consume_native_pointee :: proc(t: ^testing.T) {
    callback :: `(package main)
(defn inspect [delete: (fn [x: [dynamic]int] -> int) xs: ^[dynamic]int] -> int (delete xs^))
(defn observe [xs: [dynamic]int] -> int (len xs))
(defn main [] (let [xs (make [dynamic]int 3)] (println (inspect observe (addr xs)))))`
    ordinary :: `(package main)
(defn delete [xs: [dynamic]int] -> int (len xs))
(defn inspect [xs: ^[dynamic]int] -> int (delete xs^))
(defn main [] (let [xs (make [dynamic]int 3)] (println (inspect (addr xs)))))`
    for source in ([]string{callback, ordinary}) {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok, err.message) { return }
        testing.expect(t, strings.contains(output, "return delete(xs^)"), output)
        testing.expect_value(t, strings.count(output, "delete(kvist_place^)"), 1)
        if source == ordinary {
            testing.expect(t, strings.contains(output, "kvist_runtime.delete(kvist_place^)"), output)
            testing.expect(t, strings.contains(output, "import kvist_runtime \"base:runtime\""), output)
        }
        info, issue, known := kvist.lifetimes_source(source)
        defer delete(info)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, known, issue.message) { return }
        testing.expect(t, !strings.contains(info, "deletes the native value it points to"), info)
    }
}
