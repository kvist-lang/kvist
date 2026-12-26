package tests

import "base:runtime"
import fmt "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
compile_when_let_macro :: proc(t: ^testing.T) {
    source := `(package main)

(defn query [] -> [value: int, found: bool]
  (return 42 true))

(defn main []
  (when-let [[value found] (query)]
    (when (> value 40)
      (return))))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

query :: proc() -> (value: int, found: bool) {
    return 42, true
}

main :: proc() {
    value, found := query()
    if found {
        if (value) > (40) {
            return
        }
    }
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_if_let_macro :: proc(t: ^testing.T) {
    source := `(package main)

(defn query [] -> [value: int, found: bool]
  (return 42 true))

(defn main [] -> int
  (if-let [[value found] (query)]
    value
    0))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `package main

query :: proc() -> (value: int, found: bool) {
    return 42, true
}

main :: proc() -> int {
    value, found := query()
    if found {
        return value
    }
    else {
        return 0
    }
}
`
    testing.expect_value(t, output, expected)
}

@(test)
compile_chained_if_let_macro :: proc(t: ^testing.T) {
    source := `(package main)

(defn query [n: int] -> [value: int, found: bool]
  (if (> n 0)
    (return n true)
    (return 0 false)))

(defn main [] -> int
  (if-let [[a ok] (query 1)
           [b ok] (query a)]
    (+ a b)
    0))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "a, ok := query(1)"), true)
    testing.expect_value(t, strings.contains(output, "if ok {\n        b, ok := query(a)"), true)
    testing.expect_value(t, strings.contains(output, "return (a) + (b)"), true)
    testing.expect_value(t, strings.contains(output, "return 0"), true)
}

@(test)
compile_if_ok_macro :: proc(t: ^testing.T) {
    source := `(package main)
(import os "core:os")

(defn read-count [] -> [value: int, err: os.Error]
  (return 42 nil))

(defn main [] -> int
  (if-ok [[value err] (read-count)]
    value
    0))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "value, err := read_count()"), true)
    testing.expect_value(t, strings.contains(output, "if (err) == (type_of(err){})"), true)
    testing.expect_value(t, strings.contains(output, "return value"), true)
    testing.expect_value(t, strings.contains(output, "return 0"), true)
}

@(test)
compile_chained_if_ok_macro :: proc(t: ^testing.T) {
    source := `(package main)
(import os "core:os")

(defn read-count [n: int] -> [value: int, err: os.Error]
  (return n nil))

(defn main [] -> int
  (if-ok [[a err] (read-count 1)
          [b err] (read-count a)]
    (+ a b)
    0))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "a, err := read_count(1)"), true)
    testing.expect_value(t, strings.contains(output, "if (err) == (type_of(err){}) {\n        b, err := read_count(a)"), true)
    testing.expect_value(t, strings.contains(output, "return (a) + (b)"), true)
    testing.expect_value(t, strings.contains(output, "return 0"), true)
}

@(test)
compile_when_ok_macro :: proc(t: ^testing.T) {
    source := `(package main)
(import os "core:os")

(defn read-count [] -> [value: int, err: os.Error]
  (return 42 nil))

(defn main [] -> int
  (let [total 0]
    (when-ok [[value err] (read-count)]
      (set! total value))
    total))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "value, err := read_count()"), true)
    testing.expect_value(t, strings.contains(output, "if (err) == (type_of(err){})"), true)
    testing.expect_value(t, strings.contains(output, "total = value"), true)
    testing.expect_value(t, strings.contains(output, "return total"), true)
}

@(test)
macroexpand_when_let :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(when-let [[value found] (query)]
  (fmt.println value))`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(let [[value found] (query)] (if found (fmt.println value)))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_if_let :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(if-let [[value found] (query)]
  value
  0)`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(let [[value found] (query)] (if found value 0))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_chained_if_let :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(if-let [[a ok] (query 1)
         [b ok] (query a)]
  (+ a b)
  0)`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(let [[a ok] (query 1)] (if ok (let [[b ok] (query a)] (if ok (+ a b) 0)) 0))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_when_ok :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(when-ok [[data err] (read-text path)]
  (use data))`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(let [[data err] (read-text path)] (if (= err (zero-of err)) (use data)))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_if_ok :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(if-ok [[data err] (read-text path)]
  (count data)
  0)`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(let [[data err] (read-text path)] (if (= err (zero-of err)) (odin-call "len" data) 0))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_chained_if_ok :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(if-ok [[data err] (read-text path)
        [cfg err] (parse data)]
  (use cfg)
  0)`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(let [[data err] (read-text path)] (if (= err (zero-of err)) (let [[cfg err] (parse data)] (if (= err (zero-of err)) (use cfg) 0)) 0))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_thread_first :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(-> req .method method-name)`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(method-name (odin-get req .method))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_thread_last :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(->> xs (arr.filter even?) (arr.map inc) (count))`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    expected := `(odin-call "len" (arr.map inc (arr.filter even? xs)))
`
    testing.expect_value(t, output, expected)
}

@(test)
macroexpand_doto_threads_target_through_setup_calls :: proc(t: ^testing.T) {
    output, err, ok := kvist.macroexpand_source(`(doto req (set-header! "x-api-key" key) (enable-retry!))`)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "(let [kvist_doto_"), true)
    testing.expect_value(t, strings.contains(output, "(set-header! kvist_doto_"), true)
    testing.expect_value(t, strings.contains(output, "(enable-retry! kvist_doto_"), true)
}

@(test)
compile_relative_core_directory_does_not_shadow_installed_core_macros :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-core-relative-*", context.allocator)
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    core_dir, core_join_err := os.join_path({dir, "packages", "core"}, context.allocator)
    testing.expect_value(t, core_join_err == nil, true)
    if core_join_err != nil {
        return
    }
    defer delete(core_dir)

    mk_core_err := os.make_directory_all(core_dir)
    testing.expect_value(t, mk_core_err == nil, true)
    if mk_core_err != nil {
        return
    }

    core_path, core_path_err := os.join_path({core_dir, "core.kvist"}, context.allocator)
    testing.expect_value(t, core_path_err == nil, true)
    if core_path_err != nil {
        return
    }
    defer delete(core_path)
    core_write_err := os.write_entire_file_from_string(core_path, `(package core)

(defmacro when [test & body]
  (quasiquote 123))`)
    testing.expect_value(t, core_write_err == nil, true)
    if core_write_err != nil {
        return
    }

    main_path, main_path_err := os.join_path({dir, "main.kvist"}, context.allocator)
    testing.expect_value(t, main_path_err == nil, true)
    if main_path_err != nil {
        return
    }
    defer delete(main_path)
    main_write_err := os.write_entire_file_from_string(main_path, `(package main)

(defn main [] -> int
  (when true 7))`)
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

    testing.expect_value(t, strings.contains(output, "return 123"), false)
    testing.expect_value(t, strings.contains(output, "return 7"), true)
}

@(test)
core_count_requires_shipped_counted_adoption :: proc(t: ^testing.T) {
    when kvist.EXPERIMENTAL_EXTENSIONS {
        for registrations in ([]string{
            `(defprotocol Counted (count [xs: $Self] -> int))
(extend-type Report Counted (count size))`,
            `(defn value-at [r: Report, i: int] -> int (+ r.n i))
(extend-type Report sizes.Access (count size) (nth value-at))`,
        }) {
            // Neither a same-named protocol nor Access alone changes core.
            source := fmt.tprintf(`(package main)
(import core "kvist:core")
(import "kvist:protocols" :refer [extend-type])
(import sizes "kvist:coll")
(defstruct Report [n: int])
(defn size [r: Report] -> int r.n)
%s
(defn measure [r: Report] -> int (core.count r))`, registrations)
            output, err, ok := kvist.compile_source(source)
            defer kvist.compile_error_delete(&err)
            defer delete(output)
            testing.expect(t, ok, err.message)
            if ok { testing.expect_value(t, strings.contains(output, "return len(r)"), true) }
        }
    }
}

@(test)
dotimes_expands_once_and_rejects_invalid_bindings :: proc(t: ^testing.T) {
    source :: `(package main)
(defn limit [] -> int 5)
(defn main []
  (dotimes [i (limit)]
    (when (= i 1) (continue))
    (println i)))`
    output, err, ok := kvist.compile_source(source)
    testing.expect(t, ok)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect_value(t, count_substring(output, "limit()"), 1)
    testing.expect(t, strings.contains(output, "for (kvist_index_"))
    testing.expect(t, !strings.contains(output, "make("))
    cases := []string{"n", "[i]", "[42 3]", "[i 1 2]", "[]"}
    for binding in cases {
        invalid := fmt.tprintf("(package main) (defn main [] (dotimes %s (println 1)))", binding)
        text, failure, valid := kvist.compile_source(invalid)
        if valid { delete(text) }
        defer if !valid { kvist.compile_error_delete(&failure) }
        testing.expect_value(t, valid, false)
        testing.expect(t, strings.contains(failure.message, "dotimes expects [index limit]"))
    }
}

@(test)
core_calls_constructed_by_macros_in_source_and_eval :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    definitions :: `(package main)
(defmacro sum-items [xs] (list (symbol (str "red" "uce")) '+ 0 xs))
`
    output, err, ok := kvist.compile_source(definitions + `
(defn total [xs: []int] -> int (sum-items xs))`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    testing.expect(t, strings.contains(output, "return kvist_core_coll__reduce_sum__"))
    evaluation, failure, evaluated := kvist.compile_eval_source(definitions, "(sum-items ([]int [1 2]))")
    defer delete(evaluation)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, evaluated, failure.message)
    testing.expect(t, strings.contains(evaluation, "kvist_core_coll__reduce_sum__"))
}

@(test)
generated_local_call_does_not_load_collection_library :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    output, err, ok := kvist.compile_source(`(package main)
(defmacro invoke [x] (list (symbol (str "m" "ap")) x x))
(defn sum [a: int, b: int] -> int (+ a b))
(defn answer [] -> int (let [map sum] (invoke 21)))`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    testing.expect(t, strings.contains(output, "kvist_keyword_map(21, 21)"))
    testing.expect(t, !strings.contains(output, "kvist_core_coll__"))
}

@(test)
protocol_overload_selects_exact_then_fixed_then_generic :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := `(package main)
(import c "kvist:coll")
(defn fallback [xs: (c.Counted $C)] -> int (c.count xs))
(defn fixed [xs: [$N]int] -> int 10)
(defn pair [xs: [2]int] -> int 20)
(defn text [xs: string] -> int 30)
(def classify (overload fixed text fallback pair))
(defn demo [a: [2]int, b: [3]int, c: []int]
  (println (classify a) (classify b) (classify c) (classify "hi")))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    for call in ([]string{"pair(a)", "fixed(b)", "fallback__kvist_mapping_", "text(\"hi\")"}) {
        testing.expect(t, strings.contains(output, call), call)
    }
}

@(test)
protocol_overload_rejects_ambiguous_receivers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for ty in ([]string{"string", "[$M]int", "(c.Counted $X)", "[]$X"}) {
        source := fmt.tprintf(`(package main)
(import c "kvist:coll")
(defn fallback [xs: (c.Counted $C)] -> int (c.count xs))
(defn fixed [xs: [$N]int] -> int 10)
(defn text [xs: string] -> int 30)
(defn other [xs: %s] -> int 40)
(def classify (overload other fixed text fallback))`, ty)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok, ty)
        testing.expect(t, strings.contains(err.message, "protocol overload"), err.message)
    }
}

@(test)
compile_keep_requires_boolean_result_flag :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := `(package main)
(defn bad [x: int] -> [value: int, code: int] (return x 0))
(defn main [] (let [xs (keep bad ([]int [1 2])) :defer] (println xs)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(err.message, "ok: bool") && strings.contains(err.message, "callback"), err.message)
}
