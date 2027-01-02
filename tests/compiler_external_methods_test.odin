package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
external_methods_preserve_selected_view_lifetimes :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS || !kvist.STATIC_PROTOCOLS { return }
    source := `(package main)
(import "kvist:protocols" :refer [extend-type])
(defstruct Pool [n: int])
(def Handle (distinct rawptr))
(defstruct Ticket [handle: Handle])
(defn open-view [p: ^Pool] -> Ticket :lifetime [:view p] (zero Ticket))
(defn close [p: ^Pool] :lifetime [:end p] (set! p^.n 0))
(defprotocol Reader (read-view [t: $Self] -> Ticket))
(defn advance [t: Ticket] -> Ticket :lifetime [:view t] t)
(extend-type Ticket Reader (read-view advance))
(defn relay [item: (Reader $T)] -> Ticket (read-view item))
(defn check []
  (let [pool (Pool) t (open-view (addr pool)) a (advance t) b (read-view t) c (relay t)]
    (println a b c)
    (close (addr pool))
    (println a b c)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(result.output, "a := advance(t)"), result.output)
    testing.expect(t, strings.contains(result.output, "b := advance(t)"), result.output)
    testing.expect(t, strings.contains(result.output, "c := relay__kvist_mapping_"), result.output)
    testing.expect(t, strings.contains(result.output, "return advance(item)"), result.output)
    // All aliases are live at the first print and expire at the same close.
    if testing.expect_value(t, len(result.warnings), 3) {
        start := strings.last_index(source, "(println a b c)") + len("(println ")
        names := [?]string{"a", "b", "c"}
        for warning, i in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Definite)
            testing.expect_value(t, warning.span.start, start + 2*i)
            testing.expect_value(t, source[warning.span.start:warning.span.end], names[i])
        }
    }
    rows, err, inspected := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(rows)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, inspected, err.message) { return }
    for call in ([]struct{site, dispatch: string}{
        {"13\t50\tadvance", "direct"},
        {"13\t64\tread-view", "selected"},
    }) {
        target :: "advance\tmain.kvist\t9\t7\tadvance"
        original := fmt.tprintf("\t%s\t%s\t%s\t\n", call.site, call.dispatch, target)
        view := fmt.tprintf("\t%s\tview\t%s\tresult borrows argument 1 (t)\n", call.site, target)
        testing.expect(t, strings.contains(rows, original), rows)
        testing.expectf(t, strings.count(rows, view) == 1, "expected one %s in %s", view, rows)
    }
    // A constrained helper forwards the selected method's view without
    // declaring a new contract. Its implementation row remains separate.
    testing.expect(t, strings.contains(rows, "\t13\t80\trelay\timplementation\tadvance\t"), rows)
    testing.expect(t, strings.contains(rows, "\t13\t80\trelay\tview\trelay\tmain.kvist\t11\t7\trelay__kvist_mapping_"), rows)
    testing.expect_value(t, strings.count(rows, "\tresult may borrow argument 1 (t)\n"), 1)
}
