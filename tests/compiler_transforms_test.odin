package tests

import "base:runtime"
import fmt "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
compile_vector_case_expression_clause_uses_source_equality :: proc(t: ^testing.T) {
    source := `(package main)

(defenum Method [Get Head Post])

(defn cost [method: Method] -> int
  (let [value (case method
                [.Get .Head] 1
                .Post 2
                3)]
    value))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, ".Get"), true)
    testing.expect_value(t, strings.contains(output, ".Head"), true)
}

@(test)
compile_eval_source_generates_scratch_main :: proc(t: ^testing.T) {
    source := `(package app)
(import fmt "core:fmt")

(defn add [a: int, b: int] -> int
  (+ a b))

(defn main []
  (fmt.println "ordinary main"))`

    output, err, ok := kvist.compile_eval_source(source, "(add 20 22)")
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

import fmt "core:fmt"

add :: proc(a, b: int) -> int {
    return (a) + (b)
}

main :: proc() {
    fmt.println(add(20, 22))
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_eval_source_can_emit_statement_runner :: proc(t: ^testing.T) {
    source := `(package main)
(import fmt "core:fmt")

(defn add [a: int, b: int] -> int
  (+ a b))`

    output, err, ok := kvist.compile_eval_source(source, "(fmt.println (add 1 2))", true)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

import fmt "core:fmt"

add :: proc(a, b: int) -> int {
    return (a) + (b)
}

main :: proc() {
    fmt.println(add(1, 2))
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_eval_source_prints_block_forms_as_statements :: proc(t: ^testing.T) {
    source := `(package main)
(import os "core:os")

(defn load-note [path: string] -> [data: []byte, err: os.Error]
  (os.read_entire_file path context.allocator))`

    output, err, ok := kvist.compile_eval_source(source, `(let [[data err] (load-note "tmp/kvist-note.txt")]
  (if (!= err nil)
    0
    (do
      (defer (delete data))
      (count data))))`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, `import os "core:os"`), true)
    testing.expect_value(t, strings.contains(output, "return os.read_entire_file(path, context.allocator)"), true)
    testing.expect_value(t, strings.contains(output, "load_note :: proc(path: string) -> (data: []byte, err: os.Error)"), true)
    testing.expect_value(t, strings.contains(output, `data, err := load_note("tmp/kvist-note.txt")`), true)
    testing.expect_value(t, strings.contains(output, "fmt.println(len(data))"), true)
}

@(test)
compile_eval_source_can_load_declaration_form :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct Greeting [
  message: string
])`

    output, err, ok := kvist.compile_eval_source(source, `(defstruct Greeting [
  message: string
])`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

Greeting :: struct {
    message: string,
}

main :: proc() {
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_eval_source_can_load_defstruct_declaration_form :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct Greeting
  "Greeting text."
  [message: string])`

    output, err, ok := kvist.compile_eval_source(source, `(defstruct Greeting
  "Greeting text."
  [message: string])`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

// Greeting text.
Greeting :: struct {
    message: string,
}

main :: proc() {
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_eval_source_can_load_main_defn_declaration_form :: proc(t: ^testing.T) {
    source := `(package main)
(import fmt "core:fmt")

(defn main []
  (fmt.println "hello"))`

    output, err, ok := kvist.compile_eval_source(source, `(defn main []
  (fmt.println "hello"))`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

import fmt "core:fmt"

main :: proc() {
    fmt.println("hello")
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_eval_source_reports_eval_origin :: proc(t: ^testing.T) {
    source := `(package main)

(defn add [a: int, b: int] -> int
  (+ a b))`

    _, err, ok := kvist.compile_eval_source(source, "(not 1 2)")
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.span.source, kvist.Source_Kind.Eval)

    formatted := kvist.format_eval_compile_error("app.kvist", source, "(not 1 2)", err)
    defer delete(formatted)
    expected := `app.kvist:<eval>:1:1: not expects one argument
  (not 1 2)
  ^
`
    testing.expect_value(t, formatted, expected)
}

@(test)
compile_explicit_refer_precedes_implicit_core_macros :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-core-refer-collision-*", context.allocator)
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    shadow_path, shadow_join_err := os.join_path({dir, "shadow.kvist"}, context.allocator)
    testing.expect_value(t, shadow_join_err == nil, true)
    if shadow_join_err != nil {
        return
    }
    defer delete(shadow_path)
    shadow_source := `(package shadow)

(defmacro len [x]
  (quasiquote 999))

(defmacro cond-> [x & forms]
  (quasiquote 123))

(defn empty? [n: int] -> bool (= n 7))

(defn count [n: int] -> int (+ n 100))`
    shadow_write_err := os.write_entire_file_from_string(shadow_path, shadow_source)
    testing.expect_value(t, shadow_write_err == nil, true)
    if shadow_write_err != nil {
        return
    }

    main_path, main_join_err := os.join_path({dir, "main.kvist"}, context.allocator)
    testing.expect_value(t, main_join_err == nil, true)
    if main_join_err != nil {
        return
    }
    defer delete(main_path)
    main_source := `(package main)
(import "./shadow" :refer [len cond-> empty? count])
(import core "kvist:core")

(defmacro arity [& args]
  (quasiquote (+ 900 (unquote (count args)))))

(defn invoke [count: (fn [n: int] -> int)] -> int
  (count 3))

(defn demo [] -> int
  (let [xs ([]int [1 2 3])
        first-count (count 5)
        count (fn [n: int] -> int n)
        second-count (count 4)]
    (+ first-count second-count (count 6) (core.count xs)
       (if (empty? 7) (len xs) 0) (arity 1 2 3)
       (cond-> 1 true (+ 1)) (core.cond-> 1 true (+ 1)))))`
    main_write_err := os.write_entire_file_from_string(main_path, main_source)
    testing.expect_value(t, main_write_err == nil, true)
    if main_write_err != nil {
        return
    }

    output, err, ok := kvist.compile_path(main_path)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    for expected in ([]string{
        "first_count := shadow__count(5)", "second_count := count(4)", "count(6)",
        "return count(3)", "shadow__empty_p(7)", "len(xs)", "kvist_cond_thread", "999", "123", "(900) + (3)",
    }) {
        testing.expect(t, strings.contains(output, expected), expected)
    }
    eval, eval_err, eval_ok := kvist.compile_eval_path(main_path, "(count 8)")
    testing.expect_value(t, eval_ok, true)
    if eval_ok {
        defer delete(eval)
        testing.expect_value(t, strings.contains(eval, "shadow__count(8)"), true)
    } else {
        defer delete(eval_err.message)
        testing.expect_value(t, eval_err.message, "")
    }
}

@(test)
compile_struct_types_reports_source_surface :: proc(t: ^testing.T) {
    source := `(package main)
(import soa "kvist:soa")

(defstruct Profile
  [name: string
   active?: bool
   favorite-key: string
   tags: (map string (struct []))
   scores: [dynamic]int
   window: []float])

(defn type-map [] -> map[string]string
  (soa.types 'Profile))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "\"tags\" = \"map[string]struct{}\""), true)
    testing.expect_value(t, strings.contains(output, "\"scores\" = \"[dynamic]int\""), true)
    testing.expect_value(t, strings.contains(output, "\"window\" = \"[]float\""), true)
    testing.expect_value(t, strings.contains(output, "\"active?\" = \"bool\""), true)
    testing.expect_value(t, strings.contains(output, "\"favorite-key\" = \"string\""), true)
}

@(test)
compile_vector_case_statement_clause_uses_source_equality :: proc(t: ^testing.T) {
    source := `(package main)

(defenum Method [
  Get
  Head
  Post
])

(defn read-method? [method: Method] -> bool
  (case method
    [.Get .Head] true
    false))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, ".Get"), true)
    testing.expect_value(t, strings.contains(output, ".Head"), true)
}

@(test)
reject_partial_source_form :: proc(t: ^testing.T) {
    source := `(package main)

(defenum Method [
  Get
  Post
])

(defn maybe-print [method: Method]
  (#partial switch method
    .Get (return)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer delete(err.message)
    testing.expect_value(t, err.message, "#partial is not Kvist syntax; use case or cond")
}

@(test)
reject_switch_source_form :: proc(t: ^testing.T) {
    source := `(package main)

(defn classify [n: int] -> string
  (switch n
    0 "zero"
    :else "other"))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer delete(err.message)
    testing.expect_value(t, err.message, "`switch` has been removed; use `case` for subject dispatch or `cond` for predicate branches")
}

@(test)
compile_tap_thread_steps :: proc(t: ^testing.T) {
    source := `(package main)
(import core "kvist:core")
(import arr "kvist:arr")
(import fmt "core:fmt")

(defn inc [x: int] -> int
  (+ x 1))

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn add [acc: int, x: int] -> int
  (+ acc x))

(defn main []
  (let [xs ([]int [1 2 3 4])
        answer (-> 41
                   inc
                   (tap> "answer"))
        mapped (->> xs
                    (arr.map inc)
                    (tap> "mapped"))
        total (->> xs
                   (arr.map inc)
                   (tap> "mapped")
                   (arr.filter even?)
                   (arr.reduce add 0))]
    (defer (delete mapped))
    (fmt.println answer total)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "fmt.print(\"answer\")"), true)
    testing.expect_value(t, strings.contains(output, "fmt.print(\"mapped\")"), true)
    testing.expect_value(t, strings.contains(output, "arr__map_impl(inc, (xs)[0:])"), true)
    // The tap initializer has its own temporaries. Check the owner
    // of the filtered array independently of the generated number.
    marker := strings.index(output, " := arr__filter_impl(")
    if !testing.expect(t, marker > 0) { return }
    start := strings.last_index(output[:marker], "\n")
    temp := strings.trim_space(output[start+1:marker])
    testing.expect(t, strings.has_prefix(temp, "kvist_thread_"))
    testing.expect_value(t, strings.count(output, fmt.tprintf("defer delete(%s)", temp)), 1)
    testing.expect_value(t, strings.contains(output, "fmt.println(kvist_tap"), true)
    testing.expect_value(t, strings.contains(output, "proc(xs: []int) -> [dynamic]int"), true)
    testing.expect_value(t, strings.contains(output, "tap_labeled_impl"), false)
    testing.expect_value(t, strings.contains(output, "arr__filter_impl("), true)
    testing.expect_value(t, strings.contains(output, "even_p,"), true)
    testing.expect_value(t, strings.contains(output, "total := arr__reduce_impl(add, 0,"), true)
}

@(test)
reject_returning_destructured_source_owned_result_from_with_temp_allocator :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-temp-owned-destructured-source-*", context.allocator)
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    pkg_dir, pkg_dir_err := os.join_path({dir, "support"}, context.allocator)
    testing.expect_value(t, pkg_dir_err == nil, true)
    if pkg_dir_err != nil {
        return
    }
    defer delete(pkg_dir)
    mk_pkg_err := os.make_directory_all(pkg_dir)
    testing.expect_value(t, mk_pkg_err == nil, true)
    if mk_pkg_err != nil {
        return
    }

    pkg_path, pkg_path_err := os.join_path({pkg_dir, "support.kvist"}, context.allocator)
    testing.expect_value(t, pkg_path_err == nil, true)
    if pkg_path_err != nil {
        return
    }
    defer delete(pkg_path)
    pkg_source := `(package support)
(import os "core:os")

(defn read-base [path: string] -> [data: []byte, err: os.Error] #force_inline
  (os.read_entire_file path context.allocator))`
    pkg_write_err := os.write_entire_file_from_string(pkg_path, pkg_source)
    testing.expect_value(t, pkg_write_err == nil, true)
    if pkg_write_err != nil {
        return
    }

    main_path, main_path_err := os.join_path({dir, "main.kvist"}, context.allocator)
    testing.expect_value(t, main_path_err == nil, true)
    if main_path_err != nil {
        return
    }
    defer delete(main_path)
    main_source := `(package main)
(import runtime "base:runtime")
(import support "support")

(defn bad [path: string] -> []byte
  (with-temp-allocator [allocator]
    (let [[data err] (support.read-base path)]
      data)))`
    main_write_err := os.write_entire_file_from_string(main_path, main_source)
    testing.expect_value(t, main_write_err == nil, true)
    if main_write_err != nil {
        return
    }

    _, err, ok := kvist.compile_path_with_map(main_path)
    testing.expect_value(t, ok, false)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
}

@(test)
reject_legacy_thread_helpers :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn main [xs: []int] -> int
  (->> xs
       (arr.rest)
       (count)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    source = `(package main)

(defstruct Request [
  path: string
])

(defn main [req: Request] -> int
  (-> req .path count))`

    {
        output_thread_first, err_thread_first, ok_thread_first := kvist.compile_source(source)
        testing.expect_value(t, ok_thread_first, true)
        if !ok_thread_first {
            testing.expect_value(t, err_thread_first.message, "")
            return
        }
        defer delete(output_thread_first)
    }
}

@(test)
compile_named_functional_transform_into_and_transduce :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Order [
  status: int
  amount: int
  discount: int
])

(defn paid? [order: Order] -> bool
  (= order.status 2))

(defn order-total [order: Order] -> int
  (- order.amount order.discount))

(defn positive? [x: int] -> bool
  (> x 0))

(deftransform paid-order-totals
  (comp
    (filter paid?)
    (map order-total)
    (filter positive?)))

(defn collect [orders: []Order] -> [dynamic]int
  (into [dynamic]int paid-order-totals orders))

(defn append [out: [dynamic]int, orders: []Order]
  (arr.into! out paid-order-totals orders))

(defn total [orders: []Order] -> int
  (transduce paid-order-totals + 0 orders))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "for kvist_item in kvist_source {"), true)
    testing.expect_value(t, strings.contains(output, "if paid_p(kvist_item) {"), true)
    testing.expect_value(t, strings.contains(output, " := order_total(kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "if positive_p(kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out, kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "(proc(kvist_out: ^[dynamic]int, kvist_source: []Order) {"), true)
    testing.expect_value(t, strings.contains(output, "append(kvist_out, kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc += kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "paid_order_totals ::"), false)
    testing.expect_value(t, strings.contains(output, "kvist-prim-dynamic-array-into"), false)
}

@(test)
compile_inline_functional_transform_into :: proc(t: ^testing.T) {
    source := `(package main)

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn inc [x: int] -> int
  (+ x 1))

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (comp
      (filter even?)
      (map inc))
    xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "if even_p(kvist_item) {"), true)
    testing.expect_value(t, strings.contains(output, " := inc(kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out, kvist_xform_"), true)
}

@(test)
compile_defiter_each_into_and_transduce_consumers :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct File_Source [
  items: []string
  index: int
])

(defn open-files [items: []string] -> File_Source
  (File_Source :items items :index 0))

(defn next-file [src: ^File_Source] -> [path: string ok: bool]
  (if (< src.index (count src.items))
    (let [path src.items[src.index]]
      (set! src.index (+ src.index 1))
      (return path true))
    (return "" false)))

(defn dispose-files [src: ^File_Source]
  (set! src.index 0))

(defn long-path? [path: string] -> bool
  (> (count path) 5))

(defn path-length [path: string] -> int
  (count path))

(defiter files [items: []string] -> File_Source :yield string
  :next next-file
  :dispose dispose-files
  (open-files items))

(defn total-name-length [items: []string] -> int
  (let [total 0]
    (for [path (files items)]
      (set! total (+ total (count path))))
    total))

(defn long-paths [items: []string] -> [dynamic]string
  (into [dynamic]string
    (comp
      (filter long-path?))
    (files items)))

(defn total-long-path-length [items: []string] -> int
  (transduce
    (comp
      (filter long-path?)
      (map path-length))
    + 0
    (files items)))

(defn total-long-path-length-for [items: []string] -> int
  (let [total 0]
    (for [length (files items) :transform (comp
                                            (filter long-path?)
                                            (map path-length))]
      (set! total (+ total length)))
    total))

(defn named-total-long-path-length-for [items: []string] -> int
  (let [total 0]
    (for [length (files items) :transform long-path-lengths]
      (set! total (+ total length)))
    total))

(defn indexed-total-long-path-length-for [items: []string] -> int
  (let [total 0]
    (for [idx length (files items) :transform long-path-lengths]
      (set! total (+ total idx length)))
    total))

(defn append-long-path-lengths [out: [dynamic]int, items: []string]
  (arr.into! out long-path-lengths (files items)))

(deftransform long-path-lengths
  (filter long-path?)
  (map path-length))

(defn total-long-path-length-named [items: []string] -> int
  (transduce
    long-path-lengths
    + 0
    (files items)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "files :: proc(items: []string) -> File_Source {"), true)
    testing.expect_value(t, strings.contains(output, "return open_files(items)"), true)
    testing.expect_value(t, strings.contains(output, "defer dispose_files(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "path, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, " := next_file(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "if !kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "(proc(kvist_source_arg_1: []string) -> [dynamic]string {"), true)
    testing.expect_value(t, strings.contains(output, "kvist_source := files(kvist_source_arg_1)"), true)
    testing.expect_value(t, strings.contains(output, "defer dispose_files(&kvist_source)\n        kvist_out := make([dynamic]string)"), true)
    testing.expect_value(t, strings.contains(output, "if long_path_p(kvist_item) {"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out, kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "(proc(kvist_source_arg_1: []string, kvist_init: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "defer dispose_files(&kvist_source)\n        kvist_acc := kvist_init"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc := kvist_init"), true)
    testing.expect_value(t, strings.contains(output, " := path_length(kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc += kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "length := kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "total = (total) + (length)"), true)
    testing.expect_value(t, strings.contains(output, "idx := 0"), true)
    testing.expect_value(t, strings.contains(output, "total = (total) + (idx) + (length)"), true)
    testing.expect_value(t, strings.contains(output, "idx += 1"), true)
    testing.expect_value(t, strings.contains(output, "(proc(kvist_out: ^[dynamic]int, kvist_source_arg_1: []string) {"), true)
    testing.expect_value(t, strings.contains(output, "append(kvist_out, kvist_xform_"), true)
}

@(test)
compile_thread_start_result_and_detach :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn zero [] -> int
  5)

(defn combine [a: int, b: int, c: int] -> int
  (+ a b c))

(defn notify [user-id: int]
  (println user-id))

(defn demo [] -> int
  (let [zero-task (p.start zero)
        combine-task (p.start combine 1 2 3)]
    (p.detach notify 99)
    (+ (p.result zero-task) (p.result combine-task))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "import chan \"core:sync/chan\""), true)
    testing.expect_value(t, strings.contains(output, "import thread \"core:thread\""), true)
    testing.expect_value(t, strings.contains(output, "zero_task := thread_start_zero_void_int()"), true)
    testing.expect_value(t, strings.contains(output, "combine_task := thread_start_combine_int_int_int_int(1, 2, 3)"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_notify_int(99)"), true)
    testing.expect_value(t, strings.contains(output, "return (p__result_impl(zero_task)) + (p__result_impl(combine_task))"), true)
    testing.expect_value(t, strings.contains(output, "parallel_Task :: struct($T: typeid)"), true)
    testing.expect_value(t, strings.contains(output, "result: chan.Chan(T),"), true)
    testing.expect_value(t, strings.contains(output, "thread: ^thread.Thread,"), true)
    testing.expect_value(t, strings.contains(output, "thread_Start_Data_zero_void_int :: struct"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, zero())"), true)
    testing.expect_value(t, strings.contains(output, "thread_start_zero_void_int :: proc() -> parallel_Task(int)"), true)
    testing.expect_value(t, strings.contains(output, "thread_Start_Data_combine_int_int_int_int :: struct"), true)
    testing.expect_value(t, strings.contains(output, "a: int,"), true)
    testing.expect_value(t, strings.contains(output, "b: int,"), true)
    testing.expect_value(t, strings.contains(output, "c: int,"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, combine(data.a, data.b, data.c))"), true)
    testing.expect_value(t, strings.contains(output, "thread_start_combine_int_int_int_int :: proc(a: int, b: int, c: int) -> parallel_Task(int)"), true)
    testing.expect_value(t, strings.contains(output, "thread.create_and_start_with_poly_data(data, thread_start_worker_combine_int_int_int_int)"), true)
    testing.expect_value(t, strings.contains(output, "p__result_impl :: #force_inline proc(task: parallel_Task($T)) -> T"), true)
    testing.expect_value(t, strings.contains(output, "parallel_result :: proc"), false)
    testing.expect_value(t, strings.contains(output, "thread.join(task.thread)"), true)
    testing.expect_value(t, strings.contains(output, "thread.destroy(task.thread)"), true)
    testing.expect_value(t, strings.contains(output, "free(task.data)"), true)
    testing.expect_value(t, strings.contains(output, "chan.destroy(task.result)"), true)
    testing.expect_value(t, strings.contains(output, "thread_Detach_Data_notify_int :: struct"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_worker_notify_int :: proc(data: ^thread_Detach_Data_notify_int)"), true)
    testing.expect_value(t, strings.contains(output, "notify(data.user_id)"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_notify_int :: proc(user_id: int)"), true)
    testing.expect_value(t, strings.contains(output, "thread.create_and_start_with_poly_data(data, thread_detach_worker_notify_int, nil, .Normal, true)"), true)
    testing.expect_value(t, strings.contains(output, "assert(false, \"thread-detach could not start worker thread\")"), true)
}

@(test)
compile_parallel_repeated_start_reuses_helper :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [] -> int
  (let [a (p.start square 1)
        b (p.start square 2)
        c (p.start square 3)]
    (+ (p.result a) (p.result b) (p.result c))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "a := thread_start_square_int_int(1)"), true)
    testing.expect_value(t, strings.contains(output, "b := thread_start_square_int_int(2)"), true)
    testing.expect_value(t, strings.contains(output, "c := thread_start_square_int_int(3)"), true)
    testing.expect_value(t, count_substring(output, "thread_start_square_int_int :: proc(x: int) -> parallel_Task(int)"), 1)
    testing.expect_value(t, count_substring(output, "thread_start_worker_square_int_int :: proc(data: ^thread_Start_Data_square_int_int)"), 1)
}

@(test)
compile_thread_map_named_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> [dynamic]int
  (p.map square xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "import os \"core:os\""), true)
    testing.expect_value(t, strings.contains(output, "return p__map_impl(square, xs, 0)"), true)
    testing.expect_value(t, strings.contains(output, "p__map_impl :: #force_inline proc(f: proc(x: $T) -> $U, xs: []T, requested_worker_count: int) -> [dynamic]U"), true)
    testing.expect_value(t, strings.contains(output, "p__map_worker :: proc(f: proc(x: $T) -> $U, xs: []T, out: ^[dynamic]U, start, step: int) -> bool"), true)
    testing.expect_value(t, strings.contains(output, "(out^)[i] = f((xs)[i])"), true)
    testing.expect_value(t, strings.contains(output, "out := make([dynamic]U, len(xs))"), true)
    testing.expect_value(t, strings.contains(output, "worker_count := requested_worker_count"), true)
    testing.expect_value(t, strings.contains(output, "worker_count = (os.get_processor_core_count()) - (1)"), true)
    testing.expect_value(t, strings.contains(output, "if (worker_count) > (16)"), true)
    testing.expect_value(t, strings.contains(output, "if (worker_count) > (source_count)"), true)
    testing.expect_value(t, strings.contains(output, "append(&tasks, thread_start_p__map_worker_"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, p__map_worker(data.f, data.xs, data.out, data.start, data.step))"), true)
    testing.expect_value(t, strings.contains(output, "_ = p__result_impl((tasks)[i])"), true)
    testing.expect_value(t, strings.contains(output, "thread.join(task.thread)"), true)
    testing.expect_value(t, strings.contains(output, "thread.destroy(task.thread)"), true)
    testing.expect_value(t, strings.contains(output, "free(task.data)"), true)
    testing.expect_value(t, strings.contains(output, "kvist_owner^ = false; return kvist_value"), false)
    testing.expect_value(t, strings.contains(output, "thread_map_square_int_int"), false)
}

@(test)
compile_thread_map_reuses_helper :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> int
  (let [a (p.map square xs)
        b (p.map square xs)]
    (defer (delete a))
    (defer (delete b))
    (+ (count a) (count b))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, count_substring(output, "p__map_impl :: #force_inline proc(f: proc(x: $T) -> $U, xs: []T, requested_worker_count: int) -> [dynamic]U"), 1)
    testing.expect_value(t, count_substring(output, "p__map_worker :: proc(f: proc(x: $T) -> $U, xs: []T, out: ^[dynamic]U, start, step: int) -> bool"), 1)
    testing.expect_value(t, strings.contains(output, "thread_start_worker_p__map_worker_"), true)
    testing.expect_value(t, strings.contains(output, "thread_map_square_int_int"), false)
}

@(test)
compile_thread_map_with_worker_count :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> [dynamic]int
  (p.map-with {:workers 4} square xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "return p__map_impl(square, xs, 4)"), true)
    testing.expect_value(t, strings.contains(output, "p__map_impl :: #force_inline proc(f: proc(x: $T) -> $U, xs: []T, requested_worker_count: int) -> [dynamic]U"), true)
    testing.expect_value(t, strings.contains(output, "thread_map_square_int_int"), false)
}

@(test)
compile_thread_map_and_map_with_reuse_helper :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> int
  (let [a (p.map square xs)
        b (p.map-with {:workers 2} square xs)]
    (defer (delete a))
    (defer (delete b))
    (+ (count a) (count b))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "a := p__map_impl(square, xs, 0)"), true)
    testing.expect_value(t, strings.contains(output, "b := p__map_impl(square, xs, 2)"), true)
    testing.expect_value(t, count_substring(output, "p__map_impl :: #force_inline proc(f: proc(x: $T) -> $U, xs: []T, requested_worker_count: int) -> [dynamic]U"), 1)
    testing.expect_value(t, count_substring(output, "p__map_worker :: proc(f: proc(x: $T) -> $U, xs: []T, out: ^[dynamic]U, start, step: int) -> bool"), 1)
    testing.expect_value(t, strings.contains(output, "thread_map_square_int_int"), false)
}

@(test)
reject_thread_start_wrong_arity :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn combine [a: int, b: int] -> int
  (+ a b))

(defn demo [] -> int
  (p.result (p.start combine 1)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "thread-start worker combine expects 2 arguments, got 1")
}

@(test)
compile_thread_start_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [] -> int
  (p.result (p.start (fn [x: int] -> int
                       (+ x 1))
                     1)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "return p__result_impl(thread_start_inline_"), true)
    testing.expect_value(t, strings.contains(output, "(1))"), true)
    testing.expect_value(t, strings.contains(output, "thread_start_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, " :: proc(x: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "thread_Start_Data_inline_"), true)
    testing.expect_value(t, strings.contains(output, "x: int,"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, thread_start_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, "(data.x))"), true)
    testing.expect_value(t, strings.contains(output, "thread_start_inline_"), true)
    testing.expect_value(t, strings.contains(output, " :: proc(x: int) -> parallel_Task(int)"), true)
}

@(test)
compile_thread_start_with_captured_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [] -> int
  (let [offset 10
        task (p.start (fn [x: int] -> int
                        (+ x offset))
                      5)]
    (p.result task)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "task := thread_start_inline_"), true)
    testing.expect_value(t, strings.contains(output, "(offset, 5)"), true)
    testing.expect_value(t, strings.contains(output, "thread_start_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, " :: proc(offset: int, x: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "offset: int,"), true)
    testing.expect_value(t, strings.contains(output, "x: int,"), true)
    testing.expect_value(t, strings.contains(output, "data.offset = offset"), true)
    testing.expect_value(t, strings.contains(output, "data.x = x"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, thread_start_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, "(data.offset, data.x))"), true)
    testing.expect_value(t, strings.contains(output, "thread_start_inline_"), true)
    testing.expect_value(t, strings.contains(output, " :: proc(offset: int, x: int) -> parallel_Task(int)"), true)
}

@(test)
reject_thread_start_inline_without_return_value :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [] -> int
  (p.result (p.start (fn []
                       (println 1)))))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "thread-start inline worker must return exactly one value")
}

@(test)
reject_thread_detach_return_value :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn compute [x: int] -> int
  x)

(defn demo []
  (p.detach compute 1))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "thread-detach worker must not return a value")
}

@(test)
compile_thread_detach_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo []
  (p.detach (fn []
              (println 42))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "thread_detach_inline_"), true)
    testing.expect_value(t, strings.contains(output, "()"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, " :: proc() {"), true)
    testing.expect_value(t, strings.contains(output, "thread_Detach_Data_inline_"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_worker_inline_"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, "thread.create_and_start_with_poly_data(data, thread_detach_worker_inline_"), true)
}

@(test)
compile_thread_detach_with_captured_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn observe [x: int]
  (println x))

(defn demo []
  (let [offset 10]
    (p.detach (fn [x: int]
                (observe (+ x offset)))
              5)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "thread_detach_inline_"), true)
    testing.expect_value(t, strings.contains(output, "(offset, 5)"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, " :: proc(offset: int, x: int) {"), true)
    testing.expect_value(t, strings.contains(output, "offset: int,"), true)
    testing.expect_value(t, strings.contains(output, "x: int,"), true)
    testing.expect_value(t, strings.contains(output, "data.offset = offset"), true)
    testing.expect_value(t, strings.contains(output, "data.x = x"), true)
    testing.expect_value(t, strings.contains(output, "thread_detach_callback_inline_"), true)
    testing.expect_value(t, strings.contains(output, "(data.offset, data.x)"), true)
}

@(test)
reject_thread_detach_inline_return_value :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo []
  (p.detach (fn [] -> int
              1)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "thread-detach inline worker must not return a value")
}

@(test)
compile_thread_map_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [xs: []int] -> [dynamic]int
  (p.map (fn [x: int] -> int
           (+ x 1))
         xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "return p__map_impl("), true)
    testing.expect_value(t, strings.contains(output, "proc(x: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "append(&tasks, thread_start_p__map_worker"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, p__map_worker(data.f, data.xs, data.out, data.start, data.step))"), true)
    testing.expect_value(t, strings.contains(output, "thread_map_"), false)
}

@(test)
compile_callbacks_with_named_multi_returns :: proc(t: ^testing.T) {
    source := `(package main)

(defn apply-optional
  [f: (fn [x: int] -> [value: int, ok: bool]), x: int]
  -> [value: int, ok: bool]
  (f x))

(defn square-even [x: int] -> [value: int, ok: bool]
  (return (* x x) (= (% x 2) 0)))

(defn named [] -> [value: int, ok: bool]
  (apply-optional square-even 4))

(defn inline [] -> [value: int, ok: bool]
  (apply-optional
    (fn [x: int] -> [value: int, ok: bool]
      (return (+ x 1) true))
    4))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "apply_optional(square_even, 4)"), true)
    testing.expect_value(t, strings.contains(output, "proc(x: int) -> (value: int, ok: bool)"), true)
}

@(test)
compile_thread_map_with_captured_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [xs: []int] -> [dynamic]int
  (let [offset 10]
    (p.map-with {:workers 2}
      (fn [x: int] -> int
        (+ x offset))
      xs)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "p__map_impl__kvist_capture_0_1"), true)
    testing.expect_value(t, strings.contains(output, "proc(offset: int, x: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "p__map_worker__kvist_capture_0_1"), true)
    testing.expect_value(t, strings.contains(output, "data.kvist_capture_1 = kvist_capture_1"), true)
    testing.expect_value(t, strings.contains(output, "p__map_worker__kvist_capture_0_1(data.f, data.kvist_capture_1, data.xs, data.out, data.start, data.step)"), true)
    testing.expect_value(t, strings.contains(output, "f(kvist_capture_1, (xs)[i])"), true)
    testing.expect_value(t, strings.contains(output, "thread_map_"), false)
}

@(test)
reject_thread_map_multi_arg_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn add [a: int, b: int] -> int
  (+ a b))

(defn demo [xs: []int] -> [dynamic]int
  (p.map add xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "expected proc(x: int) -> int callback, got proc(int, int) -> int")
}

@(test)
reject_thread_map_inline_multi_arg_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [xs: []int] -> [dynamic]int
  (p.map (fn [a: int, b: int] -> int
           (+ a b))
         xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "expected proc(x: int) -> int callback, got proc(int, int) -> int")
}

@(test)
reject_thread_map_source_type_mismatch :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []f64] -> [dynamic]int
  (p.map square xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "expected proc(x: f64) -> int callback, got proc(int) -> int")
}

@(test)
reject_thread_map_with_non_brace_options :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> [dynamic]int
  (p.map-with 4 square xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "while expanding macro p__map-with: parallel.map-with expects options like {:workers n}")
}

@(test)
reject_thread_map_with_missing_workers :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> [dynamic]int
  (p.map-with {} square xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "while expanding macro p__map-with: parallel.map-with expects {:workers n}")
}

@(test)
reject_thread_map_with_unknown_option :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int] -> [dynamic]int
  (p.map-with {:threads 4} square xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "while expanding macro p__map-with: parallel.map-with unknown option: threads")
}

@(test)
compile_thread_for_named_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn record [x: int]
  (println x))

(defn demo [xs: []int]
  (p.for record xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "p__for_impl(record, xs, 0)"), true)
    testing.expect_value(t, strings.contains(output, "p__for_impl :: #force_inline proc(f: proc(x: $T), xs: []T, requested_worker_count: int)"), true)
    testing.expect_value(t, strings.contains(output, "p__for_worker :: proc(f: proc(x: $T), xs: []T, start, step: int) -> bool"), true)
    testing.expect_value(t, strings.contains(output, "f((xs)[i])"), true)
    testing.expect_value(t, strings.contains(output, "worker_count = (os.get_processor_core_count()) - (1)"), true)
    testing.expect_value(t, strings.contains(output, "if (worker_count) > (16)"), true)
    testing.expect_value(t, strings.contains(output, "append(&tasks, thread_start_p__for_worker_"), true)
    testing.expect_value(t, strings.contains(output, "chan.send(data.result, p__for_worker(data.f, data.xs, data.start, data.step))"), true)
    testing.expect_value(t, strings.contains(output, "thread.join(task.thread)"), true)
    testing.expect_value(t, strings.contains(output, "free(task.data)"), true)
    testing.expect_value(t, strings.contains(output, "thread_for_record_int"), false)
}

@(test)
compile_thread_for_with_captured_inline_worker :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [xs: []int]
  (let [offset 10]
    (p.for-with {:workers 2}
      (fn [x: int]
        (println (+ x offset)))
      xs)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "p__for_impl__kvist_capture_0_1"), true)
    testing.expect_value(t, strings.contains(output, "proc(offset: int, x: int) {"), true)
    testing.expect_value(t, strings.contains(output, "p__for_worker__kvist_capture_0_1"), true)
    testing.expect_value(t, strings.contains(output, "data.kvist_capture_1 = kvist_capture_1"), true)
    testing.expect_value(t, strings.contains(output, "p__for_worker__kvist_capture_0_1(data.f, data.kvist_capture_1, data.xs, data.start, data.step)"), true)
    testing.expect_value(t, strings.contains(output, "f(kvist_capture_1, (xs)[i])"), true)
    testing.expect_value(t, strings.contains(output, "thread_for_"), false)
}

@(test)
reject_thread_for_return_value :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn square [x: int] -> int
  (* x x))

(defn demo [xs: []int]
  (p.for square xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "expected proc(x: int) callback, got proc(int) -> int")
}

@(test)
reject_thread_for_inline_return_value :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn demo [xs: []int]
  (p.for (fn [x: int] -> int
            x)
          xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "expected proc(x: int) callback, got proc(int) -> int")
}

@(test)
reject_thread_for_with_unknown_option :: proc(t: ^testing.T) {
    source := `(package main)
(import p "kvist:parallel")

(defn record [x: int]
  (println x))

(defn demo [xs: []int]
  (p.for-with {:threads 4} record xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)
    testing.expect_value(t, err.message, "while expanding macro p__for-with: parallel.for-with unknown option: threads")
}

@(test)
compile_functional_transform_field_selectors :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct User [
  age: int
  active?: bool
])

(deftransform active-ages
  (comp
    (filter .active?)
    (map .age)))

(defn values [users: []User] -> [dynamic]int
  (into [dynamic]int active-ages users))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "if kvist_item.active_p {"), true)
    testing.expect_value(t, strings.contains(output, " := kvist_item.age"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out, kvist_xform_"), true)
}

@(test)
compile_functional_transform_map_indexed :: proc(t: ^testing.T) {
    source := `(package main)

(defn add-index [i: int x: int] -> int
  (+ i x))

(deftransform indexed
  (filter even?)
  (map-indexed add-index))

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn total [xs: []int] -> int
  (transduce indexed + 0 xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, " := 0"), true)
    testing.expect_value(t, strings.contains(output, "add_index(kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, " += 1"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
}

@(test)
compile_functional_transform_inline_fn_callbacks :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn keep-large [x: int] -> [value: int, ok: bool]
  (if (> x 10)
    (return x true)
    (return 0 false)))

(defn collect [xs: []int] -> [dynamic]int
  (let [limit 2
        offset 1]
    (into [dynamic]int
      (comp
        (filter (fn [x: int] -> bool (> x limit)))
        (map (fn [x: int] -> int (+ x offset))))
      xs)))

(defn append [out: [dynamic]int, xs: []int]
  (let [limit 2]
    (arr.into! out
      (filter (fn [x: int] -> bool (> x limit)))
      xs)))

(defn total [xs: []int] -> int
  (let [limit 2
        offset 1]
    (transduce
      (comp
        (filter (fn [x: int] -> bool (> x limit)))
        (map (fn [x: int] -> int (+ x offset))))
      + 0 xs)))

(defn weighted-total [xs: []int] -> int
  (let [scale 3]
    (transduce
      (filter (fn [x: int] -> bool (> x 1)))
      (fn [acc: int, x: int] -> int (+ acc (* x scale)))
      0 xs)))

(defn indexed-total [xs: []int] -> int
  (let [offset 10]
    (transduce
      (map-indexed (fn [i: int, x: int] -> int (+ i x offset)))
      + 0 xs)))

(defn kept [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (keep (fn [x: int] -> [value: int, ok: bool]
            (if (> x 10)
              (return x true)
              (return 0 false))))
    xs))

(defn loop-total [xs: []int] -> int
  (let [limit 2
        total 0]
    (for [x xs :transform (filter (fn [x: int] -> bool (> x limit)))]
      (set! total (+ total x)))
    total))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

	testing.expect_value(t, strings.contains(output, "proc(limit: int, x: int) -> bool"), true)
	testing.expect_value(t, strings.contains(output, "proc(offset: int, x: int) -> int"), true)
	testing.expect_value(t, strings.contains(output, "proc(scale: int, acc: int, x: int) -> int"), true)
	testing.expect_value(t, strings.contains(output, "proc(offset: int, i: int, x: int) -> int"), true)
    testing.expect_value(t, strings.contains(output, "-> (value: int, ok: bool)"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
    testing.expect_value(t, strings.contains(output, "append(kvist_out, kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out, kvist_xform_"), true)
}

@(test)
compile_defiter_transform_inline_fn_callbacks :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct Num_Source [
  xs: []int
  idx: int
])

(defn next-num [src: ^Num_Source] -> [value: int ok: bool]
  (if (< src.idx (count src.xs))
    (let [value src.xs[src.idx]]
      (set! src.idx (+ src.idx 1))
      (return value true))
    (return 0 false)))

(defiter nums [xs: []int] -> Num_Source :yield int
  :next next-num
  (Num_Source :xs xs :idx 0))

(defn total [xs: []int] -> int
  (let [limit 2
        offset 1]
    (transduce
      (comp
        (filter (fn [x: int] -> bool (> x limit)))
        (map (fn [x: int] -> int (+ x offset))))
      + 0
      (nums xs))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "(proc(limit: int, offset: int, kvist_source_arg_1: []int, kvist_init: int) -> int"), true)
    testing.expect_value(t, strings.contains(output, "proc(limit: int, x: int) -> bool"), true)
    testing.expect_value(t, strings.contains(output, "proc(offset: int, x: int) -> int"), true)
    testing.expect_value(t, strings.contains(output, "next_num(&kvist_source)"), true)
}

@(test)
compile_functional_transform_map_value_sources :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn positive? [x: int] -> bool
  (> x 0))

(defn inc [x: int] -> int
  (+ x 1))

(deftransform positive-increments
  (filter positive?)
  (map inc))

(defn collect [lookup: map[string]int] -> [dynamic]int
  (into [dynamic]int positive-increments lookup))

(defn append-values [out: [dynamic]int, lookup: map[string]int]
  (arr.into! out positive-increments lookup))

(defn total [lookup: map[string]int] -> int
  (transduce positive-increments + 0 lookup))

(defn loop-total [lookup: map[string]int] -> int
  (let [total 0]
    (for [value lookup :transform positive-increments]
      (set! total (+ total value)))
    total))

(defn loop-key-total [lookup: map[string]int] -> int
  (let [total 0]
    (for [key value lookup :transform positive-increments]
      (set! total (+ total (count key)))
      (set! total (+ total value)))
    total))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "for _, kvist_item in kvist_source {"), true)
    testing.expect_value(t, strings.contains(output, "for _, kvist_item in lookup {"), true)
    testing.expect_value(t, strings.contains(output, "for key, kvist_item in lookup {"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out,"), true)
    testing.expect_value(t, strings.contains(output, "append(kvist_out,"), true)
}

@(test)
compile_functional_transform_map_entry_sources :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")
(import map "kvist:map")

(defn entry-score [entry: (map.entry string int)] -> int
  (+ (count entry.key) entry.value))

(defn keep-positive-entry? [entry: (map.entry string int)] -> bool
  (> entry.value 0))

(deftransform entry-scores
  (filter keep-positive-entry?)
  (map entry-score))

(defn collect [lookup: map[string]int] -> [dynamic]int
  (into [dynamic]int entry-scores (map.entries lookup)))

(defn bump-entry [entry: (map.entry string int)] -> (map.entry string int)
  ((map.entry string int) :key entry.key :value (+ entry.value 1)))

(defn collect-map [lookup: map[string]int] -> map[string]int
  (into map[string]int
    (comp
      (filter keep-positive-entry?)
      (map bump-entry))
    (map.entries lookup)))

(defn collect-map-inline [lookup: map[string]int] -> map[string]int
  (into map[string]int
    (map (fn [entry: (map.entry string int)] -> (map.entry string int)
           ((map.entry string int) :key entry.key :value (+ entry.value 1))))
    (map.entries lookup)))

(defn collect-inferred-empty [] -> map[string]int
  (let [lookup (map.empty string int)]
    (defer (delete lookup))
    (map.assoc! lookup "a" 1)
    (into map[string]int (map bump-entry) (map.entries lookup))))

(defn collect-inferred-of [] -> map[string]int
  (let [lookup (map.of string int {"a" 1})]
    (defer (delete lookup))
    (into map[string]int (map bump-entry) (map.entries lookup))))

(defn append-values [out: [dynamic]int, lookup: map[string]int]
  (arr.into! out entry-scores (map.entries lookup)))

(defn total [lookup: map[string]int] -> int
  (transduce entry-scores + 0 (map.entries lookup)))

(defn loop-total [lookup: map[string]int] -> int
  (let [total 0]
    (for [entry (map.entries lookup) :transform entry-scores]
      (set! total (+ total entry)))
    total))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "import map__raw "), true)
    testing.expect_value(t, strings.contains(output, "entry_score :: proc(entry: map__raw.entry(string, int)) -> int"), true)
    testing.expect_value(t, strings.contains(output, "for key, value in kvist_source {"), true)
    testing.expect_value(t, strings.contains(output, "kvist_item := map__raw.entry(string, int){key = key, value = value}"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out,"), true)
    testing.expect_value(t, strings.contains(output, "kvist_out[(kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, ").key] = (kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, ").value"), true)
    testing.expect_value(t, strings.contains(output, "kvist_out := make(map[string]int, len(kvist_source))"), true)
    testing.expect_value(t, strings.contains(output, "append(kvist_out,"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
    testing.expect_value(t, strings.contains(output, "kvist-prim-map-entries"), false)
}

@(test)
compile_functional_transform_min_max_reducers :: proc(t: ^testing.T) {
    source := `(package main)

(defn smallest [xs: []int] -> int
  (transduce (filter (fn [x: int] -> bool (> x 0))) min 999 xs))

(defn largest [xs: []int] -> int
  (transduce (filter (fn [x: int] -> bool (> x 0))) max 0 xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "if kvist_item < kvist_acc { kvist_acc = kvist_item }"), true)
    testing.expect_value(t, strings.contains(output, "if kvist_item > kvist_acc { kvist_acc = kvist_item }"), true)
}

@(test)
compile_functional_transform_reduced_reducer :: proc(t: ^testing.T) {
    source := `(package main)

(defn stop-at [xs: []int] -> int
  (transduce (filter (fn [x: int] -> bool (> x 0)))
    (fn [sum: int, x: int] -> int
      (if (> (+ sum x) 10)
        (reduced (+ sum x))
        (+ sum x)))
    0 xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "sum := kvist_acc"), true)
    testing.expect_value(t, strings.contains(output, "x := kvist_item"), true)
    testing.expect_value(t, strings.contains(output, "if ((sum) + (x)) > (10) { return (sum) + (x) } else { kvist_acc = (sum) + (x) }"), true)
}

@(test)
compile_functional_transform_reduced_reducer_let :: proc(t: ^testing.T) {
    source := `(package main)

(defn stop-at [xs: []int] -> int
  (transduce (filter (fn [x: int] -> bool (> x 0)))
    (fn [sum: int, x: int] -> int
      (let [next (+ sum x)]
        (if (> next 10)
          (reduced next)
          next)))
    0 xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "next := (sum) + (x)"), true)
    testing.expect_value(t, strings.contains(output, "if (next) > (10) { return next } else { kvist_acc = next }"), true)
}

@(test)
compile_functional_transform_into_set :: proc(t: ^testing.T) {
    source := `(package main)

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn collect [xs: []int] -> (map int (struct []))
  (into (map int (struct [])) (filter even?) xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "collect :: proc(xs: []int) -> map[int]struct{} {"), true)
    testing.expect_value(t, strings.contains(output, "kvist_out := make(map[int]struct{}, len(kvist_source))"), true)
    testing.expect_value(t, strings.contains(output, "kvist_out[kvist_item] = struct{}{}"), true)
}

@(test)
compile_functional_transform_arr_range_sources :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn inc [x: int] -> int
  (+ x 1))

(deftransform even-increments
  (filter even?)
  (map inc))

(defn collect [] -> [dynamic]int
  (into [dynamic]int even-increments (arr.range 0 6)))

(defn append-values [out: [dynamic]int]
  (arr.into! out even-increments (arr.range 0 6 2)))

(defn total [] -> int
  (transduce even-increments + 0 (arr.range 6)))

(defn loop-total [] -> int
  (let [total 0]
    (for [value (arr.range 5 -1 -2) :transform even-increments]
      (set! total (+ total value)))
    total))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__range_impl"), true)
    testing.expect_value(t, strings.contains(output, "arr__range_impl(0, 6, 1)"), false)
    testing.expect_value(t, strings.contains(output, "arr__range_next(&kvist_source"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
}

@(test)
compile_for_over_arr_range_uses_source_defined_iterator :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn total [n: int] -> int
  (let [sum 0]
    (for [i (arr.range 0 n)]
      (set! sum (+ sum i)))
    sum))

(defn indexed-total [] -> int
  (let [sum 0]
    (for [value idx (arr.range 2 8 2)]
      (set! sum (+ sum idx value)))
    (for [_ (arr.range 0 2)]
      (set! sum (+ sum 1)))
    (for [_ (arr.range 0 2)]
      (set! sum (+ sum 1)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "defer delete(kvist_loop_"), false)
    testing.expect_value(t, strings.contains(output, "arr__range_impl(0, n, 1)"), true)
    testing.expect_value(t, strings.contains(output, "arr__range_next(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "value, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "kvist_loop_source_index_"), true)
    testing.expect_value(t, strings.contains(output, "idx := kvist_loop_source_index_"), true)
    testing.expect_value(t, strings.contains(output, "_ = _"), false)
    testing.expect_value(t, strings.contains(output, "_ := "), false)
    testing.expect_value(t, strings.contains(output, "kvist_loop_source_index_"), true)
}

@(test)
compile_for_over_arr_repeat_uses_source_defined_iterator :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn total [] -> int
  (let [sum 0]
    (for [value (arr.repeat 3 4)]
      (set! sum (+ sum value)))
    sum))

(defn indexed-total [] -> int
  (let [sum 0]
    (for [value idx (arr.repeat 2 5)]
      (set! sum (+ sum idx value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__repeat_impl(3, 4)"), true)
    testing.expect_value(t, strings.contains(output, "arr__repeat_impl(2, 5)"), true)
    testing.expect_value(t, strings.contains(output, "defer delete(kvist_loop_"), false)
    testing.expect_value(t, strings.contains(output, "arr__repeat_next(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "value, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "idx := kvist_loop_source_index_"), true)
    testing.expect_value(t, strings.contains(output, "kvist_loop_source_index_"), true)
}

@(test)
compile_for_over_arr_repeatedly_uses_source_defined_iterator :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn next-value [] -> int
  7)

(defn total [] -> int
  (let [sum 0]
    (for [value (arr.repeatedly 3 next-value)]
      (set! sum (+ sum value)))
    sum))

(defn indexed-total [] -> int
  (let [sum 0]
    (for [value idx (arr.repeatedly 2 next-value)]
      (set! sum (+ sum idx value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__repeatedly(3, next_value)"), false)
    testing.expect_value(t, strings.contains(output, "arr__repeatedly(2, next_value)"), false)
    testing.expect_value(t, strings.contains(output, "defer delete(kvist_loop_"), false)
    testing.expect_value(t, strings.contains(output, "arr__repeatedly_impl(3, next_value)"), true)
    testing.expect_value(t, strings.contains(output, "arr__repeatedly_impl(2, next_value)"), true)
    testing.expect_value(t, strings.contains(output, "arr__repeatedly_next(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "value, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "idx := kvist_loop_source_index_"), true)
}

@(test)
compile_for_over_arr_iterate_uses_source_defined_iterator :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn double [x: int] -> int
  (* x 2))

(defn total [] -> int
  (let [sum 0]
    (for [value (arr.iterate 4 double 1)]
      (set! sum (+ sum value)))
    sum))

(defn indexed-total [] -> int
  (let [sum 0]
    (for [value idx (arr.iterate 3 double 1)]
      (set! sum (+ sum idx value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__iterate(4, double, 1)"), false)
    testing.expect_value(t, strings.contains(output, "arr__iterate(3, double, 1)"), false)
    testing.expect_value(t, strings.contains(output, "defer delete(kvist_loop_"), false)
    testing.expect_value(t, strings.contains(output, "arr__iterate_impl(4, double, 1)"), true)
    testing.expect_value(t, strings.contains(output, "arr__iterate_impl(3, double, 1)"), true)
    testing.expect_value(t, strings.contains(output, "arr__iterate_next(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "value, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "idx := kvist_loop_source_index_"), true)
}

@(test)
compile_for_over_arr_cycle_uses_source_defined_iterator :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn total [] -> int
  (let [sum 0
        xs ([]int [1 2])]
    (for [value (arr.cycle 5 xs)]
      (set! sum (+ sum value)))
    sum))

(defn indexed-total [] -> int
  (let [sum 0
        xs ([]int [3 4])]
    (for [value idx (arr.cycle 3 xs)]
      (set! sum (+ sum idx value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__cycle(5, xs)"), false)
    testing.expect_value(t, strings.contains(output, "arr__cycle(3, xs)"), false)
    testing.expect_value(t, strings.contains(output, "defer delete(kvist_loop_"), false)
    testing.expect_value(t, strings.contains(output, "arr__cycle_impl(5, xs)"), true)
    testing.expect_value(t, strings.contains(output, "arr__cycle_impl(3, xs)"), true)
    testing.expect_value(t, strings.contains(output, "arr__cycle_next(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "value, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "idx := kvist_loop_source_index_"), true)
}

@(test)
compile_for_over_arr_take_nth_uses_source_defined_iterator :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn total [xs: []int] -> int
  (let [sum 0]
    (for [value (arr.take-nth 2 xs)]
      (set! sum (+ sum value)))
    sum))

(defn indexed-total [xs: []int] -> int
  (let [sum 0]
    (for [value idx (arr.take-nth 3 xs)]
      (set! sum (+ sum idx value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__take_nth(2, xs)"), false)
    testing.expect_value(t, strings.contains(output, "arr__take_nth(3, xs)"), false)
    testing.expect_value(t, strings.contains(output, "defer delete(kvist_loop_"), false)
    testing.expect_value(t, strings.contains(output, "arr__take_nth_impl(2, xs)"), true)
    testing.expect_value(t, strings.contains(output, "arr__take_nth_impl(3, xs)"), true)
    testing.expect_value(t, strings.contains(output, "arr__take_nth_next(&kvist_source_"), true)
    testing.expect_value(t, strings.contains(output, "value, kvist_source_ok_"), true)
    testing.expect_value(t, strings.contains(output, "idx := kvist_loop_source_index_"), true)
}

@(test)
compile_functional_transform_arr_repeat_sources :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn positive? [x: int] -> bool
  (> x 0))

(defn inc [x: int] -> int
  (+ x 1))

(deftransform positive-increments
  (filter positive?)
  (map inc))

(defn collect [] -> [dynamic]int
  (into [dynamic]int positive-increments (arr.repeat 3 4)))

(defn append-values [out: [dynamic]int]
  (arr.into! out positive-increments (arr.repeat 2 4)))

(defn total [] -> int
  (transduce positive-increments + 0 (arr.repeat 3 4)))

(defn loop-total [] -> int
  (let [total 0]
    (for [value (arr.repeat 3 4) :transform positive-increments]
      (set! total (+ total value)))
    total))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "arr__repeat_impl"), true)
    testing.expect_value(t, strings.contains(output, "arr__repeat_next(&kvist_source"), true)
    testing.expect_value(t, strings.contains(output, "kvist_source_arg_2: $T"), false)
    testing.expect_value(t, strings.contains(output, "(proc(kvist_source_arg_1: int, kvist_source_arg_2: int, kvist_init: int) -> int"), true)
    testing.expect_value(t, strings.contains(output, "kvist_out := make([dynamic]int)"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
}

@(test)
compile_functional_transform_mapcat :: proc(t: ^testing.T) {
    source := `(package main)

(defn pair [x: int] -> [2]int
  ([2]int [x (+ x 1)]))

(deftransform pairs
  (mapcat pair))

(defn total [xs: []int] -> int
  (transduce pairs + 0 xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "pair(kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "for kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
}

@(test)
compile_take_scoped_to_each_mapcat_input :: proc(t: ^testing.T) {
    source := `(package main)

(defn pair [x: int] -> [2]int
  ([2]int [x (+ x 1)]))

(defn total [xs: []int] -> int
  (transduce (comp (take 1) (mapcat pair) (take 2) (mapcat pair) (take 3)) + 0 xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    // Check all three quotas at the source, the last two after the first
    // expansion, and only the final one after the second expansion.
    testing.expect_value(t, strings.count(output, "kvist_xform_1 <= 0"), 1)
    testing.expect_value(t, strings.count(output, "kvist_xform_2 <= 0"), 2)
    testing.expect_value(t, strings.count(output, "kvist_xform_3 <= 0"), 3)
    testing.expect_value(t, strings.count(output, "{ return kvist_acc }"), 2)
    testing.expect_value(t, strings.contains(output, "make([dynamic]"), false)
}

@(test)
reject_non_bool_take_while_after_mapcat :: proc(t: ^testing.T) {
    source := `(package main)

(defn pair [x: int] -> [2]int
  ([2]int [x (+ x 1)]))

(defn total [xs: []int] -> int
  (transduce (comp (mapcat pair) (take-while pair)) + 0 xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if !ok {
        defer delete(err.message)
        testing.expect_value(t, err.message, "take-while transform expects bool callback result, got [2]int")
    }
}

@(test)
compile_transform_avoids_user_item_and_fallback_names :: proc(t: ^testing.T) {
    source := `(package main)

(defn main []
  (let [kvist-item 42
        kvist-loop-item-2 99
        xs ([]int [1 2])]
    (for [x xs :transform (take 1)]
      (println kvist-item x kvist-loop-item-2))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect_value(t, strings.contains(output, "for kvist_item in xs"), false)
    testing.expect_value(t, strings.contains(output, "for kvist_loop_item_2 in xs"), false)
    testing.expect_value(t, strings.contains(output, "fmt.println(kvist_item, x, kvist_loop_item_2)"), true)
}

@(test)
compile_for_functional_transform :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(deftransform inc-evens
  (map inc)
  (filter even?))

(defn total [xs: []int] -> int
  (let [sum 0]
    (for [value xs :transform inc-evens]
      (set! sum (+ sum value)))
    (for [idx value xs :transform inc-evens]
      (set! sum (+ sum idx value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "for kvist_item in xs {"), true)
    testing.expect_value(t, strings.contains(output, "kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "value := kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "sum = (sum) + (value)"), true)
    testing.expect_value(t, strings.contains(output, "idx := 0"), true)
    testing.expect_value(t, strings.contains(output, "sum = (sum) + (idx) + (value)"), true)
    testing.expect_value(t, strings.contains(output, "idx += 1"), true)
}

@(test)
compile_functional_transform_single_step_named_spec :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(deftransform increments
  (map inc))

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int increments xs))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "append(&kvist_out"), true)
}

@(test)
compile_contextual_single_step_transforms :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn inc [x: int] -> int
  (+ x 1))

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn collect [xs: []int] -> [dynamic]int
  (into [dynamic]int (map inc) xs))

(defn append [out: [dynamic]int, xs: []int]
  (arr.into! out (filter even?) xs))

(defn total [xs: []int] -> int
  (transduce (map inc) + 0 xs))

(defn loop-total [xs: []int] -> int
  (let [sum 0]
    (for [value xs :transform (filter even?)]
      (set! sum (+ sum value)))
    sum))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "append(&kvist_out, kvist_xform_"), true)
    testing.expect_value(t, strings.contains(output, "append(kvist_out, kvist_item)"), true)
    testing.expect_value(t, strings.contains(output, "kvist_acc +="), true)
    testing.expect_value(t, strings.contains(output, "if even_p(kvist_item) {"), true)
    testing.expect_value(t, strings.contains(output, "map ::"), false)
    testing.expect_value(t, strings.contains(output, "filter ::"), false)
}

@(test)
reject_transform_step_as_runtime_value :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(defn bad []
  (let [xf (map inc)]
    (return xf)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, strings.contains(err.message, "cannot be used as a runtime value"), true)
}

@(test)
reject_functional_transform_unknown_step :: proc(t: ^testing.T) {
    source := `(package main)

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (comp
      (partition 2))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transform steps currently support map, map-indexed, mapcat, filter, remove, keep, keep-indexed, take, take-nth, take-while, drop, drop-while, distinct, and distinct-by")
}

@(test)
reject_named_functional_transform_unknown_step_when_used :: proc(t: ^testing.T) {
    declaration_only_source := `(package main)

(deftransform bad-transform
  (comp
    (partition 2)))`

    declaration_output, declaration_err, declaration_ok := kvist.compile_source(declaration_only_source)
    testing.expect_value(t, declaration_ok, true)
    if !declaration_ok {
        testing.expect_value(t, declaration_err.message, "")
        return
    }
    defer delete(declaration_output)

    source := `(package main)

(deftransform bad-transform
  (comp
    (partition 2)))

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int bad-transform xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transform steps currently support map, map-indexed, mapcat, filter, remove, keep, keep-indexed, take, take-nth, take-while, drop, drop-while, distinct, and distinct-by")
}

@(test)
reject_generated_shaped_functional_transform_step :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (comp
      (arr__map inc))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transform steps currently support map, map-indexed, mapcat, filter, remove, keep, keep-indexed, take, take-nth, take-while, drop, drop-while, distinct, and distinct-by")
}

@(test)
reject_functional_transform_unknown_named_transform :: proc(t: ^testing.T) {
    source := `(package main)

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int missing-transform xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "unknown transform: missing-transform")
}

@(test)
reject_functional_transform_callback_arity :: proc(t: ^testing.T) {
    source := `(package main)

(defn between? [x: int y: int] -> bool
  (and (> x 0) (< x y)))

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (comp
      (filter between?))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transform callback currently expects a one-argument function")
}

@(test)
reject_functional_transform_callback_type_mismatch :: proc(t: ^testing.T) {
    source := `(package main)

(defn positive? [x: int] -> bool
  (> x 0))

(defn values [xs: []string] -> [dynamic]string
  (into [dynamic]string
    (comp
      (filter positive?))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transform callback expects int but pipeline has string")
}

@(test)
reject_functional_transform_filter_non_bool :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (comp
      (filter inc))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "filter transform expects bool callback result, got int")
}

@(test)
reject_functional_transform_unsupported_transduce_reducer :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(defn total [xs: []int] -> int
  (transduce
    (comp
      (map inc))
    * 1 xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transduce reducer must be +, a known two-argument function, or a fn literal: *")
}

@(test)
reject_functional_transform_inline_fn_missing_return :: proc(t: ^testing.T) {
    source := `(package main)

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (filter (fn [x: int] (> x 0)))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transform fn callback requires an explicit single return type")
}

@(test)
reject_functional_transform_inline_map_indexed_arity :: proc(t: ^testing.T) {
    source := `(package main)

(defn total [xs: []int] -> int
  (transduce
    (map-indexed (fn [x: int] -> int x))
    + 0 xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "map-indexed transform fn callback expects 2 parameters")
}

@(test)
reject_functional_transform_inline_reducer_arity :: proc(t: ^testing.T) {
    source := `(package main)

(defn total [xs: []int] -> int
  (transduce
    (map (fn [x: int] -> int x))
    (fn [x: int] -> int x)
    0 xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transduce fn reducer expects 2 parameters")
}

@(test)
reject_functional_transform_inline_reducer_missing_return :: proc(t: ^testing.T) {
    source := `(package main)

(defn total [xs: []int] -> int
  (transduce
    (map (fn [x: int] -> int x))
    (fn [acc: int, x: int] (+ acc x))
    0 xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "transduce fn reducer requires an explicit single return type")
}

@(test)
reject_functional_transform_output_type_mismatch :: proc(t: ^testing.T) {
    source := `(package main)

(defn even? [x: int] -> bool
  (= (% x 2) 0))

(defn label [x: int] -> string
  "x")

(defn values [xs: []int] -> [dynamic]int
  (into [dynamic]int
    (comp
      (filter even?)
      (map label))
    xs))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    if ok {
        return
    }
    defer delete(err.message)

    testing.expect_value(t, err.message, "into transform output value type is int, but pipeline produces string")
}

@(test)
delete_discarded_transform_into_result_from_output_type :: proc(t: ^testing.T) {
    source := `(package main)

(defn inc [x: int] -> int
  (+ x 1))

(deftransform increments
  (map inc))

(defn main [xs: []int]
  (into [dynamic]int increments xs)
  (return))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, strings.contains(result.output, "append(&kvist_out"), true)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "delete(kvist_thread_"), true)
}

@(test)
compile_case_stmt_with_keyword_subject_uses_source_conditionals :: proc(t: ^testing.T) {
    source := `(package main)

(defn rank [state: keyword] -> int
  (case state
    :queued 0
    :done 1
    -1))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "rank :: proc(state: keyword) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "== (keyword(\":queued\"))"), true)
    testing.expect_value(t, strings.contains(output, "== (keyword(\":done\"))"), true)
    testing.expect_value(t, strings.contains(output, "return -1"), true)
    testing.expect_value(t, strings.contains(output, "switch state"), false)
}

@(test)
compile_case_stmt_with_int_subject_uses_source_conditionals :: proc(t: ^testing.T) {
    source := `(package main)

(defn slot-value [slot: int] -> int
  (case slot
    0 10
    1 20
    0))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "slot_value :: proc(slot: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "== (0)"), true)
    testing.expect_value(t, strings.contains(output, "== (1)"), true)
    testing.expect_value(t, strings.contains(output, "return 0"), true)
    testing.expect_value(t, strings.contains(output, "switch slot"), false)
}

@(test)
compile_case_vector_clause_with_dynamic_array_subject_uses_source_equality :: proc(t: ^testing.T) {
    source := `(package main)

(defn score [xs: [dynamic]int] -> int
  (case xs
    [1 2] 1
    0))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "== ([dynamic]int{1, 2})"), true)
}

@(test)
compile_thread_first_forms :: proc(t: ^testing.T) {
    source := `(package main)

(defenum Method [
  Get
  Post
])

(defstruct Request [
  method: Method
  path: string
])

(defn method-name [method: Method] -> string
  (case method
    .Get "GET"
    "OTHER"))

(defn describe [req: Request] -> string
  (-> req .method method-name))

(defn clone-path [req: Request, allocator: rawptr] -> string
  (-> req .path (clone-string allocator)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "Method :: enum {"), true)
    testing.expect_value(t, strings.contains(output, "Request :: struct {"), true)
    testing.expect_value(t, strings.contains(output, "method_name :: proc(method: Method) -> string {"), true)
    testing.expect_value(t, strings.contains(output, "== (.Get)"), true)
    testing.expect_value(t, strings.contains(output, "return \"OTHER\""), true)
    testing.expect_value(t, strings.contains(output, "describe :: proc(req: Request) -> string {"), true)
    testing.expect_value(t, strings.contains(output, "return method_name((req).method)"), true)
    testing.expect_value(t, strings.contains(output, "return clone_string((req).path, allocator)"), true)
    testing.expect_value(t, strings.contains(output, "#partial switch method"), false)
}

@(test)
compile_cond_thread_exprs :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct Request [
  content-type: keyword
  authenticated?: bool
  trace-id: int
])

(defn add-trace [req: Request, trace-id: int] -> Request
  (assoc req.trace-id trace-id))

(defn refine [req: Request, json?: bool, auth?: bool, trace?: bool] -> Request
  (cond-> req
    json? (assoc .content-type :json)
    auth? (assoc .authenticated? true)
    trace? (update .trace-id + 10)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "refine :: proc(req: Request, json_p, auth_p, trace_p: bool) -> Request"), true)
    testing.expect_value(t, strings.contains(output, "kvist_cond_thread_"), true)
    testing.expect_value(t, strings.contains(output, "return kvist_cond_thread_"), true)
    testing.expect_value(t, strings.contains(output, "if json_p"), true)
    testing.expect_value(t, strings.contains(output, "content_type = kvist_value"), true)
    testing.expect_value(t, strings.contains(output, "authenticated_p = kvist_value"), true)
    testing.expect_value(t, strings.contains(output, "trace_id = (kvist_target.trace_id) + (kvist_arg_0)"), true)
}

@(test)
compile_as_thread_exprs :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct Profile [
  visits: int
])

(defstruct User [
  profile: Profile
  age: int
])

(defn visit [user: User] -> User
  (update user.profile.visits + 1))

(defn attach-bonus [bonus: int, user: User] -> User
  (update user.age + bonus))

(defn score [user: User, bonus: int] -> int
  (as-> user x
    (visit x)
    (attach-bonus bonus x)
    (+ x.age x.profile.visits)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "score :: proc(user: User, bonus: int) -> int"), true)
    testing.expect_value(t, strings.contains(output, "(proc(user: User, bonus: int) -> int {"), true)
    testing.expect_value(t, strings.contains(output, "kvist_thread_"), true)
    testing.expect_value(t, strings.contains(output, "visit(kvist_thread_"), true)
    testing.expect_value(t, strings.contains(output, "attach_bonus(bonus, kvist_thread_"), true)
    testing.expect_value(t, strings.contains(output, ".age) + (kvist_thread_"), true)
    testing.expect_value(t, strings.contains(output, "return kvist_thread_"), true)
}

@(test)
reject_distinct_transform_for_native_items :: proc(t: ^testing.T) {
    source := `(package main)

(defn collect [values: []int] -> [dynamic]int
  (into [dynamic]int (distinct) values))`

    _, err, ok := kvist.compile_source(source)
    defer delete(err.message)
    testing.expect_value(t, ok, false)
    testing.expect_value(t, err.message, "distinct transform currently expects Data items, got int")
}

@(test)
reject_distinct_transform_argument :: proc(t: ^testing.T) {
    source := `(package main)

(deftransform invalid
  (distinct identity))`

    _, err, ok := kvist.compile_source(source)
    defer delete(err.message)
    testing.expect_value(t, ok, false)
    testing.expect_value(t, err.message, "distinct transform step expects no arguments")
}

@(test)
compile_arr_sort_by_named_callbacks_are_source_owned :: proc(t: ^testing.T) {
    source := "(package main)\n(import arr \"kvist:arr\")\n\n(defn identity [x: int] -> int x)\n\n(defn demo [xs: [dynamic]int] -> int\n  (let [sorted (arr.sort-by identity xs) :defer]\n    (arr.sort-by! identity xs)\n    (+ (arr.last sorted) (arr.last xs))))"

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect_value(t, strings.contains(output, "sorted := arr__sort_by_impl(identity,"), true)
    testing.expect_value(t, strings.contains(output, "arr__sort_by_bang_impl(identity,"), true)
    testing.expect_value(t, strings.contains(output, "arr__Sort_By_Item :: struct($K: typeid, $T: typeid) {key: K, value: T}"), true)
    testing.expect_value(t, strings.contains(output, "arr__sort_by_items_bang((items)[0:])"), true)
    testing.expect_value(t, strings.contains(output, "kvist_sort_by_callback_identity"), false)
    testing.expect_value(t, strings.contains(output, "kvist_sort_by_in_place_callback_identity"), false)
    testing.expect_value(t, strings.contains(output, "kvist_sort_by :: proc"), false)
    testing.expect_value(t, strings.contains(output, "kvist_sort_by_in_place :: proc"), false)
}

@(test)
compile_keep_indexed_validates_both_inputs_and_result :: proc(t: ^testing.T) {
    for test in ([]struct{callback, expected: string}{
        {"(fn [i: i64 x: int] -> [v: int ok: bool] (return x true))", "parameter i must be int"},
        {"(fn [i: int x: int] -> int x)", "must return [value: T ok: bool]"},
        {"bad-flag", "must return [value: T ok: bool]"},
        {"unary", "function with 2 parameters"},
    }) {
        source := fmt.tprintf(`(package main)
(defn bad-flag [i: int x: int] -> [v: int ok: int] (return x i))
(defn unary [x: int] -> [v: int ok: bool] (return x true))
(defn run [xs: []int] -> int (transduce (keep-indexed %s) + 0 xs))`, test.callback)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok, test.callback)
        testing.expect(t, strings.contains(err.message, "keep-indexed") && strings.contains(err.message, test.expected), err.message)
    }
}

@(test)
compile_mapcat_releases_only_fresh_buffers :: proc(t: ^testing.T) {
    source :: `(package main)
(import text "core:strings")
(defstruct Row [cells: []string])
(defn identity [xs: []string] -> []string (let [alias xs] alias))
(defn words [s: string] -> []string
  (return (if (= s "") nil (identity (text.split s ",")))))
(defn parts [s: string] -> []string (let [xs (words s) alias xs] alias))
(defn from-pool [s: string] -> []string (text.split s "," context.temp_allocator))
(defn fresh [xs: []string] -> [dynamic]string (into [dynamic]string (mapcat parts) xs))
(defn scratch [xs: []string] -> [dynamic]string (into [dynamic]string (mapcat from-pool) xs))
(defn borrowed [xs: [][]string] -> [dynamic]string (into [dynamic]string (mapcat identity) xs))
(defn field [xs: []Row] -> [dynamic]string (into [dynamic]string (mapcat .cells) xs))
(defn views [xs: [][]int] -> int
  (transduce (mapcat (fn [row: []int] -> []int (slice row 1))) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer delete(err.message)
    testing.expectf(t, ok, "%s", err.message)
    if !ok { return }
    testing.expect_value(t, strings.count(output, "defer delete(kvist_xform_"), 1)
    callback := strings.index(output, "parts(kvist_item)")
    release := strings.index(output, "defer delete(kvist_xform_")
    testing.expect(t, callback >= 0 && release > callback && release < strings.index(output, "from_pool(kvist_item)"))
}

@(test)
reject_mapcat_mixed_or_interior_buffers :: proc(t: ^testing.T) {
    for body in ([]string{
        `(when (= (count xs) 0) (return xs)) (make []int 2)`,
        `(if (= (count xs) 0) (make []int 2) xs)`,
        `(let [fresh (make []int 2)] (slice fresh 1))`,
        `(let [fresh (make []int 2)] (set! fresh xs) fresh)`,
        `(let [fresh (make []int 2) other fresh] (defer (delete other)) fresh)`,
        `(let [fresh (make []int 2) out fresh other fresh] (defer (delete other)) out)`,
    }) {
        source := fmt.tprintf(`(package main)
(defn parts [xs: []int] -> []int %s)
(defn total [rows: [][]int] -> int (transduce (mapcat parts) + 0 rows))`, body)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer delete(err.message)
        testing.expectf(t, !ok && strings.contains(err.message, "mapcat cannot clean up"), "%s: %s", body, err.message)
    }
}

@(test)
reject_mapcat_borrowed_dynamic_array :: proc(t: ^testing.T) {
    source :: `(package main)
(defn same [xs: [dynamic]int] -> [dynamic]int xs)
(defn total [rows: [][dynamic]int] -> int (transduce (mapcat same) + 0 rows))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer delete(err.message)
    testing.expectf(t, !ok && strings.contains(err.message, "mapcat requires a provably owned dynamic array"), "%s", err.message)
}

@(test)
mapcat_uses_the_emitted_callback_scope_for_cleanup :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn rows [xs: []int] -> []int (make []int 2))
(defn values [rows: (fn [items: []int] -> []int) input: [][]int] -> [dynamic]int
  (into [dynamic]int (mapcat `
    suffix :: `) input))`
    // Named transform callbacks require a known procedure even if a
    // same-named package declaration would have the right signature.
    source := prefix + "rows" + suffix
    _, err, ok := kvist.compile_source(source)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "local binding"), err.message)
    if !ok { testing.expect_value(t, source[err.span.start:err.span.end], "rows") }

    wrapped :: prefix + "(fn [items: []int] -> []int (rows items))" + suffix
    output, issue, compiled := kvist.compile_source(wrapped)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, compiled, issue.message) { return }
    testing.expect(t, strings.contains(output, "return rows(items)"))
    testing.expect(t, !strings.contains(output, "defer delete(kvist_xform_"))
}

@(test)
transform_callback_shorthand_points_to_a_typed_function :: proc(t: ^testing.T) {
    for source in ([]string{
        "(package main)\n(deftransform positive (filter #(> % 0)))",
        "(package main)\n(defn total [xs: []int] -> int (transduce (comp (filter #(> % 0))) + 0 xs))",
    }) {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "(fn [x: int] -> bool"), err.message)
        testing.expect_value(t, err.span.start, strings.index(source, "#("))
    }
    output, err, ok := kvist.compile_source("(package main)\n(deftransform extra (filter a b))")
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && err.message == "transform steps expect one argument", err.message)
}

@(test)
take_nth_checks_stride_at_the_binding_or_use_site :: proc(t: ^testing.T) {
    for sample in ([]struct{body, diagnostic: string}{
        {`(defn sum [xs: []int] -> int (transduce (take-nth true) + 0 xs))`, "int stride"},
        {`(defn sum [xs: []int] -> int (transduce (take-nth 1.5) + 0 xs))`, "int stride"},
        {`(defn size [] -> int 2)
          (def sampling (take-nth (size)))`, "static limit"},
        {`(import k "kvist:core")
          (def sampling (k.take-nth 2))
          (defn sum [xs: []int] -> int (transduce sampling + 0 xs))`, ""},
        {`(defn sum [xs: []int n: int] -> int
            (let [rule (take-nth n)] (transduce rule + 0 xs)))`, ""},
    }) {
        source := strings.concatenate({"(package main)\n", sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (sample.diagnostic == ""), "%s: %s", sample.body, err.message) { continue }
        if !ok {
            testing.expect(t, strings.contains(err.message, sample.diagnostic), err.message)
        } else {
            testing.expect_value(t, strings.count(output, "[2]int{"), 1)
            testing.expect(t, !strings.contains(output, "[dynamic]"))
        }
    }
}

@(test)
reduced_bindings_require_plain_results_even_when_discarded :: proc(t: ^testing.T) {
    for example in ([]struct {body, message: string}{
        {`(let [[amount _] (pair x)] (reduced amount))`, "matching plain results"},
        {`(let [[amount _] (owned x)] (reduced amount))`, "returns an owned result"},
        {`(let [[amount _ _] (plain x)] (reduced amount))`, "matching plain results"},
        {`(do (reduced n) (reduced x))`, "direct reducer branch"},
        {`(do (discard n) (reduced (reduced x)))`, "reduced expects one value"},
    }) {
        source := strings.concatenate({`(package main)
(defn pair [x: int] -> [amount: int value: Data] (return x nil))
(defn owned [x: int] -> [amount: int value: [dynamic]int] (return x (make [dynamic]int)))
(defn plain [x: int] -> [amount: int ok: bool] (return x true))
(defn run [xs: []int] -> int
  (transduce (take 4) (fn [n: int x: int] -> int `, example.body, `) 0 xs))`}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, example.message), "%s: %s", example.body, err.message)
    }
}

@(test)
mapcat_rejects_fresh_slices_with_unproven_element_cleanup :: proc(t: ^testing.T) {
    source :: `(package main)
(defn buffers [n: int] -> [][]int (make [][]int n))
(defn total [xs: []int] -> int
  (transduce (comp (mapcat buffers) (map (fn [x: []int] -> int (len x)))) + 0 xs))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expectf(t, !ok && strings.contains(err.message, "mapcat cannot release this fresh buffer safely"), "%s", err.message)
}

@(test)
keep_transform_cleanup_follows_the_emitted_callback :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn project [x: int] -> [v: [dynamic]int ok: bool]
  (return ([dynamic]int [x]) (> x 0)))
(def selected (keep project))
(defn run [project: (fn [x: int] -> [v: [dynamic]int ok: bool]), xs: []int] -> [dynamic][dynamic]int
  (into [dynamic][dynamic]int `
    suffix :: ` xs))`
    source :: prefix + "selected" + suffix
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(output, "return project(kvist_a)"))
    testing.expect_value(t, strings.count(output, "delete(kvist_xform_"), 1)
    testing.expect(t, strings.contains(output, "if !kvist_xform_"))
    direct := prefix + "(keep project)" + suffix
    invalid, err, accepted := kvist.compile_source(direct)
    defer delete(invalid)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !accepted && strings.contains(err.message, "local binding"), err.message)
    if !accepted { testing.expect_value(t, direct[err.span.start:err.span.end], "project") }

    wrapped :: prefix + "(keep (fn [x: int] -> [v: [dynamic]int ok: bool] (project x)))" + suffix
    opaque, problem, valid := kvist.compile_source(wrapped)
    defer delete(opaque)
    defer kvist.compile_error_delete(&problem)
    if !testing.expect(t, valid, problem.message) { return }
    testing.expect(t, strings.contains(opaque, "return project(x)"))
    testing.expect(t, !strings.contains(opaque, "delete(kvist_xform_"))
}

@(test)
saved_keep_rechecks_private_allocation_after_import_edit :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-keep-*", context.allocator)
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
(def selected (keep lib.project))
(defn run [xs: [][dynamic]int] -> [dynamic][dynamic]int
  (into [dynamic][dynamic]int selected xs))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for fresh, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn- scratch [xs: [dynamic]int] -> [dynamic]int %s)
(defn project [xs: [dynamic]int] -> [v: [dynamic]int, ok: bool]
  (return (scratch xs) (> (len xs) 0)))`, fresh ? "(make [dynamic]int 3)" : "xs")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expectf(t, strings.count(graph.root.output, "delete(kvist_xform_") == (fresh ? 1 : 0),
                        "step %d: %s", i, graph.root.output)
    }
}

@(test)
projected_native_buffers_cannot_be_consumed_through_aliases :: proc(t: ^testing.T) {
    for c in ([][2]string{
        {"(comp (keep project) (map score)) +", "(delete row) 1"},
        {"(comp (keep project) (map score)) +", "(let [a row b a] (delete b) 1)"},
        {"(keep project) (fn [n: int row: [dynamic]int] -> int (let [a row] (delete a) n))", "1"},
        {"(keep project) (fn [n: int row: [dynamic]int] -> int (let [a row :defer] n))", "1"},
    }) {
        source := fmt.tprintf(`(package main)
(defn project [x: int] -> [row: [dynamic]int ok: bool] (return ([dynamic]int [x]) true))
(defn score [row: [dynamic]int] -> int %s)
(defn run [xs: []int] -> int (transduce %s 0 xs))`, c[1], c[0])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "callback consumes parameter row"), "%s: %s", source, err.message)
    }
    // A new inner owner can have the same name as the borrowed descriptor.
    safe :: `(package main)
(defn project [x: int] -> [row: [dynamic]int ok: bool] (return ([dynamic]int [x]) true))
(defn score [row: [dynamic]int] -> int
  (let [a row]
    (let [a (make [dynamic]int 1)] (delete a))
    a[0]))
(defn run [xs: []int] -> int (transduce (comp (keep project) (map score)) + 0 xs))`
    generated, issue, valid := kvist.compile_source(safe)
    defer delete(generated)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, valid, issue.message)
}

@(test)
projected_view_escape_requires_an_owner :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defstruct Wrapped [items: []int])
(defn project [x: int] -> [row: [dynamic]int ok: bool] (return ([dynamic]int [x]) true))
(defn view [row: [dynamic]int] -> []int (slice row 0))
(defn wrap [row: [dynamic]int] -> Wrapped (Wrapped (slice row 0)))
(def selected (keep project))
(def wrapped (comp selected (map wrap)))
`
    for sample in ([][2]string{
        {"(defn run [xs: []int] -> [dynamic][]int (into [dynamic][]int (comp selected (map view)) xs))", "cannot collect a view"},
        {"(defn run [xs: []int] -> [dynamic]Wrapped (into [dynamic]Wrapped wrapped xs))", "cannot collect a view"},
        {"(defn run [xs: []int] -> [dynamic][]int (into [dynamic][]int (comp wrapped (map .items)) xs))", "cannot collect a view"},
        {"(defn run [xs: []int] (for [w xs :transform wrapped] (delete w.items)))", "borrowed for one iteration"},
        {"(defn run [xs: []int] -> []int (for [w xs :transform wrapped] (return w.items)) nil)", "borrowed for one iteration"},
        {"(defn run [xs: []int] (let [saved (make []int 0)] (for [w xs :transform wrapped] (set! saved w.items))))", "borrowed for one iteration"},
        {"(defn consume [w: Wrapped] -> int (let [a w.items b a] (delete b) 1)) (defn run [xs: []int] -> int (transduce (comp wrapped (map consume)) + 0 xs))", "callback consumes parameter w"},
        {"(defn run [xs: []int] -> int (transduce (comp selected (map view)) (fn [n: int s: []int] -> int (delete s) n) 0 xs))", "callback consumes parameter s"},
    }) {
        source := strings.concatenate({prefix, sample[0]}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, sample[1]), "%s: %s", sample[0], err.message)
    }
}

@(test)
projected_reducer_separates_copies_from_borrowed_views :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defstruct Box [items: []int])
(defstruct Cursor [])
(defn pull [c: ^Cursor] -> [v: int ok: bool] (return 0 false))
(defiter numbers [] -> Cursor :yield int :next pull (zero Cursor))
(defn project [x: int] -> [row: [dynamic]int ok: bool] (return ([dynamic]int [x]) true))
(defn view [row: [dynamic]int] -> []int (slice row 0))
(defn wrap [row: [dynamic]int] -> Box (Box (slice row 0)))
(defn choose [acc: []int slots: []int] -> []int (let [alias slots] (if (> (count slots) 0) alias acc)))
(defn copied [row: []int] -> []int (make []int 2))
(defn stash [acc: ^Box slots: []int] -> ^Box (set! acc.items slots) acc)
(def selected (keep project))
(def views (comp selected (map view)))
(def wrapped (comp selected (map wrap)))
`
    for body in ([]string{
        "(defn run [xs: []int init: []int] -> []int (transduce views choose init xs))",
        "(defn run [init: []int] -> []int (transduce views choose init (numbers)))",
        "(defn run [xs: []int init: []int] -> []int (transduce selected (fn [a: []int v: [dynamic]int] -> []int (view v)) init xs))",
        "(defn run [xs: []int init: Box] -> Box (transduce views (fn [a: Box v: []int] -> Box (Box v)) init xs))",
        "(defn run [xs: []int init: []int] -> []int (transduce wrapped (fn [a: []int v: Box] -> []int (reduced v.items)) init xs))",
        "(defn run [xs: []int init: ^Box] -> ^Box (transduce views stash init xs))",
        "(defn run [xs: []int init: []int] -> []int (transduce (comp views (map copied)) (fn [a: []int x: []int] -> []int (if (> x[0] 0) x (reduced x[1:]))) init xs))",
    }) {
        source := strings.concatenate({prefix, body}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "view of a temporary projected row"), "%s: %s", body, err.message)
    }
    shadow :: prefix + `
(defn run [choose: (fn [a: []int x: []int] -> []int) xs: []int init: []int] -> []int
  (transduce views choose init xs))`
    bad, shadow_err, valid := kvist.compile_source(shadow)
    defer delete(bad)
    defer kvist.compile_error_delete(&shadow_err)
    testing.expect(t, !valid && strings.contains(shadow_err.message, "reducer choose is a local binding"), shadow_err.message)
    when kvist.EXPERIMENTAL_EXTENSIONS {
        adapter :: `(package main)
(import "kvist:protocols" :refer [extend-type])
(import coll "kvist:coll")
(defstruct Sample [n: int])
(defn offer [step: (fn [acc: $A x: int] -> [next: A done?: bool]) init: A xs: Sample] -> A
  (let [[next done?] (step init xs.n)] next))
(extend-type Sample coll.Reducible (reduce-step offer))
`
        source := strings.concatenate({adapter, prefix[len("(package main)"):],
            "(defn run [init: []int] -> []int (transduce views choose init (Sample 3)))"}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "view of a temporary projected row"), err.message)
    }
}

@(test)
projected_reducer_rechecks_an_imported_result :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-projection-fold-*", context.allocator)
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
(defn project [x: int] -> [row: [dynamic]int ok: bool] (return ([dynamic]int [x]) true))
(defn slots [row: [dynamic]int] -> []int (slice row 0))
(def views (comp (keep project) (map slots)))
(defn run [init: []int xs: []int] -> []int (transduce views lib.choose init xs))`
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    for safe, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package lib)
(defn- pick [acc: []int row: []int] -> []int %s)
(defn choose [acc: []int row: []int] -> []int (pick acc row))`, safe ? "acc" : "row")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib.kvist", lib), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        defer { if ok { kvist.package_emit_result_delete(&graph) } }
        if !testing.expectf(t, ok == safe, "step %d: %s", i, issue.message) { continue }
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        if !safe { testing.expect(t, strings.contains(issue.message, "view of a temporary projected row"), issue.message) }
    }
}

@(test)
transduce_uses_the_local_scalar_reducer_signature :: proc(t: ^testing.T) {
    source :: `(package demo)
(defn step [a: int x: int] -> int a)
(defn call [step: (fn [a: int x: int] -> int) xs: []int] -> int
  (transduce (take 1) step 9 xs))`
    output, err, valid := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(output, "})(step, xs, 9)"), output)

    // The declaration above accepts int. The lexical parameter requires
    // bool, so falling back to the package declaration would type-check.
    mismatch, _ := strings.replace_all(source, "fn [a: int x: int]", "fn [a: int x: bool]")
    defer delete(mismatch)
    rejected, issue, ok := kvist.compile_source(mismatch)
    defer delete(rejected)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "must be int"), issue.message)
}

@(test)
transduce_if_statement_preserves_range_bindings_and_short_circuiting :: proc(t: ^testing.T) {
    source :: `(package main)
(import tally "kvist:coll/tally")

(defn good? [x: int] -> bool (> x 0))
(def selected (filter good?))
(defn answer [n: int] -> [x: int y: int] (return n (+ 1 n)))
(defn main []
  (let [xs ([]int [2 0 2]) counts (make (map int int)) :defer]
    (dotimes [i 3]
      (when (and (> i 0) (= 2 (tally.into! int (addr counts) selected xs)))
        (println i counts[2])))
    (let [[a b] (if (= (transduce selected + 0 xs) 4) (answer 5) (answer 0))
          kvist-thread-5 8]
      (println a b kvist-thread-5))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    dir, err := os.make_directory_temp("", "kvist-if-transduce-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
    state, stdout, stderr, run_err := os.process_exec(
        {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
        context.allocator,
    )
    defer delete(stdout)
    defer delete(stderr)
    if !testing.expect(t, run_err == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
    testing.expect_value(t, string(stdout), "1 2\n2 4\n5 6 8\n")
}
