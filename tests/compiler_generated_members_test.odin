package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
generated_package_procedures_follow_the_invocation_scope :: proc(t: ^testing.T) {
    dir, issue := os.make_directory_temp("", "kvist-generated-members-*", context.allocator)
    if !testing.expect(t, issue == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"generator", "left", "right"}) {
        if !testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, name)) == nil) { return }
    }
    for file in ([][2]string{
        {"generator/defs.kvist", `(package generator)
(defmacro- emit [target scale]
  (forms
    (quasiquote (defn- adjust [x: int] -> int (* x (unquote scale))))
    (quasiquote (defn (unquote target) [x: int] -> int (adjust x)))))
(defmacro install [label scale]
  (let [target (symbol (str "apply-" (name label)))]
    (quasiquote (emit (unquote target) (unquote scale)))))`},
        {"left/defs.kvist", `(package left)
(import g "../generator")
(g.install rule 2)`},
        {"left/sibling.kvist", `(package left)
(defn forward [n: int] -> int (apply-rule n))
(defn shadow [apply-rule: int] -> int apply-rule)`},
        {"right/defs.kvist", `(package right)
(import "../generator" :as gen :refer [install])
(install rule 4)`},
        {"main.kvist", `(package main)
(import "left" :as l :refer [apply-rule])
(import r "right")
(defn main []
  (println (l.forward 1) (apply-rule 2) (r.apply-rule 3) (l.shadow 8)))`},
    }) {
        path := fmt.tprintf("%s/%s", dir, file[0])
        if !testing.expect(t, os.write_entire_file_from_string(path, file[1]) == nil) { return }
    }
    output, err, ok := kvist.compile_path(fmt.tprintf("%s/main.kvist", dir))
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for part in ([]string{
        "l__adjust :: proc(", "r__adjust :: proc(",
        "return l__adjust(x)", "return r__adjust(x)",
        "return l__apply_rule(n)", "return apply_rule",
        "l__apply_rule(2)", "r__apply_rule(3)",
    }) { testing.expect(t, strings.contains(output, part), part) }
}

@(test)
generated_package_procedures_validate_visibility_after_expansion :: proc(t: ^testing.T) {
    dir, issue := os.make_directory_temp("", "kvist-generated-visibility-*", context.allocator)
    if !testing.expect(t, issue == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    lib := fmt.tprintf("%s/lib/lib.kvist", dir)
    declarations :: `(package lib)
(defmacro- install [target]
  (quasiquote (defn- (unquote target) [] -> int 7)))
(install secret)`
    if !testing.expect(t, os.write_entire_file_from_string(lib, declarations) == nil) { return }
    path := fmt.aprintf("%s/main.kvist", dir)
    defer delete(path)
    for name in ([]string{"secret", "missing"}) {
        for qualifier in ([]string{"l.", ""}) {
            source := fmt.aprintf("(package main)\n(import \"lib\" :as l :refer [%s])\n(defn main [] (%s%s))", name, qualifier, name)
            defer delete(source)
            if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
            output, err, ok := kvist.compile_path(path)
            defer delete(output)
            defer kvist.compile_error_delete(&err)
            testing.expect(t, !ok, source)
            testing.expect_value(t, err.source_path, path)
            testing.expect_value(t, err.span.start, strings.last_index(source, "[] (")+4)
            testing.expect_value(t, err.message, fmt.tprintf("source package member is private or undefined: l.%s", name))
        }
    }
}
