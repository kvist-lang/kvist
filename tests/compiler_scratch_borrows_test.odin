package tests

import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

scratch_adapter :: `(package main)
(import "kvist:protocols" :refer [extend-type Callable])
(import coll "kvist:coll")
(import slice "core:slice")
(defstruct Scratch [n: int])
(defstruct Sink [saved: []int])
(defn offer [step: (fn [acc: $A x: []int] -> [next: A done?: bool]) init: A xs: Scratch] -> A
  (let [cell (zero [2]int)
        view cell[:]
        [next done?] (step init view)]
    (set! cell[0] -1)
    next))
(extend-type Scratch coll.Reducible (reduce-step offer))
`

@(test)
scratch_reduction_rejects_callback_escapes :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{body, place: string}{
        {`(defn save [s: ^Sink x: []int] -> ^Sink (set! s.saved x) s)
(defn bad [s: ^Sink] -> ^Sink (reduce save s (Scratch 3)))`, "s.saved"},
        {`(defn bad [s: ^Sink] -> ^Sink
  (reduce (fn [a: ^Sink x: []int] -> ^Sink
            (let [tail x[1:]] (set! a.saved tail))
            a) s (Scratch 3)))`, "a.saved"},
        {`(defn bad [s: ^Sink] -> ^Sink
  (reduce (fn [a: ^Sink x: []int] -> ^Sink
            (let [tail (zero []int)] (set! tail x) (set! a.saved tail))
            a) s (Scratch 3)))`, "a.saved"},
        {`(defn bad [s: ^Sink] -> int
  (transduce (take 1) (fn [n: int x: []int] -> int (set! s.saved x) n) 0 (Scratch 3)))`, "s.saved"},
        {`(defn bad [out: ^[dynamic][]int] -> int
  (reduce (fn [n: int x: []int] -> int (append out x) n) 0 (Scratch 3)))`, "out"},
        {`(defn bad [] -> []int
  (reduce (fn [a: []int x: []int] -> []int (reduced x)) (zero []int) (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (into [dynamic][]int (take 2) (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (map (fn [x: []int] -> []int x[:]) (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (take 1 (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (drop 1 (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (take-nth 2 (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (dedupe (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (interpose (zero []int) (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (take-while (fn [x: []int] -> bool true) (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (drop-while (fn [x: []int] -> bool false) (Scratch 3)))`, ""},
        {`(defn bad [] -> [dynamic][]int (filter (fn [x: []int] -> bool true) (Scratch 3)))`, ""},
        {`(defn bad [] -> []int (let [[x ok] (first (Scratch 3))] x))`, ""},
    }) {
        source := strings.concatenate({scratch_adapter, sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, sample.body) { continue }
        testing.expect(t, strings.contains(err.message, "borrowed reduction item"), err.message)
        testing.expect(t, strings.contains(err.message, "slice.clone"), err.message)
        if sample.place != "" { testing.expect_value(t, source[err.span.start:err.span.end], sample.place) }
    }
}

@(test)
scratch_reduction_keeps_independent_results :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: scratch_adapter + `
(defn snapshot [s: ^Sink x: []int] -> ^Sink
  (let [owned (slice.clone x)] (set! s.saved owned))
  s)
(defn save [s: ^Sink x: []int] -> ^Sink (set! s.saved x) s)
(defstruct Stable [items: []int])
(defn offer-stable [step: (fn [a: $A x: []int] -> [next: A done?: bool]) init: A xs: Stable] -> A
  (let [[next done?] (step init xs.items)] next))
(extend-type Stable coll.Reducible (reduce-step offer-stable))
(defn consume [s: ^Sink xs: Stable] -> int
  (let [a (reduce snapshot s (Scratch 3))
        b (reduce save s xs)
        values (into [dynamic]int (comp (map (fn [x: []int] -> int x[0])) (take 1)) (Scratch 3))]
    (transduce (take 1) (fn [n: int x: []int] -> int (+ n x[0])) 0 (Scratch 3))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
}

@(test)
scratch_reduction_points_to_imported_sink :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    dir, dir_err := os.make_directory_temp("", "kvist-scratch-*", context.allocator)
    if !testing.expect(t, dir_err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    root, _ := os.join_path({dir, "main.kvist"}, context.allocator)
    pkg, _ := os.join_path({dir, "writer"}, context.allocator)
    file, _ := os.join_path({pkg, "writer.kvist"}, context.allocator)
    defer delete(root)
    defer delete(pkg)
    defer delete(file)
    if !testing.expect(t, os.make_directory_all(pkg) == nil) { return }
    source, _ := strings.replace_all(scratch_adapter, "(package main)", "(package main)\n(import w \"writer\")", context.temp_allocator)
    source = strings.concatenate({source, `(defn main [] (let [s (zero w.Result)] (println (reduce w.feed (addr s) (Scratch 3)))))`}, context.temp_allocator)
    testing.expect(t, os.write_entire_file_from_string(root, source) == nil)
    testing.expect(t, os.write_entire_file_from_string(file, `(package writer)
(defstruct Result [view: []int])
(defn- save [s: ^Result value: []int] (set! s.view value))
(defn feed [s: ^Result x: []int] -> ^Result (save s x) s)`) == nil)
    output, err, ok := kvist.compile_path(root)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, !ok) { return }
    diagnostic := kvist.format_compile_error(root, source, err)
    defer delete(diagnostic)
    testing.expect(t, strings.contains(diagnostic, "writer.kvist:3:"), diagnostic)
    testing.expect(t, strings.contains(diagnostic, "s.view"), diagnostic)
}

@(test)
scratch_reduction_tracks_deferred_dynamic_storage :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{body: string, expires: bool}{
        {`(defn bad [] -> [dynamic][]int (into [dynamic][]int (take 1) (Scratch 2)))`, true},
        {`(defn ok [] -> int (reduce (fn [a: int x: []int] -> int (+ a x[0])) 0 (Scratch 2)))`, false},
        {`(defn owned [] -> [dynamic][]int
  (into [dynamic][]int (map (fn [x: []int] -> []int (slice.clone x))) (Scratch 2)))`, false},
    }) {
        prefix, _ := strings.replace_all(scratch_adapter, "(zero [2]int)", "(make [dynamic]int 2) :defer", context.temp_allocator)
        source := strings.concatenate({prefix, sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok != sample.expires, "%s - %s", sample.body, err.message)
        if !ok { testing.expect(t, strings.contains(err.message, "borrowed reduction item"), err.message) }
    }
}

@(test)
scratch_group_cannot_store_the_reused_view :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := scratch_adapter + `
(defn groups [size: int xs: (coll.Reducible $C $T)] -> (dynamic (dynamic T))
  (let [out (make (dynamic (dynamic T)))
        dst (addr out)]
    (discard (reduce (fn [n: int x: T] -> int
                       (append dst ([dynamic]T [x]))
                       (+ 1 n))
                0 xs))
    out))
(defn bad [] -> (dynamic (dynamic []int)) (groups 1 (Scratch 3)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, !ok, "nested output keeps a recycled slice") { return }
    testing.expect(t, strings.contains(err.message, "borrowed reduction item"), err.message)
    testing.expect_value(t, source[err.span.start:err.span.end], "(Scratch 3)")
}

@(test)
mapcat_reducible_respects_scratch_lifetime :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn scratch [n: int] -> Scratch (Scratch n))
(defstruct Stable [items: []int])
(defn offer-stable [step: (fn [a: $A x: []int] -> [next: A done?: bool]) init: A xs: Stable] -> A
  (let [[next _] (step init xs.items)] next))
(extend-type Stable coll.Reducible (reduce-step offer-stable))
(defn wrap [items: []int] -> Stable (Stable items))
(defstruct Wrapped [items: []int])
(defn offer-record [step: (fn [a: $A x: Stable] -> [next: A done?: bool]) init: A xs: Wrapped] -> A
  (let [[next _] (step init (Stable xs.items))] next))
(extend-type Wrapped coll.Reducible (reduce-step offer-record))
(defn records [items: []int] -> Wrapped (Wrapped items))
(defn width [items: []int] -> int (len items))
`
    for sample in ([]struct{body: string, escapes: bool}{
        {`(defn bad [ns: []int] -> [dynamic][]int (into [dynamic][]int (mapcat scratch) ns))`, true},
        {`(defn bad [ns: []int] -> []int
  (transduce (mapcat scratch) (fn [a: []int x: []int] -> []int (reduced x)) (zero []int) ns))`, true},
        {`(defn bad [ns: []int s: ^Sink] -> int
  (transduce (mapcat scratch) (fn [a: int x: []int] -> int (set! s.saved x) a) 0 ns))`, true},
        {`(defn bad [] -> [dynamic][]int (into [dynamic][]int (mapcat wrap) (Scratch 2)))`, true},
        {`(defn bad [] -> [dynamic]Stable (into [dynamic]Stable (mapcat records) (Scratch 2)))`, true},
        {`(defn ok [ns: []int] -> [dynamic]int (into [dynamic]int (comp (mapcat scratch) (map width)) ns))`, false},
        {`(defn ok [] -> int (transduce (comp (mapcat wrap) (map width)) + 0 (Scratch 2)))`, false},
        {`(defn ok [xs: [][]int] -> [dynamic][]int (into [dynamic][]int (mapcat wrap) xs))`, false},
    }) {
        source := strings.concatenate({prefix, sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == !sample.escapes && (ok || strings.contains(err.message, "borrowed reduction item")),
                        "%s: %s", sample.body, err.message)
    }
}
