package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

CONDITIONAL_HANDLES :: `(package main)
(def Token (distinct rawptr))
(def Key Token)
(defn read [input: Token] -> [value: Token ok: bool] (return input true))
(defn echo [item: $T] -> [copy: T ok: bool] (return item true))
(defn alternate [item: Key] -> [result: Key hit: bool] (return item false))
`

@(test)
conditional_handles_preserve_aliases_and_scope :: proc(t: ^testing.T) {
    for sample in ([]struct{expr, first_type: string}{
        {"(if choose (read h) (alternate h))", "Token"},
        {"(if choose (alternate h) (read h))", "Key"},
        {"(if choose (let [h h] (read h)) (do (alternate h)))", "Token"},
        {"(if choose (read h) (echo h))", "Token"},
        {"(do (alternate h))", "Key"},
        {"(let [h h] (read h))", "Token"},
    }) {
        source := fmt.tprintf(CONDITIONAL_HANDLES + `
(defn run [h: Token choose: bool] -> [out: Token hit: bool]
  (let [[picked ok] %s] (return picked ok)))`, sample.expr)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", sample.expr, issue.message) { continue }
        start := strings.index(code, "run :: proc(")
        if !testing.expect(t, start >= 0, code) { continue }
        testing.expect(t, strings.contains(code[start:], fmt.tprintf(": %s\n", sample.first_type)), code)
        bound := strings.index(code, "picked, ok := kvist_thread_")
        testing.expect(t, bound > 0 && bound < strings.index(code, "return picked, ok"), code)
        for name in ([]string{"read", "alternate"}) {
            call := fmt.tprintf("%s(h)", name)
            expected := 1 if strings.contains(sample.expr, name) else 0
            testing.expectf(t, strings.count(code, call) == expected && strings.index(code, call) < bound, "%s: %s", sample.expr, code)
        }
    }
}

@(test)
conditional_handles_keep_try_status :: proc(t: ^testing.T) {
    for expr in ([]string{
        "(inspect h)",
        "(do (inspect h))",
        "(let [h h] (inspect h))",
        "(if choose (inspect h) (inspect h))",
    }) {
        source := fmt.tprintf(CONDITIONAL_HANDLES + `
(defn inspect [item: Key] -> [copy: Key n: int ok: bool] (return item 4 true))
(defn run [h: Token choose: bool] -> [out: Token n: int hit: bool]
  (let [[picked size] (try %s)] (return picked size true)))`, expr)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok, "%s: %s", expr, issue.message) { continue }
        testing.expect_value(t, strings.count(code, "inspect(h)"), strings.count(expr, "(inspect h)"))
        guard := strings.index(code, "if !(kvist_try_")
        testing.expect(t, guard > strings.last_index(code, "inspect(h)") && guard < strings.index(code, "return picked, size, true"), code)
        testing.expect_value(t, strings.count(code, "hit = kvist_try_"), 1)
    }
}

@(test)
conditional_handles_reject_distinct_types :: proc(t: ^testing.T) {
    for sample in ([][2]string{
        {"(if choose (alternate h) (other x))", "different types Key and Other"},
        {"(if choose (other x) (read h))", "different types Other and Token"},
        {"(if choose (read h) (raw nil))", "different types Token and rawptr"},
    }) {
        source := fmt.tprintf(CONDITIONAL_HANDLES + `
(def Other (distinct rawptr))
(defn other [p: Other] -> [value: Other ok: bool] (return p true))
(defn raw [p: rawptr] -> [value: rawptr ok: bool] (return p true))
(defn run [h: Token x: Other choose: bool]
  (let [[picked ok] %s] (println picked ok)))`, sample[0])
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, sample[1]), "%s: %s", sample[0], issue.message)
    }
}

// The unsafe branch has the same nominal type, sometimes even the same
// local spelling. Only the origin of its returned handle differs.
@(test)
conditional_handles_reject_unproven_storage :: proc(t: ^testing.T) {
    prefix :: CONDITIONAL_HANDLES + `
(defn fresh [] -> [value: Token ok: bool] (return (Token (rawptr (alloc int))) true))
(defn local [] -> [value: Token ok: bool]
  (let [n 3] (return (Token (rawptr (addr n))) true)))
(defn run [h: Token choose: bool] -> [out: Token hit: bool]
  (let [`
    for binding in ([]string{
        "[picked ok] (if choose (read h) (fresh))",
        "[picked ok] (if choose (local) (alternate h))",
        "[picked ok] (if choose (let [n 5 h (Token (rawptr (addr n)))] (read h)) (read h))",
        "[picked ok] (do (fresh))",
        "picked (try (let [n 5 h (Token (rawptr (addr n)))] (read h)))",
        "picked (try (if choose (read h) (fresh)))",
    }) {
        source := fmt.tprintf("%s%s] (return picked true)))", prefix, binding)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        at_binding := issue.span.start >= len(prefix) && issue.span.start < len(prefix)+len(binding)
        testing.expectf(t, !ok && at_binding && issue.message != "", "%s: %s", binding, issue.message)
    }
}

@(test)
conditional_handles_require_one_live_origin :: proc(t: ^testing.T) {
    prefix :: CONDITIONAL_HANDLES + `
(defstruct Box [handle: Key id: int])
(defn boxed [b: Box] -> [n: int copy: Box] (return b.id b))
(defn forward [unused: Token item: Token] -> [value: Token ok: bool] (read item))
(defn run [h: Token other: Token first: Box second: Box choose: bool]
  (let [[a b] `
    for sample in ([]struct{expr: string, bad_slot: int}{
        {"(if choose (forward other h) (let [alias h] (read alias)))", 0},
        {"(if choose (boxed first) (do (boxed first)))", 0},
        {"(if choose (read h) (read other))", 1},
        {"(if choose (forward h other) (read h))", 1},
        {"(if choose (let [h other] (read h)) (read h))", 1},
        {"(if choose (boxed first) (boxed second))", 2},
        {"(do (set! h other) (read h))", 1},
    }) {
        source := fmt.tprintf("%s%s] (println a b)))", prefix, sample.expr)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if sample.bad_slot == 0 {
            testing.expectf(t, ok, "%s: %s", sample.expr, issue.message)
        } else {
            expected := fmt.tprintf("cannot prove a common live input for result %d", sample.bad_slot)
            testing.expectf(t, !ok && strings.contains(issue.message, expected), "%s: %s", sample.expr, issue.message)
        }
    }
}

@(test)
conditional_handles_try_runs_only_selected_branch :: proc(t: ^testing.T) {
    source :: `(package main)
(def Token (distinct rawptr))
(def Key Token)
(defn inspect [h: Token] -> [copy: Token n: int ok: bool] (return h 5 true))
(defn skip [h: Key] -> [copy: Key n: int ok: bool] (return h 9 false))
(defn run [h: Key choose: bool] -> [out: Token n: int hit: bool]
  (let [[copy n] (try (let [alias h] (if choose (inspect alias) (do (skip alias)))))]
    (return copy n true)))
(defn main []
  (let [n 2 h (Token (rawptr (addr n))) [a count ok] (run h true) [x zero hit] (run h false)]
    (println (= a h) count ok (= x (Token nil)) zero hit)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    dir, err := os.make_directory_temp("", "kvist-handle-status-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/main.odin", dir), output) == nil) { return }
    state, stdout, stderr, exec_err := os.process_exec(
        {command = {"odin", "run", dir, "-warnings-as-errors", fmt.tprintf("-out:%s/app", dir)}},
        context.allocator,
    )
    defer delete(stdout)
    defer delete(stderr)
    if !testing.expect(t, exec_err == nil && state.exited && state.exit_code == 0, string(stderr)) { return }
    testing.expect_value(t, string(stdout), "true 5 true true 0 false\n")
}

@(test)
conditional_handles_recheck_imported_helper :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-handle-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/lib/read.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(defn run [h: lib.Token other: lib.Token choose: bool] -> [out: lib.Token ok: bool]
  (let [[picked hit] (if choose (lib.read h other) (lib.read h h))]
    (return picked hit)))`
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    for changed, i in ([]bool{false, false, true, false}) {
        body := fmt.tprintf(`(package lib)
(def Token (distinct rawptr))
(defn- pick [a: Token b: Token] -> Token %s)
(defn read [a: Token b: Token] -> [out: Token ok: bool] (return (pick a b) true))`, "b" if changed else "a")
        testing.expect(t, os.write_entire_file_from_string(path, body) == nil)
        inputs := [?]kvist.Import_Fingerprint{{path, 2 if changed else 1}}
        for root in ([]string{cache, ""}) {
            graph, issue, ok := kvist.compile_path_with_package_artifacts(
                main, nil, root, imports_key = "graph", import_inputs = inputs[:],
            )
            defer kvist.compile_error_delete(&issue)
            defer kvist.package_emit_result_delete(&graph)
            if changed {
                testing.expectf(t, !ok && strings.contains(issue.message, "cannot prove a common live input"), "cache %s: %s", root, issue.message)
            } else {
                testing.expectf(t, ok, "cache %s: %s", root, issue.message)
                if i == 1 && root == cache { testing.expect(t, graph.packages_reused >= 2) }
            }
        }
    }
}
