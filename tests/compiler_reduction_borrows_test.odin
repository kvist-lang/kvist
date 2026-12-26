package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
borrowed_reduction_respects_deferred_field_cleanup :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import strings "core:strings")
(defstruct Log [events: []byte, metadata: []byte])
(defstruct Scan [text: string, done: bool])
(defn read [scan: ^Scan] -> [item: string, ok: bool]
  (when scan.done (return "" false))
  (set! scan.done true)
  (return scan.text true))
(defiter entries [log: Log] -> Scan :yield string
  :next read
  (Scan (string log.events) false))
(coll.reducible-from entries)
(defn discard! [value: Log] (delete value.events))
(defn discard-meta! [value: Log] (delete value.metadata))
(defn first-line [source: $C] -> string
  (reduce (fn [acc: string, line: string] -> string
            (if (> (count line) 0) (reduced line) acc))
    "" source))
(defn copy-text [line: string] -> string
  (strings.concatenate ([]string [line ""])))
(defn demo [input: Log] -> string
  (let [log input`
    check :: proc(t: ^testing.T, declarations, body: string, escapes: bool) {
        source := strings.concatenate({declarations, body})
        defer delete(source)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok, "%s - %s", body, err.message)
        if !ok { return }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        count := 0
        for warning in result.warnings {
            if warning.code != .Ownership_Borrowed_Escape { continue }
            count += 1
            testing.expect(t, warning.confidence == .Conservative)
            testing.expect(t, strings.contains(warning.message, "log.events"), warning.message)
            testing.expect(t, warning.span.start >= len(declarations) && warning.span.end > warning.span.start)
        }
        testing.expectf(t, count == (1 if escapes else 0), "%s yielded %d borrow warnings", body, count)
    }
    for c in ([]struct{body: string, escapes: bool}{
        {`] (defer (discard! log)) (first-line log)))`, true},
        {` line (first-line log)] (defer (discard! log)) (return line)))`, true},
        {`] (defer (discard! log))
           (reduce (fn [prev: string, entry: string] -> string (reduced entry)) "" log)))`, true},
        {`] (defer (delete log.events)) (first-line log)))`, true},
        {`] (defer (discard-meta! log)) (first-line log)))`, false},
        {`] (defer (discard! log)) (copy-text (first-line log))))`, false},
        {`] (defer (discard! log))
           (reduce (fn [prev: string, entry: string] -> string
                     (if (> (count entry) 0) (reduced "OK") prev)) "" log)))`, false},
        {`] (defer (discard! log))
           (reduce (fn [prev: string, entry: string] -> string (let [copy (copy-text entry)] (reduced copy))) "" log)))`, false},
        {` line (first-line log)] (defer (discard! log)) (set! line "safe") line))`, false},
        {`] (first-line log)))`, false},
    }) {
        check(t, prefix, c.body, c.escapes)
    }

    // A cursor can read a receiver without yielding a view into its storage.
    direct :: `] (defer (discard! log)) (first-line log)))`
    for edit in ([]struct{from, to: string}{
        {"(return scan.text true)", `(return "constant" true)`},
        {"(string log.events)", "(string log.metadata)"},
        {"(string log.events)", `"independent"`},
    }) {
        changed, _ := strings.replace_all(prefix, edit.from, edit.to, context.temp_allocator)
        check(t, changed, direct, false)
    }
}
