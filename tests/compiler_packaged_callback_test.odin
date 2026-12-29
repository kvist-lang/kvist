package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
package_thread_macro_preserves_nested_callback_type_arrows :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-callback-types-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory_all(fmt.tprintf("%s/pkg", dir)) == nil) { return }
    pkg := fmt.tprintf("%s/pkg/pkg.kvist", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(pkg, `(package pkg)
(defmacro -> [x] (list (symbol "+") x 1))
(defstruct Box [value: int])
(defstruct Handlers [run: fn [x: Box] -> Box])
(defn add [x: Box] -> Box (Box (-> x.value)))
(defn call [f: (fn [x: Box] -> Box) x: Box] -> Box (f x))
(defn apply [f: fn [x: Box] -> Box x: Box] -> Box (f x))
(defn nested [g: (fn [cb: (fn [x: Box] -> Box) x: Box] -> Box) x: Box] -> Box (g add x))
(defn pick [] -> (fn [x: Box] -> Box) add)`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import p "./pkg")
(defn main []
  (let [f (p.pick)
        a (p.call f (p.Box 1))
        b (p.apply f a)
        c (p.nested p.call b)]
    (println c.value)))`) == nil)
    output, issue, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for text in ([]string{
        "run: proc(x: p__Box) -> p__Box",
        "p__call :: proc(f: proc(x: p__Box) -> p__Box",
        "p__apply :: proc(f: proc(x: p__Box) -> p__Box",
        "g: proc(cb: proc(x: p__Box) -> p__Box, x: p__Box) -> p__Box",
        "p__pick :: proc() -> proc(x: p__Box) -> p__Box",
        "return p__Box{(x.value) + (1)}",
    }) {
        testing.expect(t, strings.contains(output, text), text)
    }
}

@(test)
package_let_masks_names_after_their_initializer :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-let-package-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/data", dir)) == nil) { return }
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/data/data.kvist", dir), `(package data)
(defn- step [n: int] -> int (+ n 1))
(defn- read-pair [n: int] -> [left: int right: int] (return n n))
(defn sum [n: int] -> int
  (+ (let [step: int (step n) [read-pair other] (read-pair step)]
       (+ step read-pair other))
     (step n)))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import v "./data")
(defn main [] (println (v.sum 1)))`) == nil)
    output, problem, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&problem)
    if !testing.expect(t, ok, problem.message) { return }
    testing.expect_value(t, strings.count(output, "v__step(n)"), 2)
    testing.expect(t, strings.contains(output, "step: int = v__step(n)"), output)
    testing.expect(t, strings.contains(output, "read_pair, other := v__read_pair(step)"), output)
    testing.expect(t, !strings.contains(output, "v__read_pair, other :="), output)
}

@(test)
packaged_reducer_capture_keeps_local_binding_names :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    dir, err := os.make_directory_temp("", "kvist-reducer-package-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    for sub in ([]string{"app", "data", "cache"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, sub)) == nil) { return }
    }
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/data/item.kvist", dir), `(package item)
(import "kvist:coll" :as coll)
(import "kvist:protocols" :refer [extend-type])
(defstruct Row [n: int])
(defn- slot [v: int] -> int v)
(defn- result [v: int] -> int v)
(defn- fold [step: (fn [acc: $A n: int] -> [value: A done?: bool]) init: A xs: Row] -> A
  (let [slot xs.n [result done] (step init slot)] result))
(extend-type Row coll.Reducible (reduce-step fold))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/app/app.kvist", dir), `(package app)
(import v "../data")
(defn sum [n: int] -> int
  (reduce (fn [a: int x: int] -> int (+ a x n)) 0 (v.Row 3)))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import v "data")
(import app "app")
(defn main [] (println (app.sum 0)))`) == nil)

    for pass in 0..<2 {
        result, issue, compiled := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, compiled, issue.message) { return }
        defer kvist.package_emit_result_delete(&result)
        if pass == 1 { testing.expect(t, result.packages_reused > 0) }
        found := false
        for artifact in result.artifacts {
            code := artifact.output
            if !strings.contains(code, "v__fold__kvist_capture_") { continue }
            found = true
            testing.expect(t, strings.contains(code, ".v__Row"), code)
            testing.expect(t, strings.contains(code, "    slot := xs.n"), code)
            testing.expect(t, strings.contains(code, "    result, done := step(kvist_capture_1, init, slot)"), code)
            testing.expect(t, !strings.contains(code, ".v__slot"), code)
            testing.expect(t, !strings.contains(code, ".v__result"), code)
        }
        testing.expect(t, found)
    }
}

@(test)
package_scalar_name_distinguishes_type_and_callable :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-type-argument-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    wire := fmt.tprintf("%s/wire/wire.kvist", dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/wire", dir)) == nil) { return }
    testing.expect(t, os.write_entire_file_from_string(wire, `(package wire)
(defn int [n: i64] -> int 4)
(defn- native [$T: typeid n: i64] -> int (T n))
(defn- apply [cb: (fn [v: i64] -> int) n: i64] -> int (cb n))
(defn test [n: i64] -> int (+ (native int n) (apply int n)))
(defn width [] -> int (size-of int))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import wire "./wire")
(defn main [] (println (wire.test 3) (wire.width)))`) == nil)
    output, problem, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&problem)
    if !testing.expect(t, ok, problem.message) { return }
    for expected in ([]string{"wire__native(int, n)", "wire__apply(wire__int, n)", "size_of(int)"}) {
        testing.expect(t, strings.contains(output, expected), output)
    }
}
