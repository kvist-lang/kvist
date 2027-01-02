package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

external_view_fixture :: `(package main)
(def Ticket (distinct rawptr))
(defstruct Pool [n: int])
(defn acquire [pool: ^Pool] -> Ticket :lifetime [:view pool] (zero Ticket))
(defn advance [t: Ticket] -> Ticket :lifetime [:view t] (zero Ticket))
(defn release-all [pool: ^Pool] :lifetime [:end pool] (set! pool^.n 0))
(defn flush [p: ^Pool] (release-all p))
(defn inspect [t: Ticket] -> int 1)
(defn copy-to [input: Ticket destination: ^Pool] -> [original: int output: Ticket]
  :lifetime [:view output destination]
  (return (inspect input) (acquire destination)))
(defn pass [input: Ticket flag: bool] -> Ticket
  (if flag (let [newer (advance input)] newer) input))
`

check_external_reads :: proc(t: ^testing.T, body: string, expected: []string) {
    source := fmt.tprintf("%s(defn check [flag: bool]\n%s)", external_view_fixture, body)
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, !strings.contains(result.output, ":lifetime"))
    if !testing.expect_value(t, len(result.warnings), len(expected)) { return }
    for warning, i in result.warnings {
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, source[warning.span.start:warning.span.end], expected[i])
    }
}

@(test)
external_views_follow_the_selected_result_and_owner :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    check_external_reads(t, `(let [left (Pool) right (Pool)
        old (acquire (addr left)) current (pass old flag)
        [number copied] (copy-to :destination (addr right) :input current)]
      (println (inspect old) (inspect current))
      (flush (addr left))
      (println number (inspect copied))
      (let [fresh (acquire (addr left))]
        (println (inspect fresh) (inspect old) (inspect current))
        (release-all (addr right))
        (println (inspect fresh) (inspect copied))))`, {"old", "current", "copied"})
}

@(test)
external_views_distinguish_lexical_owners_and_branch_paths :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    check_external_reads(t, `(let [pool (Pool) other (Pool)
        original (acquire (addr pool)) chosen (if flag original (acquire (addr other)))]
      (let [pool (Pool) inside (acquire (addr pool))]
        (release-all (addr pool))
        (println (inspect original) (inspect inside)))
      (when flag (release-all (addr other)))
      (println (inspect original) (inspect chosen))
      (set! chosen original)
      (println (inspect chosen)))`, {"inside", "chosen"})
    check_external_reads(t, `(let [pool (Pool) ticket (acquire (addr pool))]
      (defer (release-all (addr pool)))
      (println (inspect ticket)))`, nil)
}

@(test)
external_views_require_overload_agreement :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for source in ([]string{"a", "b"}) {
        code := fmt.tprintf(`%s
(defn narrow [a: Ticket b: Ticket n: int] -> [t: Ticket ok: bool] :lifetime [:view t a] (return a true))
(defn wide [a: Ticket b: Ticket n: i64] -> [t: Ticket ok: bool] :lifetime [:view t %s] (return %s true))
(def lookup (overload narrow wide))
(defn run []
  (let [x (Pool) y (Pool) a (acquire (addr x)) b (acquire (addr y))
        [t ok] (lookup a b 1)]
    (release-all (addr x))
    (when ok (println (inspect t)))))`, external_view_fixture, source, source)
        result, issue, ok := kvist.compile_source_with_map(code)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expect(t, ok, issue.message) { return }
        if !testing.expect_value(t, len(result.warnings), 1 if source == "a" else 0) { return }
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, code[warning.span.start:warning.span.end], "t")
        }
    }
}
