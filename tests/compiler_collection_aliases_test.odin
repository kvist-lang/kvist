package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
collection_aliases_preserve_independent_owners_across_packages :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, err := os.make_directory_temp("", "kvist-collection-aliases-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/changes", dir)) == nil) { return }
    main := fmt.tprintf("%s/main.kvist", dir)
    changes := fmt.tprintf("%s/changes/changes.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(changes, `(package changes)
(defstruct Change [id: int])
(def Tx (dynamic Change))
(defn edits [id: int] -> Tx ([dynamic]Change [(Change id)]))
(defn accepted? [x: Change] -> bool (> x.id 0))
(defn id-of [x: Change] -> int x.id)
(defn selected [xs: Tx] -> Tx (into Tx (filter accepted?) xs))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import v "./changes")
(def Tx (dynamic v.Change))
(def Batch Tx)
(defn report []
  (let [a (v.edits 20)
        b (into a a)
        c (into Batch (filter v.accepted?) b)
        d (v.selected c)
        ids (map v.id-of d)]
    (println (count a) (count b) ids (transduce (map v.id-of) + 0 c))))`) == nil)
    code, issue, ok := kvist.compile_path(main)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for name in ([]string{"a", "b", "c", "d", "ids"}) {
        testing.expect_value(t, strings.count(code, fmt.tprintf("(&%s, &kvist_owner_", name)), 1)
    }
    testing.expect(t, strings.contains(code, "(a, a)"))
    testing.expect(t, strings.contains(code, "-> Batch {"))
    testing.expect(t, !strings.contains(code, " = false"))
}

@(test)
collection_aliases_preserve_slice_dependencies :: proc(t: ^testing.T) {
    source := `(package main)
(def Tx (dynamic int))
(def View []int)
(defn view [a: Tx] -> View (slice a 0))
(defn demo []
  (let [a ([dynamic]int [2 3 4])
        xs (view a)]
    (delete a)
    (println xs[0])))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect_value(t, len(result.warnings), 1) { return }
    testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect(t, strings.contains(result.warnings[0].message, "after owner `a`"))
    testing.expect(t, !strings.contains(result.output, "(&xs, &kvist_owner_"))
}

@(test)
collection_aliases_stop_at_distinct_types :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := `(package main)
(def Tx (dynamic int))
(def Distinct (distinct Tx))
(def Other Distinct)
(defn combine [a: Other] -> Tx (into a a))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(issue.message, "expected Reducible receiver, got Other"), issue.message)
}

@(test)
collection_aliases_track_make_literals_and_borrowed_identity :: proc(t: ^testing.T) {
    source := `(package main)
(def Tx (dynamic int))
(defn allocated [] -> Tx (make Tx 4))
(defn literal [] -> Tx (Tx [1 2 3]))
(defn echo [xs: Tx] -> Tx xs)
(defn demo []
  (let [a (make Tx 3)
        b (allocated)
        c (Tx [2 3])
        d (literal)
        typed: Tx [4 5]
        view (echo a)]
    (println (count a) (count view) b c d typed)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect(t, strings.contains(result.output, "#+feature dynamic-literals"))
    testing.expect(t, strings.contains(result.output, "c := Tx{2, 3}"))
    for name in ([]string{"a", "b", "c", "d", "typed"}) {
        testing.expect_value(t, strings.count(result.output, fmt.tprintf("(&%s, &kvist_owner_", name)), 1)
    }
    testing.expect(t, !strings.contains(result.output, "(&view, &kvist_owner_"))
}

@(test)
collection_aliases_clean_up_fresh_let_initializers :: proc(t: ^testing.T) {
    source := `(package main)
(def Tx (dynamic int))
(defn build [] -> Tx
  (let [outgoing (let [id 42] (Tx [id]))] outgoing))
(defn demo []
  (let [people (let [id 100] (Tx [id 101]))
        blank (let [n 2] (make Tx n))
        plain (let [x 7] ([dynamic]int [x]))
        view: Tx (let [same people] same)
        manual (let [y 8] (Tx [y])) :defer
        received (build)]
    (println (count people) blank plain view manual received)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    for name in ([]string{"people", "blank", "plain", "received"}) {
        testing.expect_value(t, strings.count(result.output, fmt.tprintf("(&%s, &kvist_owner_", name)), 1)
    }
    for name in ([]string{"view", "manual", "outgoing"}) {
        testing.expect(t, !strings.contains(result.output, fmt.tprintf("(&%s, &kvist_owner_", name)))
    }
    testing.expect_value(t, strings.count(result.output, "defer delete(manual)"), 1)
}

@(test)
block_arrays_lend_slices_to_readers :: proc(t: ^testing.T) {
    source := `(package main)
(def Tx (dynamic int))
(defn take-one [xs: []int] -> int xs[0])
(defn demo [original: Tx]
  (let [x (take-one (let [a 1] (Tx [a a])))
        y (take-one (let [alias original] alias))]
    (println x y)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(code, "return Tx{a, a}"))
    testing.expect(t, strings.contains(code, "take_one((kvist_thread_"))
    testing.expect_value(t, strings.count(code, "defer delete("), 1)

    for body in ([]string{"xs[:]", "(do (delete xs) ([]int []))"}) {
        bad := fmt.tprintf(`(package main)
(def Tx (dynamic int))
(defn keep [xs: []int] -> []int %s)
(defn escape [] -> []int (keep (let [a 1] (Tx [a]))))`, body)
        output, err, compiled := kvist.compile_source(bad)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !compiled && strings.contains(err.message, "Bind the array"), err.message)
    }
}

@(test)
let_initializers_isolate_sibling_scopes :: proc(t: ^testing.T) {
    source := `(package main)
(def Tx (dynamic int))
(defn main []
  (let [a (let [person 1] (Tx [person]))
        b (let [person 2] (Tx [person]))
        person (let [person 3] person)]
    (println a[0] b[0] person)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for name in ([]string{"a", "b", "person"}) {
        testing.expect(t, strings.contains(code, fmt.tprintf("}\n    %s := kvist_thread_", name)))
    }
    testing.expect_value(t, strings.count(code, "{\n        person := "), 3)
    testing.expect_value(t, strings.count(code, "delete(kvist_place^)"), 2)

    // A new outer buffer does not extend the life of local backing storage.
    for expr in ([]string{"(addr x)", "([dynamic]^int [(addr x)])"}) {
        view, err, compiled := kvist.compile_source(fmt.tprintf(`(package main)
(defn demo [] (let [p (let [x 1] %s)] (println p)))`, expr))
        defer delete(view)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, compiled && strings.contains(view, "x := 1\n    p := "), err.message)
    }
}
