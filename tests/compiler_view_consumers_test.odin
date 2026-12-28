package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
library_views_check_terminal_reducers_and_helpers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for example in ([]struct {reducer, expected: string}{
        {"add", ""},
        {`(fn [n: int v: []int] -> int (+ n (len v)))`, ""},
        {`(fn [n: int v: []int] -> int (+ n (score v[:])))`, ""},
        {`(fn [n: int v: []int] -> int (do (set! holder.saved v) n))`, "borrowed library view"},
        {`(fn [n: int v: []int] -> int (expose v))`, "borrowed library view"},
        {`(fn [n: int v: []int] -> int (cycle v))`, "cannot prove synchronous"},
        {`(fn [n: int v: []int] -> int (let [copy v] (total copy)))`, "borrowed library view"},
        {`(fn [n: int v: []int] -> int (let [score expose] (score v)))`, "cannot prove synchronous"},
        {`(fn [n: int v: []int] -> int (do (set! v[0] n) n))`, "borrowed library view"},
        {`(fn [n: int v: []int] -> int (odin "n"))`, "raw Odin"},
    }) {
        source := strings.concatenate({view_step_fixture, `
(defstruct Holder [saved: []int])
(defvar holder: Holder (zero Holder))
(defn store [v: []int] -> int (set! holder.saved v) 0)
(defn expose [v: []int] -> int (store v[:]))
(defn cycle [v: []int] -> int (+ 1 (cycle v)))
(defn score [v: []int] -> int (total v))
(defn add [n: int v: []int] -> int (+ n (score v)))
(defn run [xs: []int] -> int (transduce views `, example.reducer, ` 0 xs))`}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == (example.expected == "") && strings.contains(err.message, example.expected),
                        "%s expected '%s', got '%s'", example.reducer, example.expected, err.message)
    }
}

@(test)
library_views_reject_alias_shadowing_builtin_len :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for alias in ([]string{`(def len expose)`, `(odin "len :: expose")`}) {
        source := strings.concatenate({view_step_fixture, `
(defvar saved: []int nil)
(defn expose [v: []int] -> int (set! saved v) 0)
`, alias, `
(defn add [n: int v: []int] -> int (+ n (len v)))
(defn run [xs: []int] -> int (transduce views add 0 xs))`}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "cannot prove synchronous"), err.message)
    }
}

@(test)
library_view_checks_respect_local_declarations_and_named_returns :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for body in ([]string{
        `(def score expose) (transduce (comp views (map score)) + 0 xs)`,
        `(def add leak) (transduce views add 0 xs)`,
        `(def feed substitute) (transduce views add 0 xs)`,
        `(transduce views local-alias 0 xs)`,
        `(transduce views local-ref 0 xs)`,
        `(transduce views via-helper 0 xs)`,
    }) {
        source := strings.concatenate({view_step_fixture, `
(defvar saved: []int nil)
(defn expose [v: []int] -> int (set! saved v) 0)
(defn score [v: []int] -> int (len v))
(defn leak [n: int v: []int] -> int (expose v))
(defn add [n: int v: []int] -> int (+ n (score v)))
(defn substitute [s: ^State x: int] -> [v: []int emit?: bool] (return saved true))
(def Callback (fn [v: []int] -> int))
(defn local-ref [n: int v: []int] -> int
  (let [fs ([]Callback [expose])] (for [&score fs] (discard (score v))) n))
(defn local-alias [n: int v: []int] -> int (def score expose) (+ n (score v)))
(defn helper [v: []int] -> [score: (fn [v: []int] -> int) n: int]
  (set! score expose)
  (return score (score v)))
(defn via-helper [n: int v: []int] -> int (let [[_ size] (helper v)] (+ n size)))
(defn run [xs: []int] -> int `, body, `)`}, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && (strings.contains(err.message, "local binding") ||
            strings.contains(err.message, "borrowed library view")), "%s: %s", body, err.message)
    }
}
