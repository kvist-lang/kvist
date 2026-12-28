package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
try_validates_status_and_payload_before_odin :: proc(t: ^testing.T) {
    prefix := `(package main)
(import str "core:strings")
(defenum Input-Error [None Invalid])
(defenum Range-Error [None Invalid])
(defenum State [Ready Failed])
(defn read [] -> [x: int ok: bool] (return 5 true))
(defn parse [] -> [x: int err: Input-Error] (return 5 nil))
(defn pair [] -> [x: int y: int ok: bool] (return 1 2 true))
(defn validate [] -> rawptr nil)
(defn check [] -> bool true)
(defn state [] -> [x: int s: State] (return 4 .Ready))
(defn num [] -> int 7)
`
    for example in ([][2]string{
        {"(def value (try (read)))", "enclosing function"},
        {"(defn f [] (try (validate)))", "enclosing function"},
        {"(defn f [] -> bool (try))", "exactly one call"},
        {"(defn f [] -> bool (try (read) (num)))", "exactly one call"},
        {"(defn f [] -> bool (let [n (try 4)] true))", "known result signature"},
        {"(defn f [] -> bool (let [n (try (missing))] true))", "known result signature"},
        {"(defn f [] -> bool (try (check)) true)", "known error status"},
        {"(defn f [] -> int (try (num)) 0)", "known error status"},
        {"(defn f [] -> State (let [n (try (state))] .Ready))", "known error status"},
        {"(defn f [] -> bool (let [n (try (parse))] true))", "cannot propagate"},
        {"(defn f [] -> Range-Error (let [n (try (parse))] nil))", "cannot propagate"},
        {"(defn f [] -> rawptr (let [n (try (read))] nil))", "cannot propagate"},
        {"(defn f [] -> bool (try (read)) true)", "produces a value"},
        {"(defn f [] -> rawptr (let [n (try (validate))] nil))", "produces no value"},
        {"(defn f [] -> bool (let [n (try (pair))] true))", "destructuring vector"},
        {"(defn f [] -> bool (let [[n m] (try (read))] true))", "got 2 bindings"},
        {"(defn f [] -> bool (let [n: string (try (read))] true))", "expected string"},
        {"(defn f [] -> bool (defer (try (read))) true)", "try requires"},
        {`(defn f [] -> bool (let [s (try (str.replace "a" "a" "b"))] true))`, "known result signature"},
    }) {
        source := fmt.tprintf("%s%s", prefix, example[0])
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, example[1]), "%s gave %s", example[0], issue.message)
        testing.expectf(t, issue.span.start >= len(prefix), "wrong source location: %s", example[0])
    }
}

@(test)
try_uses_the_source_exit_and_keeps_hygienic_call_spans :: proc(t: ^testing.T) {
    source := `(package main)
(defn get-num [p: bool] -> [n: int ok: bool] (return 7 p))
(defn outer [kvist-try-1: int] -> [answer: int valid?: bool]
  (set! answer 8)
  (let [n: int (try (get-num false))]
    (return (+ kvist-try-1 n) true)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    code := result.output
    testing.expect_value(t, strings.count(code, "get_num(false)"), 1)
    testing.expect(t, strings.contains(code, "n, kvist_try_2 := get_num(false)"), code)
    testing.expect(t, strings.contains(code, "valid_p = kvist_try_2"), code)
    testing.expect(t, !strings.contains(code, "try("), code)
    at := strings.index(source, "(try ")
    mapped := false
    for entry in result.source_map {
        if entry.source_span.start == at { mapped = true }
    }
    testing.expect(t, mapped)
}

@(test)
try_rejects_ambiguous_partial_ownership :: proc(t: ^testing.T) {
    code, issue, ok := kvist.compile_source(`(package main)
(defn maybe [input: [dynamic]int success: bool] -> [items: [dynamic]int ok: bool]
  (if success (return input true))
  (return ([dynamic]int [7]) false))
(defn size [xs: [dynamic]int] -> [n: int ok: bool]
  (let [a (try (maybe xs false))]
    (return (count a) true)))`)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "try cannot prove cleanup for result 1"), issue.message)
}

@(test)
try_does_not_capture_existing_procedures_or_quoted_calls :: proc(t: ^testing.T) {
    code, issue, ok := kvist.compile_source(`(package main)
(defn try [v: int] -> int (+ v 1))
(defn f [] -> int (try 8))`)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok && strings.contains(code, "return try(8)"), issue.message)
    quoted, err, valid := kvist.compile_source(`(package main)
(defn f [] -> Data (quote (try (unknown))))`)
    defer delete(quoted)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, valid, err.message)
}

@(test)
try_status_from_a_block_obeys_the_enclosing_contract :: proc(t: ^testing.T) {
    header :: `(package main)
(defenum Send-Error [None Closed])
(defenum File-Error [None Missing])
(defn send [n: int] -> Send-Error .None)
(defn pass [err: Send-Error item: int] -> Send-Error err)
`
    for example in ([][2]string{
        {`(defn run [] -> Send-Error (try (let [n 3] (send n))) nil)`, ""},
        {`(defn run [] -> File-Error (try (let [n 3] (send n))) nil)`, "cannot propagate"},
        {`(defn run [xs: []int] -> Send-Error (try (transduce (take 3) pass (zero Send-Error) xs)) nil)`, ""},
        {`(defn run [] -> Send-Error (let [n (try (do (send 1)))] nil))`, "produces no value"},
        {`(defn run [] -> bool (try (let [ok true] ok)) true)`, "known result signature"},
    }) {
        source := strings.concatenate({header, example[0]})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == (example[1] == "") && strings.contains(err.message, example[1]), "%s: %s", example[0], err.message)
    }
}
