package tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
map_projection_tracks_requested_keys_through_forwarding :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:core" :refer [select-keys update-vals])
(defn positive? [x: int] -> bool (> x 0))
(defn flags [m: map[string]int ks: []string] -> map[string]bool
  (-> m (select-keys ks) (update-vals positive?)))
(defn sample [keys: []string] -> map[string]bool
  (let [m (map[string]int {"a" 1}) :defer]
    (flags m keys)))
(defn pick [requests: []string data: map[string]int] -> map[string]int
  (let [result (make map[string]int)]
    (for [k requests]
      (let [[v ok] (get data k)]
        (when ok (set! (get result k) v))))
    result))
(defn pick-sample [keys: []string] -> map[string]int
  (let [stock (map[string]int {"a" 1}) :defer]
    (pick keys stock)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for name in ([]string{"defer delete(m)", "defer delete(stock)", "defer delete(kvist_thread_"}) {
        testing.expect_value(t, strings.count(output, name), 1)
    }
}

@(test)
map_projection_rejects_borrowed_keys_values_and_unproven_writes :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import text "core:strings")
(import "kvist:core" :refer [select-keys update-vals])
(defn positive? [x: int] -> bool (> x 0))
(defn flags [m: map[string]int ks: []string] -> map[string]bool
  (-> m (select-keys ks) (update-vals positive?)))
`
    for body in ([]string{
        `(defn bad [m: map[string]int] -> map[string]bool
  (let [key (text.clone "a") :defer ks ([]string [key])]
    (flags m ks)))`,
        `(defn bad [keys: []string] -> map[string]string
  (let [name (text.clone "a") :defer m (map[string]string {"a" name})]
    (select-keys m keys)))`,
        `(defn bad [] -> map[string]bool
  (let [key (text.clone "a") :defer m (map[string]int {key 1})]
    (update-vals m positive?)))`,
        `(defn write [data: map[string]string ks: []string] -> map[string]bool
  (let [out (make map[string]bool)]
    (for [key ks]
      (let [[key ok] (get data key)]
        (when ok (set! (get out key) ok))))
    out))
(defn bad [keys: []string] -> map[string]bool
  (let [name (text.clone "a") :defer m (map[string]string {"x" name})]
    (write m keys)))`,
    }) {
        source := strings.concatenate({prefix, body})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "returned value depends on"), "%s: %s", body, issue.message)
    }
}

@(test)
map_intersection_takes_keys_from_the_iterated_table :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import text "core:strings")
(defn intersect [scores: map[string]int key-index: map[string]int] -> map[string]int
  (let [out (make map[string]int)]
    (for [key weight key-index]
      (let [[score present?] (get scores key)]
        (when present? (set! (get out key) score))))
    out))
(defn relay [keys: map[string]int scores: map[string]int] -> map[string]int
  (intersect :key-index keys :scores scores))
(defn sample [stable: map[string]int] -> map[string]int
  (let [name (text.clone "a") :defer scratch (map[string]int {name 1}) :defer]
`
    for example in ([]struct{call: string, escapes: bool}{
        {"(intersect scratch stable)", false},
        {"(intersect scratch :key-index stable)", false},
        {"(intersect :key-index stable :scores scratch)", false},
        {"(relay :scores scratch :keys stable)", false},
        {"(relay stable scratch)", false},
        {"(intersect :scores stable :key-index scratch)", true},
        {"(relay :scores stable :keys scratch)", true},
    }) {
        call := example.call
        output, issue, ok := kvist.compile_source(fmt.tprintf("%s    %s))", prefix, call))
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if example.escapes {
            testing.expectf(t, !ok && strings.contains(issue.message, "returned value depends on"), "%s: %s", call, issue.message)
            continue
        }
        if !testing.expectf(t, ok, "%s: %s", call, issue.message) { continue }
        for name in ([]string{"defer delete(scratch)", "defer delete(name)"}) {
            testing.expect_value(t, strings.count(output, name), 1)
        }
    }
}

@(test)
map_key_source_invalidates_unchanged_caller_after_import_edit :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-key-cache-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory(lib) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(import text "core:strings")
(defn sample [keys: map[string]int] -> map[string]int
  (let [key (text.clone "a") :defer scratch (map[string]int {key 1}) :defer]
    (lib.choose :secondary scratch :primary keys)))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for origin, i in ([]string{"left", "left", "right", "left"}) {
        code := fmt.tprintf(`(package lib)
(defn- build [left: map[string]int right: map[string]int] -> map[string]int
  (let [out (make map[string]int)]
    (for [k v %s] (set! (get out k) v))
    out))
(defn choose [primary: map[string]int secondary: map[string]int] -> map[string]int
  (build :right secondary :left primary))`, origin)
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&failure)
        if origin == "right" {
            testing.expectf(t, !ok && strings.contains(failure.message, "returned value depends on"), "step %d: %s", i, failure.message)
        } else {
            if !testing.expectf(t, ok, "step %d: %s", i, failure.message) { return }
            defer kvist.package_emit_result_delete(&graph)
            if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
            testing.expect_value(t, strings.count(graph.root.output, "defer delete(scratch)"), 1)
            calls, err, valid := kvist.lifetimes_calls_path(path)
            defer delete(calls)
            defer kvist.compile_error_delete(&err)
            if !testing.expect(t, valid, err.message) { return }
            testing.expect(t, strings.contains(calls, "result keys borrow argument 2 (keys)"), calls)
            testing.expect_value(t, strings.count(calls, "result keys borrow"), 1)
        }
    }
}

@(test)
map_key_mapping_is_shared_with_generated_calls_and_respects_shadowing :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source :: `(package main)
(defn project [left: map[string]int right: map[string]int] -> map[string]int
  (let [out (make map[string]int)]
    (for [k v left] (set! (odin-get out k) v))
    out))
(defn relay [xs: map[string]int ys: map[string]int] -> map[string]int
  (project :right ys :left xs))`
    forms, issue, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, issue.message) { return }
    program, problem, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, problem.message) { return }
    ir, err, ok := kvist.lower_program(program)
    if !testing.expect(t, ok, err.message) { return }
    e := kvist.Emitter{decls = ir.decls[:], direct_returns = ir.direct_returns}
    call := ir.decls[2].proc_decl.body[0]
    args := call.items[1:]
    for indexed in ([]bool{true, false}) {
        if !indexed { e.direct_returns = nil }
        _, fn, identity := kvist.resolve_direct_source_call(&e, "project", args)
        if !testing.expect(t, fn == &ir.decls[1].proc_decl && identity == 0) { return }
        positions, fallback := kvist.direct_call_arguments(&e, fn, args)
        if !testing.expect(t, len(positions) == 2 && positions[0] == 4 && positions[1] == 2) { return }
        testing.expect_value(t, len(fallback) == 0, indexed)
        key, slot, proven := kvist.map_key_call_source(&e, call)
        testing.expect(t, proven && key.text == "xs" && slot == 4)
    }
    e.direct_returns = ir.direct_returns
    kvist.bind_local_type(&e, "project", "proc(left: map[string]int, right: map[string]int) -> map[string]int")
    _, _, proven := kvist.map_key_call_source(&e, call)
    testing.expect(t, !proven)
}
