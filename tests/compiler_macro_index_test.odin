package tests

import "core:testing"
import "core:strings"
import "core:fmt"
import kvist "../src/odin/kvist"

@(test)
macro_index_preserves_shadowing_and_generated_definitions :: proc(t: ^testing.T) {
    sources := []string{
        `(package main)
(defmacro answer [] 1)
(defmacro answer [] 23)
(def result (answer))`,
        `(package main)
(defmacro answer [] 1)
(defmacro install [] '(defmacro answer [] 23))
(install)
(def result (answer))`,
        `(package main)
(defmacro install [] '(defmacro answer [] 23))
(install)
(def result (answer))`,
    }
    for source in sources {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer delete(err.message)
        testing.expect_value(t, ok, true)
        if !ok {
            testing.expect_value(t, err.message, "")
            continue
        }
        testing.expect_value(t, strings.contains(output, "result :: 23"), true)
        testing.expect_value(t, kvist.active_macro_lookup_index == nil, true)
    }
}

@(test)
macro_index_restores_outer_scope_after_success_and_error :: proc(t: ^testing.T) {
    outer_macros := []kvist.User_Macro{{name = "outer"}}
    outer := kvist.Macro_Lookup_Index{
        macros = outer_macros,
        positions = make(map[string]int),
    }
    defer delete(outer.positions)
    outer.positions["outer"] = 0
    previous := kvist.active_macro_lookup_index
    kvist.active_macro_lookup_index = &outer
    defer kvist.active_macro_lookup_index = previous

    sources := []string{
        `(package main) (defmacro value [] 42) (def result (value))`,
        `(package main) (defmacro value [x] x) (def result (value))`,
    }
    for source, index in sources {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer delete(err.message)
        testing.expect_value(t, ok, index == 0)
        testing.expect_value(t, kvist.active_macro_lookup_index == &outer, true)
        _, found := kvist.find_user_macro(outer_macros, "outer")
        testing.expect_value(t, found, true)
    }
    // A different environment must not accidentally use the active index,
    // even if its length matches. Smaller slices must also use their own scope.
    other := []kvist.User_Macro{{name = "other"}}
    _, found_other := kvist.find_user_macro(other, "other")
    _, found_outer := kvist.find_user_macro(other, "outer")
    _, found_empty := kvist.find_user_macro(outer_macros[:0], "outer")
    testing.expect_value(t, found_other, true)
    testing.expect_value(t, found_outer, false)
    testing.expect_value(t, found_empty, false)
}

@(test)
macro_index_tracks_generated_macro_buffer_growth :: proc(t: ^testing.T) {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, `(package main)
(defmacro install [name value]
  (quasiquote (defmacro (unquote name) [] (unquote value))))
`)
    for i in 0..<256 {
        fmt.sbprintf(&builder, "(install generated-%d %d)\n", i, i)
    }
    strings.write_string(&builder, "(def result (generated-255))\n")
    output, err, ok := kvist.compile_source(strings.to_string(builder))
    defer delete(output)
    defer delete(err.message)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    testing.expect_value(t, strings.contains(output, "result :: 255"), true)
    testing.expect_value(t, kvist.active_macro_lookup_index == nil, true)
}

@(test)
macro_expansion_splices_nested_siblings_in_order :: proc(t: ^testing.T) {
    source := `(package main)
(defmacro spread [& xs] xs)
(defmacro empty-out [] (forms))
(defmacro pair [x] (forms x (quasiquote (+ (unquote x) 1))))
(defmacro top [] (forms '(def first-value 3) '(def second-value 7)))
(top)
(defn main []
  (println (empty-out) (spread (pair first-value) (empty-out) (pair second-value)) 9))`
    output, err, ok := kvist.compile_source(source)
    testing.expect(t, ok)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect(t, strings.contains(output, "first_value :: 3"))
    testing.expect(t, strings.contains(output, "second_value :: 7"))
    testing.expect(t, strings.contains(output,
        "fmt.println(first_value, (first_value) + (1), second_value, (second_value) + (1), 9)"))
}

@(test)
macro_expansion_preserves_single_form_slots_and_nested_errors :: proc(t: ^testing.T) {
    sources := []string{
        `(package main)
(defmacro pair [] (forms 1 2))
(defn main [] (let [x (pair)] (println x)))`,
        `(package main)
(defmacro broken [] (error "nested failure"))
(defmacro multi [] (forms '(def ok 1) '(broken)))
(multi)`,
    }
    messages := []string{"expected single macro form value", "nested failure"}
    for source, i in sources {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok)
        testing.expect(t, strings.contains(err.message, messages[i]))
        if i == 0 {
            testing.expect_value(t, err.span.start, strings.index(source, "(pair)"))
        }
    }
}

@(test)
macro_result_ownership_distinguishes_rest_arguments_from_generated_forms :: proc(t: ^testing.T) {
    // A rest argument list owns only the outer buffer. Each expansion of
    // that list must survive the original syntax and all other expansions.
    original := kvist.CST_Form{kind = .List}
    append(&original.items, kvist.CST_Form{kind = .Symbol, text = "foo"})
    rest := kvist.macro_forms_value([]kvist.CST_Form{original})
    copies, _, copied := kvist.macro_take_forms(&rest, {})
    testing.expect(t, copied && len(copies) == 1)
    kvist.macro_value_delete_backing(&rest)
    delete(original.items)
    if !copied || len(copies) != 1 { return }
    defer delete(copies)
    defer kvist.delete_cst_form(&copies[0])
    testing.expect_value(t, copies[0].items[0].text, "foo")

    // A constructed sequence owns both levels. Its previous owner must
    // tolerate normal cleanup after the ownership transfer.
    generated := kvist.macro_owned_forms_value([]kvist.CST_Form{kvist.clone_cst_form(copies[0])})
    address := raw_data(generated.forms)
    moved, _, moved_ok := kvist.macro_take_forms(&generated, {})
    testing.expect(t, moved_ok && len(moved) == 1)
    testing.expect(t, raw_data(moved) == address)
    kvist.macro_value_delete_backing(&generated)
    if !moved_ok || len(moved) != 1 { return }
    defer delete(moved)
    defer kvist.delete_cst_form(&moved[0])
    testing.expect_value(t, moved[0].items[0].text, "foo")
}

@(test)
macro_expansion_can_use_owned_bindings_more_than_once :: proc(t: ^testing.T) {
    source := `(package main)
(defmacro- twice [xs] (concat xs xs))
(defmacro twice-pair [x]
  (let [expr (quasiquote (+ (unquote x) 2))
        pair (forms expr expr)]
    (twice pair)))
(defn main [] (println (twice-pair 3)))`
    output, err, ok := kvist.compile_source(source)
    testing.expect(t, ok)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect_value(t, strings.count(output, "(3) + (2)"), 4)
}
