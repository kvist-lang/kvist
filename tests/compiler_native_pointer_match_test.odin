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
(def Secret Hidden)
(defunion ViaAlias [head: ^Secret other: int])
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
        {"m.Answer", "(m.Answer :secret _)", 7, 48},
        {"m.ViaAlias", "(m.ViaAlias :head p)", 11, 21},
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
    for sample in ([]struct{ty, pattern: string}{
        {"^Pool", "(Pool :n n)"}, {"(ptr Pool)", "(Pool :n n)"}, {"rawptr", "(Pool :n n)"},
        {"^Pool", "(^Pool :n n)"}, {"Ptr", "(Ptr :n n)"}, {"^Status", ".Ready"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Pool [n: int])
(def Ptr ^Pool)
(defenum Status [Ready Busy])
(defunion Choice [target: %s other: int])
(defn read [x: Choice] -> int (match x (Choice :target %s) 1 _ -1))`, sample.ty, sample.pattern)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, !ok && strings.contains(issue.message, "pattern at "), "%s: %s", sample.ty, issue.message) { continue }
        testing.expect_value(t, source[issue.span.start:issue.span.end], sample.pattern)
    }
}

@(test)
native_match_keeps_pointer_layers_and_scalar_spellings :: proc(t: ^testing.T) {
    for sample in ([]struct{spelling, emitted: string}{
        {"^^Pool-Name", "^^Pool_Name"},
        {"(ptr (ptr Pool-Name))", "^^Pool_Name"},
        {"^char", "^rune"},
        {"(ptr float)", "^f64"},
        {"^[]byte", "^[]byte"},
        {"(ptr (slice byte))", "^[]byte"},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Pool-Name [n: int])
(defunion Choice [target: %s other: int])
(defn get-target [x: Choice] -> %s (match x (Choice :target p) p _ nil))`, sample.spelling, sample.spelling)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", sample.spelling, issue.message) { continue }
        testing.expect(t, strings.contains(output, fmt.tprintf("case %s:", sample.emitted)), output)
    }
}

@(test)
native_match_rechecks_pointer_visibility_after_import_edits :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-pointer-edit-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    model := fmt.tprintf("%s/model/model.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/model", dir)) == nil) { return }
    if !testing.expect(t, os.make_directory(cache) == nil) { return }
    // The client's unrelated Pool must never satisfy the qualified lookup.
    source :: `(package main)
(import m "model")
(defstruct Pool [other: bool])
(defn read [x: m.Choice] -> int (match x (m.Choice :ref p) p^.n _ -1))`
    if !testing.expect(t, os.write_entire_file_from_string(main, source) == nil) { return }
    for private, i in ([]bool{false, false, true, false}) {
        library := fmt.tprintf(`(package model)
(%s Pool [n: int])
(def Base Pool)
(defunion Choice [ref: (ptr Base) other: int])`, "defstruct-" if private else "defstruct")
        if !testing.expect(t, os.write_entire_file_from_string(model, library) == nil) { return }
        inputs := [?]kvist.Import_Fingerprint{{model, 2 if private else 1}}
        result, issue, ok := kvist.compile_path_with_package_artifacts(
            main, nil, cache, imports_key = "visibility", import_inputs = inputs[:],
        )
        defer kvist.compile_error_delete(&issue)
        defer kvist.package_emit_result_delete(&result)
        if private {
            testing.expect(t, !ok && strings.contains(issue.message, "member type is private or unavailable"), issue.message)
        } else if testing.expect(t, ok, issue.message) {
            if i == 1 { testing.expect(t, result.packages_reused >= 2) }
            testing.expect(t, strings.contains(result.root.output, "case ^") &&
                              strings.contains(result.root.output, ".m__Base:"), result.root.output)
        }
    }
}
