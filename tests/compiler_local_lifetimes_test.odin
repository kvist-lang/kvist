package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
local_lifetimes_resolve_shadowed_writes_and_last_reads :: proc(t: ^testing.T) {
    source :: `(package main)
(defn views [xs: []int ys: []int] -> int
  (let [v xs]
    (let [v v]
      (set! v ys)
      (println (len v)))
    (len v)))`
    rows, issue, ok := kvist.lifetimes_locals_source("new.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, rows,
        "file\tline\tcolumn\tdeclaration\tlocal\tbinding_line\tbinding_column\tkind\tdetail\n" +
        "new.kvist\t3\t11\tviews\tv\t3\t9\tinitializer\txs\n" +
        "new.kvist\t4\t13\tviews\tv\t4\t11\tcopy\tv at 3:9\n" +
        "new.kvist\t4\t13\tviews\tv\t4\t11\tinitializer\tv\n" +
        "new.kvist\t5\t15\tviews\tv\t4\t11\treassign\tys\n" +
        "new.kvist\t6\t21\tviews\tv\t4\t11\tlast-use\tv\n" +
        "new.kvist\t7\t10\tviews\tv\t3\t9\tlast-use\tv\n")
}

@(test)
local_lifetimes_share_kvo005_origins_and_preserve_checks :: proc(t: ^testing.T) {
    source :: `(package main)
(defn bad-view [xs: []int] -> []int
  (let [a ([2]int [1 2]) v xs]
    (set! v a[:])
    v))
(defn sometimes [xs: []int flag: bool] -> []int
  (let [a ([2]int [1 2]) v xs]
    (when flag (set! v a[:]))
    v))
(defn safe [xs: []int] -> []int
  (let [v xs] v))`
    rows, issue, ok := kvist.lifetimes_locals_source("views.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\t4\t13\tbad-view\tv\t3\t26\tborrow\tlocal storage of a at 3:9",
        "\t4\t13\tbad-view\tv\t3\t26\treassign\ta[:]",
        "\t5\t5\tbad-view\ta\t3\t9\tdiagnostic\tKVO005 definite local storage escape",
        "\t5\t5\tbad-view\tv\t3\t26\tlast-use\tv",
        "\t9\t5\tsometimes\ta\t7\t9\tdiagnostic\tKVO005 possible escape",
        "\tsafe\tv\t11\t9\tescape\tv",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect_value(t, strings.count(rows, "KVO005"), 2)
    check_local_escape(t, source, "a", "v")
}

@(test)
local_lifetimes_separate_scope_cleanup_delete_and_transfer :: proc(t: ^testing.T) {
    source :: `(package main)
(defn count-local [] -> int
  (let [buf (make [dynamic]int 2)] (len buf)))
(defn release []
  (let [buf (make [dynamic]int 2)] (delete buf)))
(defn give [] -> [dynamic]int
  (let [buf (make [dynamic]int 2)] buf))`
    rows, issue, ok := kvist.lifetimes_locals_source("buffers.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\tcount-local\tbuf\t3\t9\tcleanup-needed\tAlways on Return (Synthetic)",
        "\trelease\tbuf\t5\t9\tdelete\tbuf",
        "\tgive\tbuf\t7\t9\ttransfer\tReturn",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect_value(t, strings.count(rows, "\tcleanup-needed\t"), 1)
}

@(test)
local_lifetimes_retain_the_original_storage_across_replacement :: proc(t: ^testing.T) {
    source :: `(package main)
(defn saved [input: []int] -> []int
  (let [items: []int [1 2 3] previous items]
    (set! items input[:])
    previous))
(defn replaced [input: []int] -> []int
  (let [temp input] (set! temp ([]int [1 2])) temp))`
    rows, issue, ok := kvist.lifetimes_locals_source("replaced.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\t3\t39\tsaved\tprevious\t3\t30\tcopy\titems at 3:9",
        "\t4\t17\tsaved\titems\t3\t9\treassign\tinput[:]",
        "\t5\t5\tsaved\titems\t3\t22\tdiagnostic\tKVO005 definite",
        "\t7\t32\treplaced\ttemp\t7\t9\treassign\t([]int [1 2])",
        "\t7\t47\treplaced\ttemp\t7\t32\tdiagnostic\tKVO005 definite",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
}

@(test)
local_lifetimes_identify_pattern_siblings_and_owned_fields :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Row [items: [dynamic]int])
(defn fresh [n: int] -> Row
  (Row :items (make [dynamic]int n)))
(defn fast [ok: bool] -> [row: Row hit?: bool]
  (return (fresh 1) ok))
(defn step [ok: bool] -> Row
  (let [[row hit?] (fast ok)]
    (when hit? (return row))
    (delete row.items))
  (fresh 2))`
    rows, issue, ok := kvist.lifetimes_locals_source("step.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\t8\t20\tstep\thit?\t8\t14\tinitializer\t(fast ok)",
        "\t8\t20\tstep\trow.items\t8\t10\tacquire\t(fast ok)",
        "\t9\t24\tstep\trow.items\t8\t10\ttransfer\tReturn",
        "\t10\t13\tstep\trow.items\t8\t10\tdelete\trow.items",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect_value(t, strings.count(rows, "\thit?\t"), 1)
}
