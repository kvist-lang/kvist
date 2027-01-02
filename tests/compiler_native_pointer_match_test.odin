package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
native_match_preserves_pointer_identity_like_type_case :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Pool [n: int])
(defstruct Envelope [target: (ptr Pool)])
(defunion Choice [owned: ^Pool wrapped: Envelope other: int])
(defn pick [c: Choice] -> ^Pool
  (match c (Choice :owned p) p (Choice :wrapped (Envelope :target p)) p _ nil))
(defn by-type [c: Choice] -> ^Pool
  (type-case c (^Pool p) p (Envelope e) e.target nil))
(defn main []
  (let [pool (Pool 42) direct (Choice :owned (addr pool))
        nested (Choice :wrapped (Envelope (addr pool)))
        a (pick direct) b (pick nested)]
    (set! a^.n 17)
    (println (= a (addr pool)) (= b (addr pool))
             (= a (by-type direct)) (= b (by-type nested))
             b^.n (= (pick (Choice :other 0)) nil))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "case ^Pool:"), 2)
    testing.expect(t, !strings.contains(output, "free(") && !strings.contains(output, "delete("), output)
    dir, err := os.make_directory_temp("", "kvist-match-pointer-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
    state, stdout, stderr, problem := os.process_exec(
        {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
        context.allocator,
    )
    defer delete(stdout)
    defer delete(stderr)
    if !testing.expect(t, problem == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
    testing.expect_value(t, string(stdout), "true true true true 17 true\n")
}

native_pointer_model :: `(package model)
(defstruct Pool [n: int])
(def Pointer ^Pool)
(defstruct- Hidden [n: int])
(def HiddenPtr ^Hidden)
(defstruct Entry [public: ^Pool secret: ^Hidden])
(defunion Choice [direct: ^Pool wrapped: Entry secret: ^Hidden])
(defunion AliasChoice [indirect: Pointer indirect-secret: HiddenPtr])
(def Answer Choice)
`

@(test)
native_match_resolves_pointer_aliases_in_the_declaring_package :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-pointer-import-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/model", dir)) == nil) { return }
    model := fmt.tprintf("%s/model/model.kvist", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    // A package can bind its own private pointee even when loaded as an
    // import. A client can ignore that field and bind the public one.
    library :: native_pointer_model + `(defn own [c: Choice] -> int
  (match c (Choice :secret p) p^.n _ -1))`
    source :: `(package main)
(import m "model")
(defn pick [c: m.Answer] -> ^m.Pool
  (match c
    (m.Answer :direct p) p
    (m.Answer :wrapped (m.Entry :public q :secret _)) q
    _ nil))
(defn indirect [c: m.AliasChoice] -> m.Pointer
  (match c (m.AliasChoice :indirect p) p _ nil))`
    if !testing.expect(t, os.write_entire_file_from_string(model, library) == nil) { return }
    if !testing.expect(t, os.write_entire_file_from_string(main, source) == nil) { return }
    output, issue, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for fragment in ([]string{"case ^m__Hidden:", "case ^m__Pool:", ".public", "m__Pointer :: ^m__Pool"}) {
        testing.expect(t, strings.contains(output, fragment), output)
    }
    testing.expect(t, strings.contains(output, "case m__Pointer:") || strings.count(output, "case ^m__Pool:") == 2, output)
}

@(test)
native_match_rejects_private_pointees_with_member_notes :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-private-pointee-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/model", dir)) == nil) { return }
    model := fmt.tprintf("%s/model/model.kvist", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(model, native_pointer_model) == nil) { return }
    for sample in ([]struct{ty, pattern: string, line, column: int}{
        {"m.Answer", "(m.Answer :secret p)", 7, 48},
        {"m.Answer", "(m.Answer :wrapped (m.Entry :secret p))", 6, 33},
        {"m.AliasChoice", "(m.AliasChoice :indirect-secret p)", 8, 42},
    }) {
        source := fmt.tprintf(`(package main)
(import m "model")
(defn probe [x: %s] -> int (match x %s 1 _ 0))`, sample.ty, sample.pattern)
        if !testing.expect(t, os.write_entire_file_from_string(main, source) == nil) { return }
        output, issue, ok := kvist.compile_path(main)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "member type is private or unavailable"), "%s: %s", sample.pattern, issue.message)
        if !testing.expect(t, issue.note != nil, sample.pattern) { continue }
        testing.expect_value(t, issue.note.message, "member declared here")
        testing.expect_value(t, issue.note.source_path, model)
        testing.expect_value(t, issue.note.line, sample.line)
        testing.expect_value(t, issue.note.column, sample.column)
    }
}

@(test)
native_match_never_destructures_a_pointer_as_a_record :: proc(t: ^testing.T) {
    for ty in ([]string{"^Pool", "(ptr Pool)", "Ptr", "rawptr"}) {
        source := fmt.tprintf(`(package main)
(defstruct Pool [n: int])
(def Ptr ^Pool)
(defunion Choice [target: %s other: int])
(defn read [x: Choice] -> int (match x (Choice :target (Pool :n n)) n _ -1))`, ty)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, !ok && strings.contains(issue.message, "pattern at (Pool :n n)"), "%s: %s", ty, issue.message) { continue }
        testing.expect_value(t, source[issue.span.start:issue.span.end], "(Pool :n n)")
    }
}
