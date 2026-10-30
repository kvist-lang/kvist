package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

aggregate_handoff_proc_body :: proc(output, name: string) -> string {
    start := strings.index(output, fmt.tprintf("%s :: proc(", name))
    if start < 0 { return "" }
    end := strings.index(output[start:], "\n}")
    if end < 0 { return "" }
    return output[start:start+end]
}

@(test)
explicit_tuple_return_moves_live_aggregate_fields_after_pointer_use :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Stream [items: [dynamic]int, ready: bool])
(defn load! [stream: ^Stream, valid: bool] -> bool
  (set! stream^.ready valid) valid)
(defn prepare [valid: bool] -> [result: Stream, ok: bool]
  (let [stream (Stream :items ([dynamic]int [7]))
        loaded (load! (addr stream) valid)]
    (if loaded
      (return stream true)
      (do (delete stream.items) (return (Stream) false)))))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    body := aggregate_handoff_proc_body(output, "prepare")
    testing.expect_value(t, strings.contains(body, "return stream, true"), true)
    // Only the explicit cleanup on the failure branch may delete this field.
    testing.expect_value(t, strings.count(body, "delete(stream.items)"), 1)
}

@(test)
forwarded_multi_result_return_materializes_each_slot_before_cleanup :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Scratch [items: [dynamic]int])
(defn pair [source: Scratch] -> [result: Scratch, ok: bool]
  (discard source)
  (return (Scratch :items ([dynamic]int [7])) true))
(defn forward [] -> [result: Scratch, ok: bool]
  (let [[scratch initial-ok] (pair (Scratch))]
    (when (not initial-ok) (return scratch false))
    (return (pair scratch))))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    body := aggregate_handoff_proc_body(output, "forward")
    call := strings.last_index(body, " := pair(")
    cleanup := strings.index(body, "delete(scratch.items)")
    return_stmt := strings.last_index(body, "return ")
    testing.expect(t, call >= 0 && cleanup > call && return_stmt > cleanup, body)
    if call >= 0 && return_stmt >= 0 {
        testing.expect_value(t, strings.contains(body[:call], ", kvist_thread_"), true)
        testing.expect_value(t, strings.contains(body[return_stmt:], ", kvist_thread_"), true)
    }
}

@(test)
native_aggregate_result_helper_transfers_projected_fields :: proc(t: ^testing.T) {
    source := `(package app)
(defstruct Projection [values: [dynamic]int])
(defstruct Envelope [projection: Projection, marker: Data])
(defn make-projection [] -> Projection
  (Projection :values (make [dynamic]int 1)))
(defn forward [projection: Projection] -> Projection
  (let [out projection] out))
(defn use [] -> Envelope
  (let [projection (make-projection)]
    (Envelope :projection (forward projection) :marker {:ready true})))
(defn use-named [] -> Envelope
  (let [projection (make-projection)]
    (Envelope :projection (forward :projection projection) :marker {:ready true})))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    for name in ([]string{"use", "use_named"}) {
        body := aggregate_handoff_proc_body(result.output, name)
        testing.expect(t, len(body) > 0)
        testing.expect_value(t, strings.contains(body, "delete(projection.values)"), false)
    }
}

@(test)
native_aggregate_cleanup_wrappers_discharge_only_cleaned_fields :: proc(t: ^testing.T) {
    source := `(package app)
(defstruct Projection [values: [dynamic]int, remaining: [dynamic]int])
(defn make-projection [] -> Projection
  (Projection :values (make [dynamic]int 1) :remaining (make [dynamic]int 1)))
(defn dispose-values [projection: Projection] (delete projection.values))
(defn finish [projection: Projection] (dispose-values :projection projection))
(defn cycle-a [projection: Projection] (cycle-b projection))
(defn cycle-b [projection: Projection] (cycle-a projection))
(defn use []
  (let [projection (make-projection)] (finish projection)))
(defn cyclic []
  (let [projection (make-projection)] (cycle-a projection)))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    body := aggregate_handoff_proc_body(result.output, "use")
    testing.expect(t, len(body) > 0)
    testing.expect_value(t, strings.contains(body, "delete(projection.values)"), false)
    testing.expect_value(t, strings.contains(body, "delete(projection.remaining)"), true)
    cyclic := aggregate_handoff_proc_body(result.output, "cyclic")
    testing.expect(t, len(cyclic) > 0)
    testing.expect_value(t, strings.contains(cyclic, "delete(projection.values)"), true)
    testing.expect_value(t, strings.contains(cyclic, "delete(projection.remaining)"), true)
}

@(test)
native_aggregate_conditional_cleanup_warning_survives_wrapper :: proc(t: ^testing.T) {
    source := `(package app)
(defstruct Projection [values: [dynamic]int, remaining: [dynamic]int])
(defn make-projection [] -> Projection
  (Projection :values (make [dynamic]int 1) :remaining (make [dynamic]int 1)))
(defn dispose-values [projection: Projection, clean?: bool]
  (when clean? (delete projection.values)))
(defn finish [projection: Projection, clean?: bool]
  (dispose-values projection clean?))
(defn use [clean?: bool]
  (let [projection (make-projection)] (finish projection clean?)))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    warned := false
    for warning in result.warnings {
        if strings.contains(warning.message, "explicit cleanup of aggregate field `projection.values` is path-dependent") {
            warned = true
        }
    }
    testing.expect_value(t, warned, true)
}

@(test)
aggregate_fields_read_sources_before_ownership_enters_constructor :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Batch [items: [dynamic]int, count: int])
(defn make-batch [] -> Batch
  (let [items ([dynamic]int [1 2 3])]
    (Batch :items items :count (count items))))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
}

@(test)
aggregate_constructor_preserves_nested_consumption_diagnostics :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Batch [items: [dynamic]int, count: int])
(defn consume [items: [dynamic]int] -> int (delete items) 0)
(defn invalid [] -> Batch
  (let [items ([dynamic]int [1 2 3])]
    (Batch :items items :count (consume items))))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    found := false
    for warning in result.warnings {
        if strings.contains(warning.message, "after ownership transfer") { found = true }
    }
    testing.expect_value(t, found, true)
}

@(test)
nested_partial_results_only_clean_owned_leaves :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Result [error: string, rows: [dynamic]int])
(defstruct Page [result: Result])
(defn result-error [error: string] -> Result
  (Result :error error :rows ([dynamic]int [7])))
(defn page-error [error: string] -> Page (Page :result (result-error error)))
(defn use []
  (let [page (page-error "literal")] (println page.result.rows[0])))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    body := aggregate_handoff_proc_body(output, "use")
    testing.expect_value(t, strings.contains(body, "delete(page.result.rows)"), true)
    testing.expect_value(t, strings.contains(body, "delete(page.result.error)"), false)
    detail, detail_err, detail_ok := kvist.symbols_source(source)
    testing.expect_value(t, detail_ok, true)
    if !detail_ok { defer delete(detail_err.message); return }
    defer delete(detail)
    testing.expect_value(t, strings.contains(detail, "result-leaf-owned=result.rows"), true)
    testing.expect_value(t, strings.contains(detail, "result-leaf-owned=result.error"), false)
}

@(test)
conditional_factory_infers_consumption_only_with_a_stable_owning_discriminator :: proc(t: ^testing.T) {
    source := `(package tests)
(defstruct Stream [items: [dynamic]int, owns?: bool, ready: bool])
(defn dispose [stream: Stream] (when stream.owns? (delete stream.items)))
(defn load! [stream: ^Stream] -> bool (set! stream^.ready true) true)
(defn disarm! [stream: ^Stream] -> bool (set! stream^.owns? false) true)
(defn factory [items: [dynamic]int, valid: bool] -> [stream: Stream, ok: bool]
  (let [out (Stream :items items :owns? true) _ (load! (addr out))]
    (if valid (return out true) (do (dispose out) (return (Stream) false)))))
(defn borrowed-factory [items: [dynamic]int, valid: bool] -> [stream: Stream, ok: bool]
  (let [out (Stream :items items :owns? false)]
    (if valid (return out true) (do (dispose out) (return (Stream) false)))))
(defn changed-factory [items: [dynamic]int, valid: bool] -> [stream: Stream, ok: bool]
  (let [out (Stream :items items :owns? true) _ (disarm! (addr out))]
    (if valid (return out true) (do (dispose out) (return (Stream) false)))))
(defn changed-dispose [stream: Stream]
  (set! stream.owns? false) (when stream.owns? (delete stream.items)))
(defn changed-cleanup-factory [items: [dynamic]int, valid: bool] -> [stream: Stream, ok: bool]
  (let [out (Stream :items items :owns? true)]
    (if valid (return out true) (do (changed-dispose out) (return (Stream) false)))))
(defn replaced-input-factory [items: [dynamic]int, other: [dynamic]int, valid: bool] -> [stream: Stream, ok: bool]
  (set! items other)
  (let [out (Stream :items items :owns? true)]
    (if valid (return out true) (do (dispose out) (return (Stream) false)))))`
    output, err, ok := kvist.symbols_source(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    for name in ([]string{"factory", "borrowed-factory", "changed-factory", "changed-cleanup-factory", "replaced-input-factory"}) {
        start := strings.index(output, fmt.tprintf("proc\t%s\t", name))
        testing.expect(t, start >= 0, output)
        if start < 0 { continue }
        line := output[start:]
        if end := strings.index(line, "\n"); end >= 0 { line = line[:end] }
        testing.expect(t, strings.contains(line, "consumes=0") == (name == "factory"), line)
    }
}

@(test)
returned_native_adoption_disarms_scheduled_source_cleanup :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Box [items: []int])
(defstruct Page [box: Box])
(defn adopt [items: []int] -> Box (Box :items items))
(defn finish [items: [dynamic]int] -> Page
  (let [marker 0] (Page :box (adopt (slice items 0)))))
(defn dispose [items: [dynamic]int] (delete items))
(defn add! [items: ^[dynamic]int] (append items 7))
(defn stream [] -> [index: int, ok: bool, error: string] (return 0 true ""))
(defn prepare [valid: bool] -> Page
  (let [items (make [dynamic]int) [index ok error] (stream)]
    (when (not ok) (return (Page)))
    (while (< index 1)
      (when (not valid) (dispose items) (return (Page)))
      (add! (addr items))
      (inc! index))
    (finish items)))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    body := aggregate_handoff_proc_body(output, "prepare")
    call := strings.index(body, " = finish(items)")
    moved := strings.last_index(body, " = false")
    returned := strings.last_index(body, "return ")
    testing.expect(t, call >= 0 && moved > call && returned > moved, body)
}
