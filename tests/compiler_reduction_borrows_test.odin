package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

check_reduction_borrow :: proc(t: ^testing.T, declarations, body: string, expected: string, other := "") {
    source := strings.concatenate({declarations, body})
    defer delete(source)
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    testing.expectf(t, ok, "%s - %s", body, err.message)
    if !ok { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    count, matched, matched_other := 0, false, false
    for warning in result.warnings {
        if warning.code != .Ownership_Borrowed_Escape { continue }
        count += 1
        testing.expect(t, warning.confidence == .Conservative)
        first := expected != "" && strings.contains(warning.message, expected)
        second := other != "" && strings.contains(warning.message, other)
        testing.expect(t, first || second, warning.message)
        matched = matched || first
        matched_other = matched_other || second
        testing.expect(t, warning.span.start >= len(declarations) && warning.span.end > warning.span.start)
    }
    want := 2 if other != "" else (1 if expected != "" else 0)
    testing.expectf(t, count == want && matched == (expected != "") && matched_other == (other != ""),
                    "%s yielded %d borrow warnings", body, count)
}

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
        check_reduction_borrow(t, prefix, c.body, "log.events" if c.escapes else "")
    }

    // A cursor can read a receiver without yielding a view into its storage.
    direct :: `] (defer (discard! log)) (first-line log)))`
    for edit in ([]struct{from, to: string}{
        {"(return scan.text true)", `(return "constant" true)`},
        {"(string log.events)", "(string log.metadata)"},
        {"(string log.events)", `"independent"`},
    }) {
        changed, _ := strings.replace_all(prefix, edit.from, edit.to, context.temp_allocator)
        check_reduction_borrow(t, changed, direct, "")
    }
}

@(test)
borrowed_reduction_tracks_individual_cursor_fields :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import strings "core:strings")
(defstruct Log [events: []byte, metadata: []byte])
(defstruct Scan [header: string, text: string, done: bool])
(defn read [scan: ^Scan] -> [item: string, ok: bool]
  (when scan.done (return "" false))
  (set! scan.done true)
  (let [text scan.text]
    (return (slice text 0 (count scan.header)) true)))
(defiter entries [log: Log] -> Scan :yield string
  :next read
  (Scan (string log.metadata) (string log.events) false))
(coll.reducible-from entries)
(defn first-line [source: $C] -> string
  (reduce (fn [acc: string, line: string] -> string
            (if (> (count line) 0) (reduced line) acc))
    "" source))
(defn middle [n: int, rows: $C] -> string (return (first-line rows)))
(defn outer [records: $C, n: int] -> string (middle n records))
(defn via-log [a: Log, b: Log] -> string (outer b 0))
(defn alias [rows: $C] -> string (let [selected (outer rows 1)] selected))
(defn copied [source: $C] -> string
  (strings.concatenate ([]string [(outer source 0) ""])))
(defn demo [input: Log, other: Log] -> string
  (let [log input] `
    events :: `(defer (delete log.events)) (first-line log)))`
    meta :: `(defer (delete log.metadata)) (first-line log)))`
    for c in ([]struct{body, expected: string}{
        {events, "log.events"},
        {meta, ""},
        {`(defer (delete log.events)) (outer log 1)))`, "log.events"},
        {`(defer (delete log.metadata)) (outer log 1)))`, ""},
        {`(defer (delete log.events)) (via-log other log)))`, "log.events"},
        {`(defer (delete log.events)) (via-log log other)))`, ""},
        {`(defer (delete log.events)) (via-log log log)))`, "log.events"},
        {`(defer (delete log.events)) (copied log)))`, ""},
        {`(defer (delete log.events)) (alias log)))`, "log.events"},
        {`(defer (delete log.events))
           (reduce (fn [prev: string, entry: string] -> string
                     (reduced (slice "literal" 0 (count entry)))) "" log)))`, ""},
    }) {
        check_reduction_borrow(t, prefix, c.body, c.expected)
    }
    for c in ([]struct{from, to, events, meta: string}{
        {"(Scan (string log.metadata) (string log.events) false)",
         "(Scan :done false :text (string log.events) :header (string log.metadata))", "log.events", ""},
        {"(slice text 0 (count scan.header))", "scan.header", "", "log.metadata"},
        {"(string log.events)", "(string log.events[:])", "log.events", ""},
        {"(slice text 0 (count scan.header))", "(if scan.done text scan.header)", "log.events", "log.metadata"},
        {"(slice text 0 (count scan.header))", `(strings.concatenate ([]string [text ""]))`, "", ""},
        {"(let [text scan.text]", `(let [scan (Scan "" "" false) text scan.text]`, "", ""},
        {"(set! scan.done true)", `(set! scan.text "new")`, "", ""},
        {"(defiter entries [log: Log] -> Scan :yield string\n  :next read\n  (Scan (string log.metadata) (string log.events) false))",
         `(defn open-log [x: Log] -> Scan (Scan (string x.metadata) (string x.events) false))
(defn pull [it: ^Scan] -> [item: string, ok: bool] (read it))
(defiter entries [log: Log] -> Scan :yield string :next pull (open-log log))`, "log.events", ""},
    }) {
        changed, _ := strings.replace_all(prefix, c.from, c.to, context.temp_allocator)
        testing.expect(t, changed != prefix, c.from)
        check_reduction_borrow(t, changed, events, c.events)
        check_reduction_borrow(t, changed, meta, c.meta)
    }
}

@(test)
borrowed_reduction_tracks_slice_items :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte, metadata: []byte])
(defstruct Scan [bytes: []byte, header: []byte])
(defn tail [bytes: []byte] -> []byte bytes[1:])
(defn read [scan: ^Scan] -> [item: []byte, ok: bool]
  (return (tail scan.bytes) (> (count scan.header) 0)))
(defiter entries [log: Log] -> Scan :yield []byte
  :next read
  (Scan (slice log.events 1) log.metadata))
(coll.reducible-from entries)
(defn first-row [source: $C] -> []byte
  (reduce (fn [acc: []byte, row: []byte] -> []byte (reduced row)) (zero []byte) source))
(defn demo [input: Log] -> []byte
  (let [log input] `
    check_reduction_borrow(t, prefix, `(defer (delete log.events)) (first-row log)))`, "log.events")
    check_reduction_borrow(t, prefix, `(defer (delete log.metadata)) (first-row log)))`, "")
}

@(test)
borrowed_reduction_tracks_intermediate_views :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import k "kvist:core")
(import coll "kvist:coll")
(import strings "core:strings")
(defstruct Log [events: []byte, metadata: []byte])
(defstruct Scan [text: string, done: bool])
(defn read [it: ^Scan] -> [item: string, ok: bool]
  (when it.done (return "" false))
  (set! it.done true)
  (return it.text true))
(defiter entries [log: Log] -> Scan :yield string
  :next read (Scan (string log.events) false))
(coll.reducible-from entries)
(defn view [s: string] -> string (slice s 0 (count s)))
(defn copied [s: string] -> string (strings.concatenate ([]string [s ""])))
(defn present? [s: string] -> bool (> (count s) 0))
(defn choose [s: string] -> [item: string, ok: bool] (return (view s) (present? s)))
(defn replace [s: string] -> [item: string, ok: bool] (return "constant" (present? s)))
(defn pick [prior: string, line: string] -> string (view line))
(defn first-line [source: $C] -> string
  (reduce (fn [acc: string, line: string] -> string (reduced line)) "" source))
(defn shorten [source: Log] -> string
  (let [lines (map view source) :defer] (first-line lines)))
(deftransform visible (comp (filter present?) (keep choose) (take 1)))
(defn demo [input: Log, other: Log] -> string
  (let [log input`
    for c in ([]struct{body: string, escapes: bool}{
        {` [answer ok] (first log)] (defer (delete log.events)) answer))`, true},
        {` [answer ok] (second log)] (defer (delete log.events)) answer))`, true},
        {` [answer ok] (last log)] (defer (delete log.events)) answer))`, true},
        {` rows (map view log) :defer [answer ok] (first rows)]
           (defer (delete log.events)) answer))`, true},
        {` rows (map copied log) :defer [answer ok] (last rows)]
           (defer (delete log.events)) answer))`, false},
        {` rows (map view log) :defer [answer ok] (find present? rows)]
           (defer (delete log.events)) answer))`, true},
        {` rows (map copied log) :defer [answer ok] (find present? rows)]
           (defer (delete log.events)) answer))`, false},
        {` rows (take 2 log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (drop 1 log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (take-while present? log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (drop-while present? log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (k.take-nth 2 log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (take-nth 2 log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (dedupe log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` rows (interpose "," log) :defer]
           (defer (delete log.events)) (first-line rows)))`, true},
        {` [separator ok] (first log) rows (interpose separator other) :defer]
           (defer (delete log.events)) rows[1]))`, true},
        {` [separator ok] (first log) rows (interpose separator other) :defer]
           (defer (delete log.metadata)) rows[1]))`, false},
        {` rows (take 2 log) :defer]
           (defer (delete log.metadata)) (first-line rows)))`, false},
        {` rows (filter present? log) :defer selected (keep choose rows) :defer]
           (defer (delete log.events)) (first-line selected)))`, true},
        {` rows (keep replace log) :defer]
           (defer (delete log.events)) (first-line rows)))`, false},
        {` rows (map view log) :defer]
           (defer (delete log.events)) (first-line other)))`, false},
        {` rows (map view log) :defer]
           (defer (delete log.metadata)) (first-line rows)))`, false},
        {` rows (map view log) :defer line (first-line rows)]
           (defer (delete log.events)) (set! line "safe") line))`, false},
        {` rows (into [dynamic]string visible log) :defer]
           (defer (delete log.events)) rows[0]))`, true},
        {` rows (into [dynamic]string visible log) :defer]
           (defer (delete log.events)) (nth rows 0)))`, true},
        {`] (defer (delete log.events)) (shorten log)))`, true},
        {`] (defer (delete log.events)) (reduce pick "" log)))`, true},
        {`] (defer (delete log.events))
           (let [lines (map view log) :defer] (first-line lines))))`, true},
        {`] (defer (delete log.events))
           (let [log other lines (map view log) :defer] (first-line lines))))`, false},
        {`] (defer (delete log.events))
           (transduce visible pick "" (entries log))))`, true},
        {`] (defer (delete log.events))
           (transduce (comp (map view) (remove present?) (take 1))
             (fn [prior: string, line: string] -> string (reduced line)) "" log)))`, true},
        {`] (defer (delete log.events))
           (transduce (comp (map view) (keep replace) (take 1)) pick "" log)))`, false},
        {`] (defer (delete log.events))
           (transduce (comp (map copied) (keep choose)) pick "" log)))`, false},
        {`] (defer (delete log.events))
           (transduce (map (fn [x: string] -> string (slice "literal" 0 (count x)))) pick "" log)))`, false},
        {`] (defer (delete log.events))
           (transduce visible (fn [prev: string, line: string] -> string (reduced "constant")) "" log)))`, false},
        {`] (defer (delete log.events))
           (transduce (comp (map-indexed (fn [i: int, x: string] -> string (view x)))
                            (keep-indexed (fn [i: int, x: string] -> [s: string, ok: bool]
                                            (return x (> i 0)))))
             pick "" log)))`, true},
        {`] (defer (delete log.events))
           (transduce (keep-indexed (fn [i: int, x: string] -> [s: string, ok: bool]
                                      (return "safe" (present? x))))
             pick "" log)))`, false},
    }) {
        check_reduction_borrow(t, prefix, c.body, "log.events" if c.escapes else "")
    }

    check_reduction_borrow(t, prefix, ` [separator ok] (first log)
          rows (k.interpose separator other) :defer]
        (defer (delete log.events))
        (defer (delete other.events))
        (first-line rows)))`, "log.events", "other.events")

    for c in ([]struct{ty, body: string, escapes: bool}{
        {"bool", ` [answer ok] (second log)] (defer (delete log.events)) ok))`, false},
        {"bool", ` [answer ok] (find present? log)] (defer (delete log.events)) ok))`, false},
        {"byte", ` rows (map view log) :defer] (defer (delete log.events)) rows[0][0]))`, false},
        {"[dynamic]string", `] (defer (delete log.events)) (map view log)))`, true},
        {"[dynamic]string", `] (defer (delete log.events)) (map copied log)))`, false},
        {"[dynamic]string", `] (defer (delete log.events)) (into [dynamic]string visible log)))`, true},
    }) {
        changed, _ := strings.replace_all(prefix, "other: Log] -> string",
            strings.concatenate({"other: Log] -> ", c.ty}, context.temp_allocator), context.temp_allocator)
        check_reduction_borrow(t, changed, c.body, "log.events" if c.escapes else "")
    }
}

@(test)
interpose_cannot_return_a_deferred_separator :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: `(package main)
(import strings "core:strings")
(defn bad [xs: []string] -> [dynamic]string
  (let [separator (strings.clone ",") :defer]
    (interpose separator xs)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "returned value depends on `separator`"), err.message)
}

@(test)
deferred_view_array_still_protects_its_slots :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte])
(defstruct Cursor [text: string])
(defn read [it: ^Cursor] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Cursor :yield string :next read (Cursor (string log.events)))
(coll.reducible-from entries)
(defn release [rows: [dynamic]string] (delete rows))
(defn pick [rows: [dynamic]string] -> string rows[0])
(defn alias [rows: [dynamic]string] -> [dynamic]string rows)
(defstruct Slots [rows: [dynamic]string, sample: string])
(defstruct Pointer [p: ^string])
(defn demo [input: Log] -> `
    for body in ([]string{
        `[dynamic]string (let [rows (filter (fn [x: string] -> bool true) input) :defer] rows))`,
        `[dynamic]string (let [rows (filter (fn [x: string] -> bool true) input) :defer] (alias rows)))`,
        `^string (let [rows (filter (fn [x: string] -> bool true) input) :defer] (addr rows[0])))`,
        `Slots (let [rows (filter (fn [x: string] -> bool true) input) :defer] (Slots rows rows[0])))`,
        `Pointer (let [rows (filter (fn [x: string] -> bool true) input) :defer] (Pointer (addr rows[0]))))`,
        `string (transduce (mapcat (fn [line: string] -> []string
                   (let [rows (make [dynamic]string 1) :defer] (set! rows[0] line) rows[:])))
                 (fn [acc: string, s: string] -> string s) "" input))`,
        `string (let [rows (filter (fn [x: string] -> bool true) input) :defer-with release] (pick rows)))`,
        `string (let [rows (filter (fn [x: string] -> bool true) input) :defer]
                    (set! rows[0] "new") (pick rows)))`,
        `string (let [rows (filter (fn [x: string] -> bool true) input) :defer]
                    (reduce (fn [acc: string, x: string] -> string (reduced rows[0])) "" rows)))`,
    }) {
        source := strings.concatenate({prefix, body})
        defer delete(source)
        result, err, ok := kvist.compile_source(source)
        defer delete(result)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "returned value depends on `rows`"), "%s - %s", body, err.message)
    }
}

@(test)
borrowed_reduction_follows_explicit_mapcat_iterator :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(import strings "core:strings")
(defstruct Log [events: []byte, metadata: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string :next read (Scan (string log.events)))
(defiter notes [log: Log] -> Scan :yield string :next read (Scan (string log.metadata)))
(defn columns [s: string] -> []string (let [parts (strings.split_n s " " 2)] parts))
(defn separator-only [s: string] -> []string (strings.split "fixed" s))
(defn pick [old: string, s: string] -> string s)
(defn demo [input: Log] -> string (let [log input`
    for c in ([]struct{body, owner: string}{
        {`] (defer (delete log.events)) (transduce (mapcat columns) (fn [old: string, s: string] -> string (reduced s)) "" (entries log))))`, "log.events"},
        {`] (defer (delete log.events)) (transduce (mapcat columns) pick "" (notes log))))`, ""},
        {`] (defer (delete log.metadata)) (transduce (mapcat columns) pick "" (notes log))))`, "log.metadata"},
        {`] (defer (delete log.events)) (transduce (mapcat separator-only) pick "" (entries log))))`, ""},
        {` rows (into [dynamic]string (mapcat columns) (entries log)) :defer] (defer (delete log.events)) rows[0]))`, "log.events"},
    }) {
        check_reduction_borrow(t, prefix, c.body, c.owner)
    }
}

@(test)
borrowed_reduction_tracks_mapcat_elements :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import strings "core:strings")
(defstruct Log [events: []byte, metadata: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string
  :next read (Scan (string log.events)))
(coll.reducible-from entries)
(defn copied [s: string] -> string (strings.concatenate ([]string [s ""])))
(defn pair [s: string] -> [2]string ([2]string ["" (slice s 0 (count s))]))
(defn nested [s: string] -> [1][2]string ([1][2]string [(pair s)]))
(defn flatten [xs: [2]string] -> [2]string xs)
(defn first-line [old: string, s: string] -> string s)
(deftransform pairs (comp (mapcat pair) (filter (fn [s: string] -> bool (> (count s) 1)))))
(defn words [s: string] -> []string (strings.split s " "))
(defn columns [s: string] -> []string (let [parts (words s)] parts))
(defn separator-only [s: string] -> []string (strings.split "fixed" s))
(defn demo [input: Log] -> string
  (let [log input`
    for c in ([]struct{body, owner: string}{
        {`] (defer (delete log.events)) (transduce (mapcat columns) first-line "" log)))`, "log.events"},
        {`] (defer (delete log.events)) (transduce (mapcat separator-only) first-line "" log)))`, ""},
        {`] (defer (delete log.events)) (transduce (mapcat (fn [s: string] -> []string (strings.split_n s " " 2))) first-line "" log)))`, "log.events"},
        {` rows (into [dynamic]string (mapcat columns) log) :defer] (defer (delete log.events)) (nth rows 0)))`, "log.events"},
        {`] (defer (delete log.events)) (transduce pairs first-line "" log)))`, "log.events"},
        {`] (defer (delete log.metadata)) (transduce pairs first-line "" log)))`, ""},
        {`] (defer (delete log.events)) (transduce (comp (mapcat nested) (mapcat flatten)) first-line "" log)))`, "log.events"},
        {`] (defer (delete log.events)) (transduce (comp (map copied) (mapcat pair)) first-line "" log)))`, ""},
        {`] (defer (delete log.events)) (transduce (comp (mapcat pair) (map copied)) first-line "" log)))`, ""},
        {`] (defer (delete log.events)) (transduce (mapcat (fn [x: string] -> [1]string ([1]string [x]))) first-line "" log)))`, "log.events"},
        {`] (defer (delete log.events)) (transduce (mapcat (fn [x: string] -> [1]string ([1]string ["independent"]))) first-line "" log)))`, ""},
        {`] (defer (delete log.events)) (transduce (mapcat (fn [x: string] -> [1]string ([1]string [(slice "literal" 0 (count x))]))) first-line "" log)))`, ""},
        {` rows (into [dynamic]string pairs log) :defer] (defer (delete log.events)) (nth rows 0)))`, "log.events"},
    }) {
        check_reduction_borrow(t, prefix, c.body, c.owner)
    }
}

@(test)
borrowed_reduction_distinguishes_mapcat_slots_from_views :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defstruct Log [rows: []string, bytes: []byte])
(defstruct Scan [rows: []string, text: string])
(defiter entries [log: Log] -> Scan :yield []string
  :next read (Scan log.rows (string log.bytes)))
(coll.reducible-from entries)
(defn unpack [xs: []string] -> []string xs)
(defn pick [old: string, s: string] -> string s)
(defn read [it: ^Scan] -> [item: []string, ok: bool] (return it.rows true))
(defn demo [input: Log] -> string
  (let [log input] `
    check_reduction_borrow(t, prefix, `(defer (delete log.rows)) (transduce (mapcat unpack) pick "" log)))`, "")
    direct, _ := strings.replace_all(prefix, "input: Log] -> string", "input: Log] -> []string", context.temp_allocator)
    check_reduction_borrow(t, direct, `(defer (delete log.rows))
      (reduce (fn [old: []string, xs: []string] -> []string (reduced xs)) (zero []string) log)))`, "log.rows")
    fixed, _ := strings.replace_all(prefix, "[]string", "[1]string", context.temp_allocator)
    values, _ := strings.replace_all(fixed, "(return it.rows true)", "(return ([1]string [it.text]) true)", context.temp_allocator)
    check_reduction_borrow(t, values, `(defer (delete log.bytes)) (transduce (mapcat unpack) pick "" log)))`, "log.bytes")
}

@(test)
borrowed_reduction_follows_record_fields_and_independent_owners :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import strings "core:strings")
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string :next read (Scan (string log.events)))
(coll.reducible-from entries)
(defstruct Line [text: string, size: int])
(defstruct Report [left: Line, right: Line])
(defstruct Batch [rows: [dynamic]string])
(defn copied [s: string] -> string (strings.concatenate ([]string [s ""])))
(defn present? [s: string] -> bool (> (count s) 0))
(defn first-line [xs: $C] -> string
  (reduce (fn [old: string, x: string] -> string (reduced x)) "" xs))
(defn wrap [x: string] -> Line (Line :size (count x) :text x))
(defn summary [x: string] -> Line (Line "safe" (count x)))
(defn choose [a: Log, b: Log] -> Report
  (Report :right (wrap (first-line a)) :left (wrap (first-line b))))
(defn pair [s: string] -> [2]string ([2]string [s s]))
(defn demo [input: Log, second: Log] -> `
    for c in ([]struct{body: string, escapes: bool}{
        {`Line (let [log input] (defer (delete log.events)) (Line (first-line log) 1)))`, true},
        {`Line (let [log input alias log] (defer (delete log.events)) (Line (first-line alias) 1)))`, true},
        {`Line (let [log input] (defer (delete log.events)) (wrap (first-line log))))`, true},
        {`Line (let [log input] (defer (delete log.events))
             (reduce (fn [old: Line, s: string] -> Line (reduced (wrap s))) (zero Line) log)))`, true},
        {`Line (let [log input] (defer (delete log.events))
             (reduce (fn [old: Line, s: string] -> Line (reduced (summary s))) (zero Line) log)))`, false},
        {`Line (let [log input] (defer (delete log.events))
             (transduce (mapcat pair) (fn [old: Line, s: string] -> Line (reduced (Line s 0))) (zero Line) log)))`, true},
        {`Line (let [log input] (defer (delete log.events))
             (transduce (mapcat pair) (fn [old: Line, s: string] -> Line (reduced (Line "" (count s)))) (zero Line) log)))`, false},
        {`Line (let [log input] (defer (delete log.events)) (summary (first-line log))))`, false},
        {`Line (let [log input] (defer (delete log.events)) (Line (copied (first-line log)) 1)))`, false},
        {`Report (let [log input] (defer (delete log.events)) (choose second log)))`, true},
        {`Report (let [log input] (defer (delete log.events)) (choose log log)))`, true},
        {`Report (let [log input] (defer (delete log.events)) (choose second second)))`, false},
        {`string (let [log input r (choose second log)] (defer (delete log.events)) r.left.text))`, true},
        {`string (let [log input r (choose second log)] (defer (delete log.events)) r.right.text))`, false},
        {`Line (let [log input r (choose second log)] (defer (delete log.events)) r.left))`, true},
        {`Line (let [log input r (choose second log)] (defer (delete log.events)) r.right))`, false},
        {`Line (let [log input r (wrap (first-line log))] (defer (delete log.events)) (set! r.text "safe") r))`, false},
        {`Line (let [log input] (defer (delete log.events))
             (let [log second] (Line (first-line log) 0))))`, false},
        {`Line (let [log input] (defer (delete log.events))
             (let [src log line (first-line src)] (return (wrap line)))))`, true},
        {`Line (let [log input [s ok] (find present? log)] (defer (delete log.events))
             (Line :size 1 :text s)))`, true},
        {`Line (let [log input] (defer (delete log.events))
             (Line :text "safe" :size (count (first-line log)))))`, false},
        {`Batch (let [log input] (defer (delete log.events)) (Batch (filter present? log))))`, true},
        {`Batch (let [log input] (defer (delete log.events)) (Batch (into [dynamic]string (mapcat pair) log))))`, true},
        {`Batch (let [log input] (defer (delete log.events)) (Batch (map copied log))))`, false},
        {`Line (let [log input rows (into [dynamic]string (mapcat pair) log) :defer]
            (defer (delete log.events)) (Line (nth rows 0) 0)))`, true},
        {`Line (let [log input rows (into [dynamic]string (mapcat pair) log) :defer]
            (Line (nth rows 0) 0)))`, false},
    }) {
        check_reduction_borrow(t, prefix, c.body, "log.events" if c.escapes else "")
    }
    // wrap borrows its input. It cannot transfer an anonymous allocation
    // into the result. The direct constructor above does own the copy.
    invalid := strings.concatenate({prefix, `Line (let [log input] (defer (delete log.events))
        (wrap (copied (first-line log)))))`})
    defer delete(invalid)
    output, err, ok := kvist.compile_source(invalid)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "copied returns an owned result"), err.message)
    check_reduction_borrow(t, prefix, `Report (let [log input alt second]
        (defer (delete log.events)) (defer (delete alt.events)) (choose log alt)))`, "log.events", "alt.events")
    check_reduction_borrow(t, prefix, `Report (let [log input]
        (defer (delete log.events)) (let [alt second]
          (defer (delete alt.events)) (choose log alt))))`, "log.events", "alt.events")
    check_reduction_borrow(t, prefix, `Line (let [log input]
        (defer (delete log.events)) (let [alt second r (choose log alt)]
          (defer (delete alt.events)) r.left)))`, "alt.events")
}

@(test)
mapcat_reducible_tracks_outer_borrow :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(import strings "core:strings")
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string
  :next read (Scan (string log.events)))
(coll.reducible-from entries)
(defstruct Row [value: string])
(defn emit-row [step: (fn [acc: $A x: string] -> [next: A done?: bool]) init: A row: Row] -> A
  (let [[next _] (step init row.value)] next))
(extend-type Row coll.Reducible (reduce-step emit-row))
(defn wrap [s: string] -> Row (Row s))
(defn copy-text [s: string] -> string (strings.concatenate ([]string [s ""])))
(defn pick [prev: string s: string] -> string s)
(defn demo [input: Log] -> string
  (let [log input`
    // A cursor can overwrite the same view on the next pull. Reject
    // retaining its item even before considering the deferred owner.
    for body in ([]string{
        `] (defer (delete log.events)) (transduce (mapcat wrap) pick "" log)))`,
        ` rows (into [dynamic]string (mapcat wrap) log) :defer] (defer (delete log.events)) rows[0]))`,
    }) {
        source := strings.concatenate({prefix, body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "borrowed reduction item"), "%s: %s", body, err.message)
    }
    check_reduction_borrow(t, prefix,
        `] (defer (delete log.events)) (transduce (comp (mapcat wrap) (map copy-text)) pick "" log)))`, "")
    check_reduction_borrow(t, prefix,
        `] (defer (delete log.events)) (transduce (mapcat (fn [s: string] -> Row (Row "fixed"))) pick "" log)))`, "")
}

@(test)
borrowed_reduction_tracks_into_seed_elements :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string :next read (Scan (string log.events)))
(def Words (dynamic string))
(defn fixed [s: string] -> string "safe")
(defn pick [old: string, s: string] -> string s)
(defn demo [input: Log, other: Log] -> [dynamic]string
  (let [log input `
    // Seed elements are copied unchanged, even if the transform replaces
    // every item from the new source. Each backing buffer is independent.
    check_reduction_borrow(t, prefix, `seed (into Words (take 1) (entries log))]
        (defer (delete log.events)) (defer (delete other.events))
        (into seed (map fixed) (entries other))))`, "log.events")
    check_reduction_borrow(t, prefix, `seed (into Words (take 1) (entries log))]
        (defer (delete log.events)) (defer (delete other.events))
        (into seed (take 1) (entries other))))`, "log.events", "other.events")
    check_reduction_borrow(t, prefix, `word (transduce (take 1) pick "" (entries log))]
        (defer (delete log.events)) (into (Words [word]) (map fixed) (entries other))))`, "log.events")
    check_reduction_borrow(t, prefix, `seed (into Words (map fixed) (entries log))]
        (defer (delete log.events)) (into seed (take 1) (entries other))))`, "")
    check_reduction_borrow(t, prefix, `seed (into Words (take 1) (entries log))]
        (defer (delete log.events)) (into seed ([]string ["safe"]))))`, "log.events")
}

@(test)
deferred_into_seed_protects_slots_and_text_separately :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import strings "core:strings")
(defstruct Change [label: string])
(def Tx (dynamic Change))
(defn release [xs: Tx] (delete xs))
(defn demo [xs: []Change] -> Tx
  (let [`
    for c in ([]struct{body, owner: string}{
        {`seed (Tx [(Change "start")]) :defer] (into seed (take 1) xs)))`, ""},
        {`seed (Tx [(Change "start")]) :defer result (into seed (take 1) xs)] result))`, ""},
        {`seed (Tx [(Change "start")]) :defer] seed))`, "seed"},
        {`seed (Tx [(Change "start")]) :defer-with release] (into seed (take 1) xs)))`, "seed"},
        {`seed (Tx [(Change "start")]) :defer]
            (into seed (map (fn [x: Change] -> Change seed[0])) xs)))`, "seed"},
        {`label (strings.clone "start") :defer seed (Tx [(Change label)]) :defer]
            (into seed (take 1) xs)))`, "label"},
    }) {
        source := strings.concatenate({prefix, c.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == (c.owner == ""), "%s - %s", c.body, err.message)
        if !ok { testing.expectf(t, strings.contains(err.message, c.owner), "%s", err.message) }
    }
}

@(test)
protocol_item_borrows_follow_the_declared_receiver_and_siblings :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte])
(defstruct Scan [text: string])
(defn read [it: ^Scan] -> [item: string, ok: bool] (return it.text true))
(defiter entries [log: Log] -> Scan :yield string :next read (Scan (string log.events)))
(coll.reducible-from entries)
(defn combine [rows: (coll.Reducible $C $T), extra: T, suffix: [dynamic]T] -> [dynamic]T
  (let [out (into suffix (take 1) rows)]
    (append! out extra)
    out))
(defn pick [old: string, s: string] -> string s)
(defn demo [a: Log b: Log] -> [dynamic]string
  (let [left a right b `
    check_reduction_borrow(t, prefix, `tail (into [dynamic]string (take 1) right)]
    (defer (delete left.events)) (defer (delete right.events))
    (combine left "fixed" tail)))`, "left.events", "right.events")
    check_reduction_borrow(t, prefix, `word (transduce (take 1) pick "" right)]
    (defer (delete right.events))
    (combine left word ([dynamic]string []))))`, "right.events")
}
