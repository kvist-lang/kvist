package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

TEXT_READERS :: `(package main)
(import strings "core:strings")
(defstruct Entry [key: int label: string])
(defn read [x: string hit: bool] -> [v: string ok: bool] (return x hit))
(defn label-at [row: Entry id: int] -> [v: string ok: bool]
  (when (= id row.key) (return row.label true))
  (return "" false))
(defn via [id: int item: Entry] -> [text: string ok: bool]
  (label-at :id id :row item))
`

@(test)
optional_text_rejects_dropped_owners :: proc(t: ^testing.T) {
    header :: TEXT_READERS + `
(defn copy [s: string] -> string (strings.clone s))
(defn mixed [s: string hit: bool] -> [v: string ok: bool]
  (if hit (return "hit" true) (return (strings.clone s) false)))
(defn relay [s: string hit: bool] -> [v: string ok: bool] (mixed s hit))
(defn choose [hit: bool] -> int (let [value `
    for sample in ([][3]string{
        {`(or-else (read "" hit) (strings.clone "abc"))`, "owned fallback", `(strings.clone "abc")`},
        {`(or-else (read "" hit) (copy "abc"))`, "owned fallback", `(copy "abc")`},
        {`(or-else (read "" hit) (if hit (strings.clone "abc") ""))`, "owned fallback", `(if hit (strings.clone "abc") "")`},
        {`(or-else (read :hit hit :x (strings.clone "abc")) "")`, "owned reader argument", `(strings.clone "abc")`},
        {`(or-else (via 0 (Entry 1 (strings.clone "abc"))) "")`, "owned reader argument", `(Entry 1 (strings.clone "abc"))`},
        {`(or-else (relay "abc" hit) "")`, "owned string result", `(relay "abc" hit)`},
    }) {
        source := fmt.tprintf("%s%s] (len value)))", header, sample[0])
        out, err, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, !ok && strings.contains(err.message, sample[1]), "%s %s", sample[0], err.message) { continue }
        testing.expect_value(t, source[err.span.start:err.span.end], sample[2])
    }
}

@(test)
optional_text_keeps_input_and_fallback_live :: proc(t: ^testing.T) {
    for expr in ([]string{
        `(or-else (read :hit hit :x s) "")`,
        `(or-else (read "" hit) s)`,
        `(or-else (read "" hit) (if hit "other" s))`,
        `(or-else (via :item (Entry 1 s) :id 1) "")`,
    }) {
        source := fmt.tprintf(`%s(defn use [hit: bool] (let [s (strings.clone "abc") v %s] (delete s) (println v)))`, TEXT_READERS, expr)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        // An inline record only lends s to this reader. The delete is
        // valid, but reading the returned descriptor afterwards is not.
        if !testing.expectf(t, ok && len(result.warnings) == 1, "%s %s %v", expr, issue.message, result.warnings) { continue }
        problem := result.warnings[0]
        testing.expect_value(t, problem.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, source[problem.span.start:problem.span.end], "v")
        testing.expect(t, strings.contains(problem.message, "s"), problem.message)
    }
    // A copied record carries its text descriptor even when passed as
    // an argument to a reader that only expects the projected string.
    source :: TEXT_READERS + `
(defn escape [hit: bool] -> string
  (let [s (strings.clone "abc") :defer row (Entry 1 s) other row
        v (or-else (read other.label hit) "")]
    v))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if testing.expect(t, ok && len(result.warnings) == 1, issue.message) {
        testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect(t, strings.contains(result.warnings[0].message, "escapes owner"))
    }
}

@(test)
named_text_separates_static_projected_and_mixed_results :: proc(t: ^testing.T) {
    source :: TEXT_READERS + `
(defn always [x: string] -> [v: string ok: bool] (return "fixed" true))
(defn mixed [x: string hit: bool] -> [v: string ok: bool]
  (return (if hit (strings.clone x) "unknown") hit))
(defn get-size [x: Entry] -> [n: int ok: bool]
  (let [v (try (via :item x :id 1))] (return (len v) true)))
(defn from-static [s: string] -> string (or-else (always s) ""))`
    dir, problem := os.make_directory_temp("", "kvist-text-origin-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    rows, issue, ok := kvist.editor_symbols_source(path, source)
    defer delete(rows)
    defer kvist.compile_error_delete(&issue)
    if testing.expect(t, ok, issue.message) {
        for detail in ([]string{"result-static=0", "result-may-borrow=0:1;result-borrow-field=0:1:label", "result-uncertain=0"}) {
            testing.expect(t, strings.contains(rows, detail), rows)
        }
    }
    calls, err, valid := kvist.lifetimes_calls_path(path)
    defer delete(calls)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, valid, err.message) { return }
    testing.expect(t, strings.contains(calls, "result text may borrow argument 1 (x) field label"), calls)
    testing.expect(t, strings.contains(calls, "result v has static storage"), calls)
    output, failure, compiled := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, compiled && !strings.contains(output, "delete(v)"), failure.message)
}

@(test)
optional_text_follows_concrete_and_generic_wrappers :: proc(t: ^testing.T) {
    header :: TEXT_READERS + `
(defn fetch [x: $T hit: bool] -> [v: T ok: bool] (return x hit))
(defn select [x: $T other: T hit: bool] -> T (or-else (fetch x hit) other))
(defn relay [x: string hit: bool] -> string (or-else (read x hit) x))
(defn copied [x: string hit: bool] -> string (strings.clone (relay x hit)))
`
    for example in ([]struct{expr: string, warnings: int}{
        {`(relay s true)`, 1},
        {`(select s "other" true)`, 1},
        {`(select "other" s false)`, 1},
        {`(select :hit true :other s :x "other")`, 1},
        {`(select "first" "other" true)`, 0},
        {`(select 0 1 true)`, 0},
    }) {
        source := fmt.tprintf(`%s(defn main [] (let [s (strings.clone "abc") v %s] (delete s) (println v)))`, header, example.expr)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok && len(result.warnings) == example.warnings, "%s %s %v", example.expr, issue.message, result.warnings) { continue }
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[warning.span.start:warning.span.end], "v")
        }
    }
    for sample in ([]struct{body: string, valid: bool}{
        {`(defn main [] (let [s (strings.clone "abc") v (copied s true) :defer] (delete s) (println v)))`, true},
        {`(defn main [] (let [v (or-else (fetch "first" false) (strings.clone "abc"))] (println v)))`, false},
    }) {
        result, err, ok := kvist.compile_source_with_map(fmt.tprintf("%s%s", header, sample.body))
        defer kvist.compile_error_delete(&err)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expect_value(t, ok, sample.valid)
        if sample.valid {
            testing.expect_value(t, len(result.warnings), 0)
        } else {
            testing.expect(t, strings.contains(err.message, "owned fallback"), err.message)
        }
    }
}

@(test)
struct_key_selects_the_reader_but_does_not_own_the_text :: proc(t: ^testing.T) {
    header :: `(package main)
(import strings "core:strings")
(defstruct Title [id: int])
(defstruct Cost [id: int])
(defn title [key: Title a: string b: string hit: bool] -> [v: string ok: bool] (return a hit))
(defn cost [key: Cost a: string b: string hit: bool] -> [v: int ok: bool] (return key.id hit))
(def field (overload cost title))
(defn relay [key: Title a: string b: string hit: bool other: string] -> string
  (or-else (field key a b hit) other))
`
    for sample in ([]struct{binding: string, warnings: int}{
        {`[v found] (field key s "b" true)`, 1},
        {`v (try (field key s "b" true))`, 1},
        {`v (try (field key :hit true :b "b" :a s))`, 1},
        {`[v found] (field :a s :key key :hit true :b "b")`, 1},
        {`v (or-else (field :b "b" :hit true :key (Title 0) :a s) "")`, 1},
        {`v (or-else (field key :b s :hit true :a "a") "")`, 0},
        {`v (or-else (field (Title 0) s "b" true) "")`, 1},
        {`v (relay key s "b" true "")`, 1},
        {`v (relay key "a" s true "")`, 0},
        {`v (relay key "a" "b" false s)`, 1},
    }) {
        source := fmt.tprintf(`%s(defn probe [] -> [n: int ok: bool]
  (let [s (strings.clone "abc") key (Title 0) %s]
    (delete s)
    (return (len v) true)))`, header, sample.binding)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok && len(result.warnings) == sample.warnings, "%s %s %v", sample.binding, issue.message, result.warnings) { continue }
        testing.expect(t, !strings.contains(result.output, "delete(v)"), result.output)
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[warning.span.start:warning.span.end], "v")
        }
    }
}

@(test)
struct_reader_maps_named_arguments_per_member_order :: proc(t: ^testing.T) {
    header :: `(package main)
(import strings "core:strings")
(defstruct Title [id: int])
(defstruct Cost [id: int])
(defn title [key: Title a: string b: string hit: bool] -> [v: string ok: bool] (return a hit))
(defn cost [b: string a: string hit: bool key: Cost] -> [v: int ok: bool] (return key.id hit))
(def field (overload cost title))
`
    for sample in ([]struct{args: string, warnings: int}{
        {`:b "x" :a s :key key :hit true`, 1},
        {`:b s :a "x" :key key :hit true`, 0},
    }) {
        source := fmt.tprintf(`%s(defn probe []
  (let [s (strings.clone "abc") key (Title 0) v (or-else (field %s) "")]
    (delete s)
    (println v)))`, header, sample.args)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok && len(result.warnings) == sample.warnings, "%s %s %v", sample.args, issue.message, result.warnings) { continue }
        for warning in result.warnings {
            testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
            testing.expect_value(t, source[warning.span.start:warning.span.end], "v")
        }
    }
    source := header + `(defn probe []
  (let [key (Title 0)]
    (println (or-else (field :b "x" :a (strings.clone "s") :key key :hit true) ""))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "owned reader argument"), issue.message)
    testing.expect_value(t, source[issue.span.start:issue.span.end], `(strings.clone "s")`)
}

@(test)
struct_reader_reports_odin_group_and_source_argument :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Title [id: int])
(defstruct Cost [id: int])
(defn title [key: Title a: string b: string] -> [v: string ok: bool] (return a true))
(defn cost [key: Cost a: string b: string] -> [v: int ok: bool] (return key.id true))
(def field (overload cost title))
(defn probe [key: Title name: string] -> string
  (or-else (field :b "" :a name :key key) ""))`
    report, issue, ok := kvist.lifetimes_calls_source("main.kvist", source)
    defer delete(report)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(report, "\tfield\tgroup\tfield\t"), report)
    testing.expect(t, strings.contains(report, "\tfield\tborrow\ttitle\t"), report)
    testing.expect(t, strings.contains(report, "\tfield\tresult v borrows argument 2 (name)"), report)
    testing.expect(t, !strings.contains(report, "\tfield\tselected\t"), report)
}

PROJECTED_READERS :: `(package main)
(import strings "core:strings")
(defstruct Caption [left: string right: string])
(defstruct Cost [n: int])
(defn from-caption [c: Caption] -> [v: string ok: bool] (return c.left true))
(defn from-cost [c: Cost] -> [v: int ok: bool] (return c.n true))
(def field (overload from-caption from-cost))
(defn pick [c: Caption] -> string c.left)
(defn relay [c: Caption] -> string (or-else (field c) ""))
(defn alias [c: Caption] -> string (let [d c] (relay d)))
(defn swapped [c: Caption] -> string (relay (Caption :right c.left :left c.right)))
(defn rebuild [l: string r: string] -> string (relay (Caption r l)))
(defn both [c: Caption] -> string (or-else (field c) c.right))
`

@(test)
optional_text_tracks_rebuilt_keys_aliases_and_fallbacks :: proc(t: ^testing.T) {
    for row in ([]struct{expr, owner: string}{
        {"(pick key)", "l"}, {"(relay key)", "l"}, {"(alias key)", "l"},
        {"(swapped key)", "r"}, {"(rebuild key.left key.right)", "r"}, {"(both key)", "lr"},
    }) {
        for released in ([]string{"l", "r"}) {
            source := fmt.tprintf(`%s(defn main []
  (let [l (strings.clone "L") r (strings.clone "R") key (Caption l r)
        v %s]
    (delete %s)
    (println v)))`, PROJECTED_READERS, row.expr, released)
            result, issue, ok := kvist.compile_source_with_map(source)
            defer kvist.compile_error_delete(&issue)
            defer delete(result.output)
            defer kvist.source_map_slice_delete(result.source_map)
            defer kvist.compile_warning_slice_delete(result.warnings)
            n := 2 if strings.contains(row.owner, released) else 1
            if !testing.expectf(t, ok && len(result.warnings) == n, "%s %s %s %v", row.expr, released, issue.message, result.warnings) { continue }
            // The binding takes ownership of both strings. Only the
            // selected descriptor also has a stale read at v.
            testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Use_After_Transfer)
            if n == 2 {
                w := result.warnings[1]
                testing.expect_value(t, w.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
                testing.expect_value(t, source[w.span.start:w.span.end], "v")
            }
        }
    }
}

@(test)
inline_text_read_preserves_caller_cleanup :: proc(t: ^testing.T) {
    for expr in ([]string{"(pick (Caption l r))", "(relay :c (Caption :right r :left l))", "(or-else (field (Caption l r)) r)"}) {
        source := fmt.tprintf(`%s(defn main []
  (let [l (strings.clone "L") r (strings.clone "R") v %s] (println v)))`, PROJECTED_READERS, expr)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        if !testing.expectf(t, ok && len(result.warnings) == 0, "%s %s %v", expr, issue.message, result.warnings) { continue }
        for name in ([]string{"l", "r"}) {
            testing.expect(t, strings.contains(result.output, fmt.tprintf("(&%s, &kvist_owner_", name)) ||
                strings.contains(result.output, fmt.tprintf("defer delete(%s)", name)), result.output)
        }
        testing.expect(t, !strings.contains(result.output, "kvist_owner^ = false"), result.output)
        testing.expect(t, !strings.contains(result.output, "delete(v)"), result.output)
    }
}

@(test)
inline_text_read_does_not_borrow_a_consumed_sibling :: proc(t: ^testing.T) {
    source :: PROJECTED_READERS + `
(defn consume [c: Caption] -> string (do (delete c.right) c.left))
(defn main []
  (let [l (strings.clone "L") r (strings.clone "R") v (consume (Caption l r))]
    (delete r)
    (println v)))`
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if testing.expectf(t, ok && len(result.warnings) > 0, "%s %v", issue.message, result.warnings) {
        testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Use_After_Transfer)
    }
}

@(test)
inline_text_input_rejects_ownerless_fresh_fields :: proc(t: ^testing.T) {
    for expr in ([]string{
        `(pick (Caption (strings.clone "L") "R"))`,
        `(relay :c (Caption :right (strings.clone "R") :left "L"))`,
        `(field (Caption "L" (strings.clone "R")))`,
    }) {
        source := fmt.tprintf(`%s(defn main [] (println %s))`, PROJECTED_READERS, expr)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if testing.expectf(t, !ok && strings.contains(issue.message, "Bind the record separately"), "%s %s", expr, issue.message) {
            testing.expect(t, strings.has_prefix(source[issue.span.start:issue.span.end], "(strings.clone"))
        }
    }
    source :: PROJECTED_READERS + `
(defn main []
  (let [key (Caption (strings.clone "L") (strings.clone "R"))]
    (println (pick key))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok && strings.contains(output, "defer delete(key.left)") &&
        strings.contains(output, "defer delete(key.right)"), output)
}
