package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

view_step_fixture :: `(package main)
(import xf "kvist:xf")
(defstruct State [items: [2]int])
(defn start [n: int] -> State (zero State))
(defn feed [s: ^State x: int] -> [v: []int emit?: bool]
  (set! s.items[0] x)
  (return s.items[:1] true))
(defn finish [s: ^State] -> [v: []int emit?: bool] (return nil false))
(defn close [s: ^State] (discard s))
(def views (xf.step start feed finish close 2))
(defn total [xs: []int] -> int
  (let [acc 0]
    (for [x xs] (mut! acc += x))
    acc))
`

@(test)
library_views_require_immediate_plain_projection :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    when !kvist.EXPERIMENTAL_EXTENSIONS {
        source :: view_step_fixture + `
(defn run [xs: []int] -> int (transduce (comp views (map total)) + 0 xs))`
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "borrowed step outputs require"), issue.message)
        return
    }
    for example in ([]struct {body, expected: string}{
        {`(defn ok [xs: []int] -> int (transduce (comp views (map total)) + 0 xs))`, ""},
        {`(defn save [xs: []int] -> [dynamic][]int (into [dynamic][]int views xs))`, "requires an immediate"},
        {`(defn bad [xs: []int] -> int (transduce (comp views (take 1) (map total)) + 0 xs))`, "requires an immediate"},
        {`(defn bad [xs: []int] -> int (transduce (comp views (map (fn [x: []int] -> int 1))) + 0 xs))`, "requires an immediate"},
        {`(defn pass [v: []int] -> []int v)
(defn save [xs: []int] -> [dynamic][]int (into [dynamic][]int (comp views (map pass)) xs))`, "return a plain value"},
        {`(defstruct Alias [items: []int])
(defn pack [v: []int] -> Alias (Alias v))
(defn save [xs: []int] -> [dynamic]Alias (into [dynamic]Alias (comp views (map pack)) xs))`, "return a plain value"},
    }) {
        source := strings.concatenate({view_step_fixture, example.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == (example.expected == ""), "%s: %s", example.body, err.message)
        if !ok { testing.expect(t, strings.contains(err.message, example.expected), err.message) }
    }
}

@(test)
library_views_reject_saved_or_forwarded_slices :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {body, expected: string}{
        {`(set! holder.saved v) 0`, "holder.saved"},
        {`(let [copy v[:]] (set! holder.saved copy)) 0`, "holder.saved"},
        {`(for [item v] (set! holder.saved v)) 0`, "holder.saved"},
        {`(total v)`, "only be read directly"},
        {`(let [p &v] (total p^))`, "only be read directly"},
        {`(let [p (addr v[0])] p^)`, "only be read directly"},
        {`(for [&item v] (discard item)) 0`, "by-value loop binding"},
    }) {
        source := strings.concatenate({view_step_fixture, `
(defstruct Holder [saved: []int])
(defvar holder: Holder (zero Holder))
(defn project [v: []int] -> int `, example.body, `)
(defn bad [xs: []int] -> int (transduce (comp views (map project)) + 0 xs))`})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok, example.body)
        testing.expectf(t, strings.contains(err.message, example.expected), "%s: %s", example.body, err.message)
    }
}

@(test)
library_views_require_state_backing :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {value, local: string}{
        {`(let [tmp (zero [2]int)] (return tmp[:] true))`, "tmp"},
        {`(return (make []int 2) true)`, ""},
        {`(let [s (zero State)] (return s.items[:] true))`, "s.items"},
        {`(when (= x 1) (return (make []int 2) true)) (return s.items[:] true)`, ""},
    }) {
        value := example.value
        prefix, _ := strings.replace_all(view_step_fixture, "(return s.items[:1] true)", value, context.temp_allocator)
        source := strings.concatenate({prefix, `(defn bad [xs: []int] -> int (transduce (comp views (map total)) + 0 xs))`}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok, value)
        if example.local != "" {
            testing.expect_value(t, err.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect(t, strings.contains(err.message, example.local) && err.note != nil, err.message)
        } else {
            testing.expectf(t, strings.contains(err.message, "state array field"), "%s: %s", value, err.message)
        }
    }
}

@(test)
library_view_projection_rejects_shadowing_locals :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for body in ([]string{
        `(defn bad [xs: []int total: (fn [group: []int] -> int)] -> int
  (transduce (comp views (map total)) + 0 xs))`,
        `(defn bad [xs: []int] -> int
  (let [total (fn [x: []int] -> int 777)]
    (transduce (comp views (map total)) + 0 xs)))`,
        `(defn bad [xs: []int] -> int
  (let [total (fn [x: []int] -> int 777)
        rule (comp views (map total))]
    (transduce rule + 0 xs)))`,
    }) {
        source := strings.concatenate({view_step_fixture, body}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, body) { continue }
        testing.expect(t, strings.contains(err.message, "local binding"), err.message)
        testing.expect_value(t, source[err.span.start:err.span.end], "total")
    }
}
