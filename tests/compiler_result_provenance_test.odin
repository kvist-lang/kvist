package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
deep_branch_reuses_known_ownership_without_treating_a_borrow_as_owned :: proc(t: ^testing.T) {
    source := `(package app)
(import strings "core:strings")
(defn copy-text [s: string] -> string (strings.clone s))
(defn maybe-copy [s: string, borrow?: bool] -> string
  (when borrow? (return s))
  (strings.clone s))
(defn render [s: string, i: int] -> string
  (case i
    1 (copy-text s)
    2 (copy-text s)
    3 (copy-text s)
    4 (copy-text s)
    5 (copy-text s)
    6 (copy-text s)
    7 (copy-text s)
    8 (copy-text s)
    9 (copy-text s)
    (let [out (copy-text s)] out)))
(defn use [s: string, i: int] -> int
  (let [text (render s i)
        mixed (maybe-copy s true)]
    (+ (count text) (count mixed))))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect(t, ok, err.message)
    if !ok { defer delete(err.message); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    body := aggregate_handoff_proc_body(result.output, "use")
    testing.expect(t, strings.contains(body, "(&text, &kvist_owner_"), body)
    testing.expect(t, !strings.contains(body, "&mixed") && !strings.contains(body, "delete(mixed)"), body)
    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect(t, strings.contains(result.warnings[0].message, "result from maybe-copy differs"), result.warnings[0].message)
    }
}

@(test)
pointer_field_replacement_requires_an_adjacent_fresh_write_on_every_deletion :: proc(t: ^testing.T) {
    source := `(package app)
(import strings "core:strings")
(defstruct State [id: string])
(defn clone-text [s: string] -> string (strings.clone s))
(defn initial [] -> State (State :id (clone-text "old")))
(defn change! [state: ^State, text: string, keep?: bool]
  (when keep? (return))
  (delete state^.id)
  (set! state^.id (clone-text text)))
(defn forward! [state: ^State, text: string, keep?: bool]
  (change! state text keep?))
(defn borrowed! [state: ^State, text: string, keep?: bool]
  (when keep? (return))
  (delete state^.id)
  (set! state^.id text))
(defn interrupted! [state: ^State, text: string, stop?: bool]
  (delete state^.id)
  (when stop? (return))
  (set! state^.id (clone-text text)))
(defn partial! [state: ^State, text: string, keep?: bool]
  (if keep?
    (delete state^.id)
    (do (delete state^.id) (set! state^.id (clone-text text)))))
(defn aliased! [state: ^State, text: string]
  (let [alias state]
    (delete state^.id)
    (set! state^.id (clone-text text))
    (delete alias^.id)
    (set! alias^.id "borrowed")))
(defn reassigned! [state: ^State, text: string, change?: bool]
  (delete state^.id)
  (set! state^.id (clone-text text))
  (when change? (set! state^.id "borrowed")))
(defn good [text: string, keep?: bool] -> int
  (let [state (initial)]
    (forward! (addr state) text keep?)
    (count state.id)))
(defn unsafe [text: string, keep?: bool]
  (let [borrowed (initial)
        interrupted (initial)
        partial (initial)
        aliased (initial)
        reassigned (initial)]
    (aliased! (addr aliased) text)
    (reassigned! (addr reassigned) text keep?)
    (borrowed! (addr borrowed) text keep?)
    (interrupted! (addr interrupted) text keep?)
    (partial! (addr partial) text keep?)))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect(t, ok, err.message)
    if !ok { defer delete(err.message); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    good := aggregate_handoff_proc_body(result.output, "good")
    testing.expect(t, strings.contains(good, "defer delete(state.id)"), good)
    unsafe := aggregate_handoff_proc_body(result.output, "unsafe")
    testing.expect(t, !strings.contains(unsafe, "delete("), unsafe)
    for warning in result.warnings {
        testing.expect(t, !strings.contains(warning.message, "state.id"), warning.message)
    }
}

@(test)
destructured_clone_needs_one_unchanged_destination_in_the_returned_record :: proc(t: ^testing.T) {
    source := `(package app)
(import text "core:strings")
(defstruct Entry [label: string, other: string])
(defn fresh [s: string] -> Entry
  (let [[copy err] (text.clone s)]
    (assert (= err nil))
    (Entry :label copy)))
(defn reused [s: string] -> Entry
  (let [[copy err] (text.clone s)]
    (assert (= err nil))
    (Entry :label copy :other copy)))
(defn rewritten [s: string] -> Entry
  (let [[copy err] (text.clone s)]
    (assert (= err nil))
    (delete copy)
    (set! copy s)
    (Entry :label copy)))
(defn use [s: string] -> int
  (let [direct (fresh s)
        shared (reused s)
        borrowed (rewritten s)]
    (+ (count direct.label) (count shared.label) (count borrowed.label))))`
    output, err, ok := kvist.compile_source(source)
    testing.expect(t, ok, err.message)
    if !ok { defer delete(err.message); return }
    defer delete(output)
    body := aggregate_handoff_proc_body(output, "use")
    testing.expect(t, strings.contains(body, "delete(direct.label)"), body)
    testing.expect(t, !strings.contains(body, "delete(shared.") && !strings.contains(body, "delete(borrowed."), body)
}

@(test)
percent_decoding_tracks_only_the_default_allocator_and_first_result :: proc(t: ^testing.T) {
    source := `(package app)
(import url "core:net")
(import strings "core:strings")
(defn decoded [s: string] -> string
  (let [[text ok] (url.percent-decode s)]
    (when ok (return text))
    (delete text)
    (strings.clone s)))
(defn mixed [s: string] -> string
  (let [[text ok] (url.percent-decode s)]
    (when ok (return text))
    s))
(defn temporary [s: string] -> string
  (let [[text ok] (url.percent_decode s context.temp_allocator)] text))
(defn inspect [s: string] -> int
  (let [a (decoded s) b (mixed s) c (temporary s)]
    (+ (len a) (len b) (len c))))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    body := aggregate_handoff_proc_body(result.output, "inspect")
    testing.expect(t, strings.contains(body, "(&a, &kvist_owner_"), body)
    for bad in ([]string{"(&b,", "(&c,", "delete(b)", "delete(c)"}) {
        testing.expect(t, !strings.contains(body, bad), body)
    }
    testing.expect(t, !strings.contains(result.output, "delete(ok)"))
}

@(test)
optional_text_cleanup_distinguishes_zero_from_borrowed_storage :: proc(t: ^testing.T) {
    source := `(package sample)
(import strings "core:strings")
(import set "kvist:set")
(defn copy [s: string, yes: bool] -> [v: string, ok: bool]
  (when (not yes) (return "" false))
  (return (strings.clone s) true))
(defn mixed [s: string, yes: bool] -> [v: string, ok: bool]
  (when (not yes) (return (slice s 0 0) false))
  (return (strings.clone s) true))
(defn constant [s: string, yes: bool] -> [v: string, ok: bool]
  (when (not yes) (return "static" false))
  (return (strings.clone s) true))
(defn inspect [s: string, yes: bool]
  (let [[safe ok] (copy s yes)
        [borrowed _] (mixed s yes)
        [literal _] (constant s yes)]
    (println safe borrowed literal)))
(defn save [s: string, seen: (ptr (map string (struct [])))]
  (let [[key present] (copy s true)]
    (when present (set.add! seen key))))
(defn index-by-length [s: string, xs: []int]
  (let [[key present] (copy s true)]
    (when present (set! (get xs (count key)) 7))))
(defn lookup [s: string, seen: (map string (struct []))] -> bool
  (let [[key present] (copy s true)]
    (and present (set.contains? seen key))))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    inspect := aggregate_handoff_proc_body(result.output, "inspect")
    testing.expect(t, strings.contains(inspect, "defer delete(safe)"), inspect)
    testing.expect(t, !strings.contains(inspect, "delete(borrowed)") && !strings.contains(inspect, "delete(literal)"), inspect)
    save := aggregate_handoff_proc_body(result.output, "save")
    index := aggregate_handoff_proc_body(result.output, "index_by_length")
    testing.expect(t, strings.contains(index, "defer delete(key)"), index)
    lookup := aggregate_handoff_proc_body(result.output, "lookup")
    testing.expect(t, !strings.contains(save, "delete(key)"), save)
    testing.expect(t, strings.contains(lookup, "defer delete(key)"), lookup)
    testing.expect_value(t, len(result.warnings), 3)
    for warning in result.warnings {
        testing.expect(t, strings.contains(warning.message, "mixed differs") ||
            strings.contains(warning.message, "constant differs") ||
            strings.contains(warning.message, "stored in an aggregate"), warning.message)
    }
}

@(test)
fresh_native_fields_preserve_cleanup_and_invalidate_old_views :: proc(t: ^testing.T) {
    source := `(package app)
(defstruct Column [items: [dynamic]int])
(defn new-column [] -> Column (Column :items (make [dynamic]int 1)))
(defn reset! [column: ^Column]
  (delete column^.items)
  (set! column^.items (make [dynamic]int 0 2)))
(defn maybe! [column: ^Column skip: bool]
  (when skip (return))
  (delete column^.items)
  (set! column^.items (make [dynamic]int 1)))
(defn forward! [column: ^Column] (reset! column))
(defn release [column: Column] (delete column.items))
(defn automatic []
  (let [col (new-column)]
    (forward! (addr col))
    (println (count col.items))))
(defn explicit []
  (let [col (new-column)]
    (reset! :column (addr col))
    (release col)))
(defn stale []
  (let [col (new-column) view col.items[:]]
    (reset! (addr col))
    (println (count view))))
(defn maybe-stale [skip: bool]
  (let [col (new-column) saved col.items[:]]
    (maybe! (addr col) skip)
    (println (count saved))))
(defstruct Counts [by-id: map[int]int])
(defn initial [] -> Counts (Counts (make (map int int))))
(defn clear! [c: ^Counts]
  (delete c^.by-id)
  (set! c^.by-id (make (map int int))))
(defn table []
  (let [c (initial)]
    (clear! (addr c))
    (println (count c.by-id))))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    for name in ([]string{"automatic", "stale", "maybe_stale"}) {
        body := aggregate_handoff_proc_body(result.output, name)
        testing.expect(t, strings.count(body, "defer delete(col.items)") == 1, body)
    }
    explicit := aggregate_handoff_proc_body(result.output, "explicit")
    testing.expect(t, !strings.contains(explicit, "delete(") && strings.contains(explicit, "release(col)"), explicit)
    testing.expect(t, strings.contains(result.output, "defer delete(c.by_id)"), result.output)
    if testing.expect_value(t, len(result.warnings), 2) {
        for w, i in result.warnings {
            testing.expect_value(t, w.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[w.span.start:w.span.end], "view" if i == 0 else "saved")
            testing.expect_value(t, w.confidence, kvist.Compile_Warning_Confidence.Definite if i == 0 else kvist.Compile_Warning_Confidence.Conservative)
        }
    }
}

@(test)
unproven_native_replacement_keeps_the_consumed_field_diagnostic :: proc(t: ^testing.T) {
    source :: `(package app)
(defstruct Column [items: [dynamic]int])
(defn new-column [] -> Column (Column :items (make [dynamic]int 1)))
(defn consume! [col: ^Column] (delete col^.items))
(defn partial! [col: ^Column skip: bool]
  (delete col^.items)
  (when skip (return))
  (set! col^.items (make [dynamic]int 2)))
(defn reset! [col: ^Column]
  (delete col^.items)
  (set! col^.items (make [dynamic]int 2)))
(defn unsafe [skip: bool]
  (let [a (new-column) b (new-column) c (new-column) alias c]
    (consume! (addr a))
    (partial! (addr b) skip)
    (reset! (addr alias))
    (println a.items b.items c.items)))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    body := aggregate_handoff_proc_body(result.output, "unsafe")
    testing.expect(t, !strings.contains(body, "delete("), body)
    for field in ([]string{"a.items", "b.items", "c.items"}) {
        reported := false
        for w in result.warnings {
            if w.code == .Ownership_Use_After_Transfer && strings.contains(w.message, field) { reported = true }
        }
        testing.expect(t, reported, field)
    }
}

@(test)
returned_text_field_transfers_its_owner_at_the_record_return :: proc(t: ^testing.T) {
    source :: `(package app)
(import text "core:strings")
(defstruct Card [label: string])
(defn duplicate [s: string] -> string (text.clone s))
(defn implicit [s: string] -> Card
  (let [name (duplicate s) card (Card name)] card))
(defn explicit [s: string] -> Card
  (let [name (duplicate s) card (Card :label name)] (return card)))
(defn use [s: string] -> int
  (let [left (implicit s) right (explicit s)] (+ (len left.label) (len right.label))))
(defn delayed [s: string] -> Card
  (let [scheduled (duplicate s) card (Card scheduled)] (defer (delete scheduled)) card))
(defn excerpt [s: string] -> Card
  (let [original (duplicate s) card (Card (text.trim_space original))] card))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    body := aggregate_handoff_proc_body(result.output, "use")
    for field in ([]string{"delete(left.label)", "delete(right.label)"}) {
        testing.expect_value(t, strings.count(body, field), 1)
    }
    testing.expect(t, !strings.contains(result.output, "delete(name)"))
    testing.expect_value(t, len(result.warnings), 2)
    for owner in ([]string{"scheduled", "original"}) {
        reported := false
        for warning in result.warnings {
            if warning.code == .Ownership_Borrowed_Escape && strings.contains(warning.message, owner) {
                reported = true
            }
        }
        testing.expect(t, reported, owner)
    }
}
