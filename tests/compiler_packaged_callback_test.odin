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
