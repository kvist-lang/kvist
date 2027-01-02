package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

conditional_view_fixture :: external_view_fixture + `
(defn step [t: Ticket] -> [result: Ticket ok: bool]
  (return (advance t) true))
(defn explicit-step [t: Ticket] -> [result: Ticket ok: bool]
  :lifetime [:view result t] (return (zero Ticket) false))
(defn repeated [t: Ticket flag: bool] -> [result: Ticket ok: bool]
  (when flag (return (advance t) false))
  (return (advance t) true))
(defn relay [ignored: Ticket input: Ticket] -> [item: Ticket hit: bool]
  (step input))
`

@(test)
conditional_views_track_each_possible_owner :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for expr in ([]string{
        "(if flag (step a) (step b))",
        "(if flag (repeated a flag) (if flag (step a) (repeated b flag)))",
        "(if flag (explicit-step :t a) (explicit-step b))",
        "(if flag (relay :input a :ignored other) (relay other b))",
    }) {
        for pool in ([]string{"left", "right"}) {
            source := fmt.tprintf(conditional_view_fixture + `
(defn check [flag: bool]
  (let [left (Pool) right (Pool) extra (Pool) keeper (Pool)
        a (acquire (addr left)) b (acquire (addr right)) other (acquire (addr extra))
        [picked ok] %s
        [n kept] (copy-to picked (addr keeper))]
    (release-all (addr extra))
    (println ok (inspect picked))
    (flush (addr %s))
    (println ok n (inspect kept) (inspect picked))))`, expr, pool)
            result, issue, ok := kvist.compile_source_with_map(source)
            defer kvist.compile_error_delete(&issue)
            defer delete(result.output)
            defer kvist.source_map_slice_delete(result.source_map)
            defer kvist.compile_warning_slice_delete(result.warnings)
            if !testing.expectf(t, ok, "%s after %s: %s", expr, pool, issue.message) { continue }
            if !testing.expectf(t, len(result.warnings) == 1, "%s after %s: %d warnings", expr, pool, len(result.warnings)) { continue }
            warning := result.warnings[0]
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, warning.span.start, strings.last_index(source, "picked"))
            testing.expect_value(t, source[warning.span.start:warning.span.end], "picked")
        }
    }
}

@(test)
conditional_views_keep_named_destination_separate :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    check_external_reads(t, `(let [source (Pool) left (Pool) right (Pool)
        original (acquire (addr source))
        [n copied] (if flag
                     (copy-to :destination (addr left) :input original)
                     (copy-to original (addr right)))
        before copied]
      (flush (addr source))
      (println n (inspect before))
      (release-all (addr left))
      (println n (inspect copied)))`, {"copied"})
}

@(test)
conditional_views_require_live_sources_on_every_path :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    prefix :: conditional_view_fixture + `
(defn first-view [a: Ticket b: Ticket n: int] -> [result: Ticket ok: bool]
  :lifetime [:view result a] (return a true))
(defn last-view [a: Ticket b: Ticket n: i64] -> [result: Ticket ok: bool]
  :lifetime [:view result b] (return b true))
(def split (overload first-view last-view))
(defn unknown [] -> [result: Ticket ok: bool] (return (zero Ticket) false))
(defn partial [t: Ticket choose: bool] -> [result: Ticket ok: bool]
  (if choose (return (advance t) true) (return (zero Ticket) false)))
(defn check [flag: bool choose: bool]
  (let [left (Pool) right (Pool)
        a (acquire (addr left)) b (acquire (addr right))
        [picked ok] `
    for expr in ([]string{
        "(if flag (step a) (unknown))",
        "(if flag (split a b 1) (step b))",
        "(if flag (partial a choose) (step b))",
        "(if flag (step a) (let [local (Pool)] (step (acquire (addr local)))))",
        "(if flag (step a) (do (flush (addr right)) (step b)))",
        "(if flag (do (set! a b) (step a)) (step b))",
    }) {
        source := fmt.tprintf("%s%s] (println ok (inspect picked))))", prefix, expr)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && issue.span.start == len(prefix) &&
            strings.contains(issue.message, "live input for result 1"), "%s: %s", expr, issue.message)
    }
}
