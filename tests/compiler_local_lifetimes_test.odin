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
        "\t9\t24\tstep\trow.items\t8\t10\ttransfer\tReturn [hit? at 9:11 true]",
        "\t10\t13\tstep\trow.items\t8\t10\tdelete\trow.items [hit? at 9:11 false]",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect_value(t, strings.count(rows, "\thit?\t"), 1)
}

@(test)
local_lifetimes_follow_guarded_cleanup_into_generated_odin :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Row [items: [dynamic]int])
(defn fresh [n: int] -> Row
  (Row :items (make [dynamic]int n)))
(defn fast [ok: bool] -> [row: Row hit?: bool]
  (return (fresh 1) ok))
(defn step [ok: bool] -> Row
  (let [[row hit?] (fast ok)]
    (when hit? (return row)))
  (fresh 2))`
    rows, issue, ok := kvist.lifetimes_locals_source("step.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\tstep\trow.items\t8\t10\tacquire\t(fast ok)\n",
        "\tstep\trow.items\t8\t10\ttransfer\tReturn [hit? at 9:11 true]\n",
        "\tstep\trow.items\t8\t10\tcleanup-needed\tAlways on Fallthrough (Synthetic) [hit? at 9:11 false]\n",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect_value(t, strings.count(rows, "cleanup-needed"), 1)
    output, failure, compiled := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, compiled, failure.message) { return }
    step := aggregate_handoff_proc_body(output, "step")
    testing.expect(t, strings.contains(step, "if hit_p {\n            return row\n        }\n        delete(row.items)"), step)
    testing.expect_value(t, strings.count(step, "delete("), 1)
}

@(test)
local_lifetimes_keep_only_guards_shared_at_joins_and_loop_exits :: proc(t: ^testing.T) {
    source :: `(package main)
(defn keep-one [outer: bool inner: bool xs: []int] -> int
  (let [buf (make [dynamic]int 1)]
    (if outer
      (do
        (when inner (return (len buf)))
        (println buf))
      (println xs))
    (delete buf)
    3))
(defn retry [flag: bool xs: []int] -> int
  (let [buf (make [dynamic]int 1)]
    (for [x xs]
      (when flag (return (len buf)))
      (when (> x 0) (break)))
    (delete buf)
    3))`
    rows, issue, ok := kvist.lifetimes_locals_source("loop.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\tcleanup-needed\tAlways on Return (Explicit) [outer at 4:9 true] [inner at 6:15 true]\n",
        "\tlast-use\tbuf [outer at 4:9 true] [inner at 6:15 false]\n",
        "\tkeep-one\tbuf\t3\t9\tdelete\tbuf\n",
        "\tcleanup-needed\tAlways on Return (Explicit) [[x xs] at 13:10 iteration] [flag at 14:13 true]\n",
        "\tretry\tbuf\t12\t9\tdelete\tbuf\n",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
}

@(test)
local_lifetimes_distinguish_conditional_borrows_from_joined_escapes :: proc(t: ^testing.T) {
    source :: `(package main)
(defn leak [flag: bool input: []int] -> []int
  (let [a ([2]int [1 2]) v a[:]]
    (when flag (return v))
    input))
(defn choose [flag: bool] -> []int
  (let [a ([2]int [1 2]) b ([2]int [3 4]) v (if flag a[:] b[:])]
    v))
(defn assign [flag: bool x: []int y: []int] -> int
  (let [v x]
    (if flag (do (set! v y) (println v)) (set! v x))
    (len v)))
(defunion Choice [text: string number: int])
(defn read [c: Choice x: []int y: []int] -> int
  (let [v x]
    (type-case c
      (string name) (do (println name) (set! v y))
      (set! v x))
    (len v)))`
    rows, issue, ok := kvist.lifetimes_locals_source("views.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\tdiagnostic\tKVO005 definite local storage escape [flag at 4:11 true]\n",
        "\tescape\tv [flag at 4:11 true]\n",
        "\tborrow\tlocal storage of a at 7:9 [flag at 7:49 true]\n",
        "\tborrow\tlocal storage of b at 7:26 [flag at 7:49 false]\n",
        "\tdiagnostic\tKVO005 possible escape\n",
        "\treassign\ty [flag at 11:9 true]\n",
        "\treassign\tx [flag at 11:9 false]\n",
        "\tassign\tv\t10\t9\tlast-use\tv\n",
        "\treassign\ty [arm at 17:21]\n",
        "\treassign\tx [arm at 18:7]\n",
        "\tread\tv\t15\t9\tlast-use\tv\n",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
}

@(test)
visible_element_writes_override_cleanup_name_hints :: proc(t: ^testing.T) {
    source :: `(package main)
(defn- release [items: []int] (set! items[0] 0))
(defn main []
  (let [items (make []int 2) :defer]
    (release items)
    (println items[0])))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.count(result.output, "defer delete(items)"), 1)

    rows, err, inspected := kvist.lifetimes_locals_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, inspected, err.message) { return }
    testing.expect(t, strings.contains(rows, "\tdefer\titems"))
    testing.expect(t, !strings.contains(rows, "\tdelete\t"))

    // Keeping :defer after an actual deletion would free the buffer twice.
    destructive, _ := strings.replace_all(source, "(set! items[0] 0)", "(delete items)")
    defer delete(destructive)
    output, failure, accepted := kvist.compile_source(destructive)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, !accepted && strings.contains(failure.message, "ownership is transferred before scope exit"), failure.message)
}

@(test)
local_lifetimes_trace_loop_carried_owners_and_final_release :: proc(t: ^testing.T) {
    source :: `(package screen)
(defn pending [steps: []int] -> int
  (let [current (make [dynamic]int 1)]
    (for [step steps]
      (let [next (make [dynamic]int step)]
        (delete current)
        (set! current next)))
    (len current)))`
    rows, issue, ok := kvist.lifetimes_locals_source("pending.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\t3\t9\tpending\tcurrent\t3\t9\tdiagnostic\tKVO002 unreleased local\n",
        "\tcleanup-needed\tAlways on Return (Synthetic) (from 3:17 or 5:18 via 7:23)\n",
        "\tdelete\tcurrent (from 3:17 or 5:18 via 7:23) [[step steps] at 4:10 iteration]\n",
        "\t7\t23\tpending\tnext\t5\t13\ttransfer\tStore to current at 7:15 [[step steps] at 4:10 iteration]\n",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect(t, !strings.contains(rows, "KVO004"), rows)

    fixed, _ := strings.replace_all(source, "(len current)", "(delete current) 0")
    defer delete(fixed)
    released, err, valid := kvist.lifetimes_locals_source("pending.kvist", fixed)
    defer delete(released)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(released, "\t8\t13\tpending\tcurrent\t3\t9\tdelete\tcurrent (from 3:17 or 5:18 via 7:23)\n"), released)
    testing.expect(t, !strings.contains(released, "KVO") && !strings.contains(released, "cleanup-needed"), released)
}

@(test)
local_lifetimes_stop_at_replacement_and_skip_dead_paths :: proc(t: ^testing.T) {
    source :: `(package screen)
(defn straight []
  (let [buf (make [dynamic]int 2)]
    (set! buf (make [dynamic]int 3))
    (delete buf)))
(defn joined [flag: bool]
  (let [buf (make [dynamic]int 1)]
    (delete buf)
    (if flag
      (set! buf (make [dynamic]int 2))
      (set! buf (make [dynamic]int 3)))
    (delete buf)))
(defn partial [flag: bool]
  (let [buf (make [dynamic]int 4)]
    (when flag (delete buf))
    (set! buf (make [dynamic]int 5))
    (delete buf)))`
    rows, issue, ok := kvist.lifetimes_locals_source("writes.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{
        "\t4\t11\tstraight\tbuf\t3\t9\tdiagnostic\tKVO004 definite overwrite (from 3:13)\n",
        "\t5\t13\tstraight\tbuf\t3\t9\tdelete\tbuf (from 4:15)\n",
        "\t12\t13\tjoined\tbuf\t7\t9\tdelete\tbuf (from 10:17 or 11:17)\n",
        "\t16\t11\tpartial\tbuf\t14\t9\tdiagnostic\tKVO004 possible overwrite (from 14:13)\n",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect_value(t, strings.count(rows, "KVO004"), 2)
}

@(test)
local_lifetimes_show_untracked_store_and_consuming_call_destinations :: proc(t: ^testing.T) {
    source :: `(package screen)
(defstruct Conn [items: [dynamic]int])
(defn replace [conn: ^Conn]
  (let [buf (make [dynamic]int 2)]
    (set! conn^.items buf)))
(defn consume [x: [dynamic]int] (delete x))
(defn send []
  (let [buf (make [dynamic]int 2)]
    (consume buf)))`
    rows, issue, ok := kvist.lifetimes_locals_source("moves.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(rows, "\ttransfer\tStore to conn^.items at 5:11\n"), rows)
    testing.expect(t, strings.contains(rows, "\ttransfer\tTransfer to consume at 9:6\n"), rows)
}

@(test)
local_lifetimes_distinguish_row_copies_from_container_cleanup :: proc(t: ^testing.T) {
    source :: `(package screen)
(import arr "kvist:arr")
(defstruct Cell [data: [dynamic]int])
(defstruct Entry [cell: Cell])
(defstruct Row [owned-items: [dynamic]Entry view: []int])
(defn finish [other: int rows: [dynamic]Row]
  (for [row rows] (delete row.owned-items))
  (delete rows))
(defn example []
  (let [src (make [dynamic]Row 2) dest (make [dynamic]Row)]
    (for [r src] (arr.push! dest r))
    (delete src)
    (defer (finish :rows dest :other 1))))
(defn buffers []
  (let [a (make [dynamic][dynamic]int 1) :defer]
    (for [part a] (delete part))))`
    rows, err, ok := kvist.lifetimes_locals_source("test.kvist", source)
    defer kvist.compile_error_delete(&err)
    defer delete(rows)
    if !testing.expect(t, ok, err.message) { return }
    for expected in ([]string{
        "\t11\t18\texample\tsrc\t10\t9\telement-storage\tdest[].owned-items shares storage with src[].owned-items [[r src]",
        "\t12\t13\texample\tsrc\t10\t9\telement-storage\tdelete of src does not release src[].owned-items\n",
        "deferred finish deletes dest[].owned-items before dest",
        "deferred delete of dest[].owned-items does not release dest[].owned-items[].cell.data",
        "deferred delete of a does not release a[]",
        "delete a[] for this row",
    }) { testing.expect(t, strings.contains(rows, expected), rows) }
    testing.expect(t, !strings.contains(rows, "[].view"), rows)
}

@(test)
local_lifetimes_do_not_infer_element_cleanup_through_conditional_code :: proc(t: ^testing.T) {
    source :: `(package screen)
(import arr "kvist:arr")
(defstruct Node [children: [dynamic]Node])
(defn partial [rows: [dynamic]Node flag: bool]
  (for [row rows] (when flag (delete row.children)))
  (delete rows))
(defn use [flag: bool]
  (let [src (make [dynamic]Node 1) dst (make [dynamic]Node)]
    (for [r src]
      (let [r (Node)] (arr.push! dst r)))
    (partial src flag)
    (delete dst)
    (return)
    (delete src)))`
    rows, err, ok := kvist.lifetimes_locals_source("test.kvist", source)
    defer kvist.compile_error_delete(&err)
    defer delete(rows)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(rows, "delete of dst does not release dst[].children"), rows)
    testing.expect(t, !strings.contains(rows, "src[].children"), rows)
}

@(test)
local_lifetimes_explain_nested_storage_from_visible_builders :: proc(t: ^testing.T) {
    source :: `(package main)
(import arr "kvist:arr")
(defenum Kind [Empty Vector Set])
(defstruct Value [kind: Kind entries: [dynamic]Value])
(defstruct Item [payload: Value])
(defstruct Row [row-items: [dynamic]Item])
(defn shallow [row: Row] -> Row
  (let [items (arr.into [dynamic]Item (slice row.row-items 0))]
    (Row :row-items items)))
(defn rebuild [row: Row] -> Row
  (let [items (make [dynamic]Item 0 (count row.row-items))]
    (for [item row.row-items]
      (arr.push! items (Item :payload (copy-value item.payload))))
    (Row :row-items items)))
(defn make-vector [xs: [dynamic]Value] -> Value (Value :kind .Vector :entries xs))
(defn copy-value [v: Value] -> Value
  (case v.kind
    .Vector (let [items (make [dynamic]Value 0 (count v.entries))]
              (for [item v.entries] (arr.push! items (copy-value item)))
              (make-vector items))
    .Set v
    v))
(defn both [row: Row input: Value] -> [dynamic]Row
  (let [out (make [dynamic]Row) owned (copy-value input)]
    (discard owned)
    (arr.push! out (shallow row))
    (arr.push! out (rebuild row))
    out))`
    rows, issue, ok := kvist.lifetimes_locals_source("builders.kvist", source)
    defer kvist.compile_error_delete(&issue)
    defer delete(rows)
    if !testing.expect(t, ok, issue.message) { return }
    for detail in ([]string{
        "out[].row-items rebuilt by shallow from row.row-items",
        "out[].row-items[].payload.entries shares storage with row.row-items[].payload.entries",
        "out[].row-items rebuilt by rebuild from row.row-items",
        "out[].row-items[].payload.entries rebuilt by copy-value from row.row-items[].payload.entries in .Vector arm, fallback returns input",
        "owned.entries rebuilt by copy-value from input.entries in .Vector arm, fallback returns input",
    }) { testing.expect(t, strings.contains(rows, detail), rows) }
    testing.expect_value(t, strings.count(rows, "\telement-storage\tout[]"), 4)

    // Keep the helper's signature and every caller intact in an editor overlay.
    edited, _ := strings.replace_all(source, `(case v.kind
    .Vector (let [items (make [dynamic]Value 0 (count v.entries))]
              (for [item v.entries] (arr.push! items (copy-value item)))
              (make-vector items))
    .Set v
    v)`, "v", context.temp_allocator)
    updated, problem, valid := kvist.lifetimes_locals_source("builders.kvist", edited)
    defer kvist.compile_error_delete(&problem)
    defer delete(updated)
    if !testing.expect(t, valid, problem.message) { return }
    testing.expect(t, !strings.contains(updated, "rebuilt by copy-value"), updated)
    testing.expect(t, strings.contains(updated, "owned.entries shares storage with input.entries via copy-value"), updated)
    testing.expect(t, strings.contains(updated, "out[].row-items[].payload.entries shares storage with row.row-items[].payload.entries via copy-value"), updated)
}

@(test)
local_lifetimes_require_the_actual_returned_array_and_visible_callback :: proc(t: ^testing.T) {
    source :: `(package main)
(import arr "kvist:arr")
(defstruct Item [values: [dynamic]int])
(defstruct Row [items: [dynamic]Item])
(defn clone-row [r: Row] -> Row
  (let [items (arr.into [dynamic]Item (slice r.items 0))]
    (Row :items items)))
(defn ignore-copy [r: Row] -> Row
  (let [items (make [dynamic]Item)]
    (for [x r.items] (arr.push! items x))
    (Row :items r.items)))
(defn call [r: Row clone-row: (fn [r: Row] -> Row)] -> [dynamic]Row
  (let [out (make [dynamic]Row) indirect (clone-row r)]
    (arr.push! out (clone-row r))
    (arr.push! out (ignore-copy r))
    (arr.push! out indirect)
    out))`
    rows, issue, ok := kvist.lifetimes_locals_source("builders.kvist", source)
    defer kvist.compile_error_delete(&issue)
    defer delete(rows)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, !strings.contains(rows, "rebuilt by"), rows)
    testing.expect(t, !strings.contains(rows, "shares storage with"), rows)
}
