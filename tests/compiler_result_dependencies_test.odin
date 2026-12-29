package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
reader_multi_results_are_independent_of_deferred_input :: proc(t: ^testing.T) {
    source := `(package main)
(import edn "kvist:edn")
(defn read-buffer [] -> [value: Data, error: edn.Read-Error, ok: bool]
  (let [bytes ([dynamic]byte [49]) :defer]
    (edn.try-read (string bytes[:]))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    testing.expect_value(t, strings.contains(output, "defer delete(bytes)"), true)
    testing.expect_value(t, strings.contains(output, "return edn__try_read("), true)
}

@(test)
native_scalar_array_copy_is_independent_of_deferred_input :: proc(t: ^testing.T) {
    source := `(package main)
(defn copy-items [source: []int] -> [items: [dynamic]int, ok: bool]
  (let [out (make [dynamic]int 0 (count source))]
    (for [item source] (append (addr out) item))
    (return out true)))
(defn use [] -> [items: [dynamic]int, ok: bool]
  (let [source ([dynamic]int [1 2 3]) :defer]
    (copy-items (slice source 0))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, "") }
}

@(test)
multi_results_do_not_hide_borrowed_native_storage :: proc(t: ^testing.T) {
    cases := []string{
        `(defstruct Result [text: string, value: Data])
(defn parse [bytes: []byte] -> [value: Result, ok: bool]
  (return (Result :text (string bytes[:]) :value {:ok true}) true))`,
        `(defn parse [bytes: []byte] -> [value: Data, text: string, ok: bool]
  (return {:ok true} (string bytes[:]) true))`,
        `(defstruct Result [borrowed-text: string, value: Data])
(defn parse [bytes: []byte] -> [value: Result, ok: bool]
  (let [view (string bytes[:])]
    (return (Result :borrowed-text view :value {:ok true}) true)))`,
        `(defstruct Result [text: string, value: Data])
(defn parse [bytes: []byte] -> [value: Result, ok: bool]
  (let [out (Result)]
    (set! out.text (string bytes[:]))
    (return out true)))`,
    }
    for body, index in cases {
        returns := "[value: Result, ok: bool]"
        if index == 1 { returns = "[value: Data, text: string, ok: bool]" }
        source := strings.concatenate({"(package main)\n", body, "\n(defn escape [] -> ", returns, `
  (let [bytes ([dynamic]byte [65]) :defer]
    (return (parse (slice bytes 0)))))`})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        testing.expect_value(t, ok, false)
        if !ok {
            testing.expect_value(t, strings.contains(err.message, "returned value depends on `bytes`"), true)
            delete(err.message)
        }
    }
}

@(test)
data_construction_cleans_native_text_in_returned_branches :: proc(t: ^testing.T) {
    source := `(package main)
(import data "kvist:data")
(import s "core:strings")
(defn key [keyword?: bool] -> Data
  (cond
    keyword? (data.from-keyword (s.concatenate ([]string [":" "name"])))
    :else (data.from-string (s.concatenate ([]string ["first" "last"])))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    testing.expect_value(t, strings.count(output, "defer delete(kvist_thread_"), 2)
}

@(test)
named_data_results_have_unconditional_per_slot_cleanup :: proc(t: ^testing.T) {
    source := `(package main)
(defstruct Detail [doc: Data, offset: int])
(defstruct Report [nested: Detail])
(defn fresh [] -> Data {:ok true})
(defn choose [flag: bool, other: Data, prior: Report] -> [doc: Data, report: Report, ok: bool]
  (if flag (return (fresh) (Report) true) (return other prior false)))
(defn use [flag: bool, other: Data, prior: Report] -> bool
  (let [[doc report ok] (choose flag other prior)] ok))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok { defer kvist.compile_error_delete(&err); testing.expect_value(t, err.message, ""); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    for warning in result.warnings {
        testing.expect_value(t, strings.contains(warning.message, "ownership of result from choose differs"), false)
    }
    snippets := []string{
        "kvist_data_retain(other)", "kvist_managed_clone_Report(prior)",
        "kvist_data_release(doc)", "kvist_managed_destroy_Report(report)",
    }
    for snippet in snippets {
        testing.expect_value(t, strings.contains(result.output, snippet), true)
    }
}

@(test)
named_data_results_keep_uncertain_native_ownership_warnings :: proc(t: ^testing.T) {
    cases := []string{
        `(package main)
(defn choose [flag: bool, text: string] -> [doc: Data, label: string]
  (if flag (return 'nil (str text "!")) (return 'nil text)))
(defn use [flag: bool, text: string] -> int
  (let [[doc label] (choose flag text)] (count label)))`,
        `(package main)
(defstruct Inner [items: [dynamic]int])
(defstruct Outer [doc: Data, nested: Inner])
(defn make-outer [] -> Outer
  (Outer :doc {:ok true} :nested (Inner :items (make [dynamic]int))))
(defn choose [flag: bool, other: Outer] -> [item: Outer, ok: bool]
  (if flag (return (make-outer) true) (return other false)))
(defn use [flag: bool, other: Outer] -> bool
  (let [[item ok] (choose flag other)] ok))`,
    }
    for source in cases {
        result, err, ok := kvist.compile_source_with_map(source)
        testing.expect_value(t, ok, true)
        if !ok { defer kvist.compile_error_delete(&err); testing.expect_value(t, err.message, ""); continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        warned := false
        for warning in result.warnings {
            if strings.contains(warning.message, "ownership of result from choose differs") { warned = true }
        }
        testing.expect_value(t, warned, true)
    }
}

@(test)
temporary_managed_arrays_reject_escaping_views :: proc(t: ^testing.T) {
    prefix := `(package main)
(import data "kvist:data")
(defn rows [] -> [dynamic]Data
  (let [out (make [dynamic]Data)]
    (append (addr out) (data.from-string "Nord"))
    out))
(defn document [] -> Data ["Nord"])
(defn first-name [] -> string
  `
    cases := []string{
        `(for [row (rows)] (return (data.string row))) "")`,
        `(for [row i (document)] (return (data.string row))) "")`,
        `(for [row (rows)] (let [text (data.string row)] (return text))) "")`,
        `(for [row (rows) :transform (take 1)] (return (data.string row))) "")`,
        `(let [text ""] (for [row (rows)] (set! text (data.string row))) text))`,
        `(let [[row] (rows) text (data.string row)] text))`,
    }
    for body in cases {
        source := strings.concatenate({prefix, body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        testing.expect_value(t, ok, false)
        if !ok {
            defer delete(err.message)
            testing.expect(t, strings.contains(err.message, "may borrow from a temporary array element"), err.message)
        }
    }
}

expect_result_uncertainty :: proc(t: ^testing.T, source, call: string, uncertain: bool) {
    result, err, ok := kvist.compile_source_with_map(source)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok, "%s\n%s", err.message, source)
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    found := false
    prefix := strings.concatenate([]string{"ownership of result from ", call})
    defer delete(prefix)
    for warning in result.warnings {
        if strings.has_prefix(warning.message, prefix) && strings.contains(warning.message, " differs") {
            found = true
        }
    }
    testing.expectf(t, found == uncertain, "uncertainty for %s was %v\n%s", call, found, source)
}

@(test)
named_data_results_distinguish_literal_and_allocated_text :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn fresh [] -> Data {:ok true})
(defn forward [msg: string] -> [doc: Data, label: string]
  (return (fresh) msg))
(defn choose [flag: bool, input: string] -> [doc: Data, label: string]
  (when (= input "stop") (return 'nil "stop"))
  `
    suffix :: `)
(defn use [flag: bool, input: string] -> int
  (let [[doc label] (choose flag input)] (count label)))`
    for c in ([]struct{expr: string, uncertain: bool}{
        {`(if flag (return (fresh) "") (forward "done"))`, false},
        {`(return (fresh) "")`, false},
        {`(return (fresh) (str input "!"))`, true},
        {`(when flag (return 'nil (str input "!"))) (return (fresh) "")`, true},
        {`(when flag (return (forward "first"))) (if flag (return (fresh) "") (forward input))`, true},
        {`(let [s (str input "!")] (return (fresh) s))`, true},
        {`(if flag (return (fresh) "") (forward input))`, true},
    }) {
        source := strings.join([]string{prefix, c.expr, suffix}, "")
        defer delete(source)
        expect_result_uncertainty(t, source, "choose", c.uncertain)
    }
}

@(test)
named_data_results_check_managed_text_backing :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import d "kvist:data")
(defstruct Report [text: string, storage: Data])
(defn change [p: ^Report] (set! p.text "changed"))
(defn make-report [s: string] -> Report
  (let [owner: Data [s]]
    (Report :text (d.string (d.nth owner 0)) :storage owner)))
(defn fresh [] -> Data {:ok true})
(defn choose [flag: bool, input: string] -> [doc: Data, report: Report]
  (when flag (return 'nil (Report)))
  (let [a (make-report input)
        b (make-report "other")]
    `
    suffix :: `))
(defn use [flag: bool, input: string] -> int
  (let [[doc report] (choose flag input)] (count report.text)))`
    for c in ([]struct{expr: string, uncertain: bool}{
        {`(return (fresh) a)`, false},
        {`(return (fresh) (Report a.text a.storage))`, false},
        {`(return (fresh) (Report a.text b.storage))`, true},
        {`(return (fresh) (Report :text a.text))`, true},
        {`(set! a.storage b.storage) (return (fresh) a)`, true},
        {`(change (addr a)) (return (fresh) a)`, true},
        {`(change &a) (return (fresh) a)`, true},
        {`(set! a.text (str input "!")) (return (fresh) a)`, true},
        {`(return (fresh) (Report (str input "!") b.storage))`, true},
    }) {
        source := strings.join([]string{prefix, c.expr, suffix}, "")
        defer delete(source)
        expect_result_uncertainty(t, source, "choose", c.uncertain)
    }
}

@(test)
edn_result_views_retain_both_locations_across_recursive_calls :: proc(t: ^testing.T) {
    source := `(package main)
(import edn "kvist:edn")
(defn inspect [path: string] -> int
  (let [[value diagnostic valid] (edn.try-read-file path)]
    (if valid 0 (+ (count diagnostic.form) (count diagnostic.related.excerpt)))))`
    expect_result_uncertainty(t, source, "edn.", false)
}

@(test)
clone_or_literal_result_is_independent_of_deferred_input :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import text "core:strings")
(defn duplicate [input: string] -> string
  (let [[copy err] (text.clone input)]
    `
    suffix :: `))
(defn forward [input: string] -> string (duplicate input))
(defn render [value: string] -> string
  (let [buffer (str value "!") :defer]
    (forward buffer)))`
    for c in ([]struct{expr: string, accepted: bool}{
        {`(if (!= err nil) "" copy)`, true},
        {`(when (!= err nil) (return "")) copy`, true},
        {`(if (!= err nil) input copy)`, false},
        {`(when (!= err nil) (return input)) copy`, false},
        {`(if (!= err nil) "" (slice input 0))`, false},
        {`(let [result copy] (set! result input) result)`, false},
    }) {
        source := strings.concatenate({prefix, c.expr, suffix})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, ok == c.accepted, "%s - %s", c.expr, err.message)
        if !c.accepted {
            testing.expect(t, strings.contains(err.message, "returned value depends on"), err.message)
        }
    }
    // Input independence does not make the allocation static. A named
    // result alongside managed data still requires the cleanup diagnostic.
    expect_result_uncertainty(t, prefix + `(if (!= err nil) "" copy)))
(defn describe [input: string] -> [doc: Data, label: string]
  (if (= input "") (return 'nil "") (return [input] (duplicate input))))
(defn use [input: string] -> int
  (let [[doc label] (describe input)] (count label)))`, "describe", true)
}

@(test)
deferred_inputs_supply_lengths_to_fresh_allocations :: proc(t: ^testing.T) {
    source := `(package main)
(defn bytes [] -> [dynamic]byte
  (let [a (make [dynamic]byte 3) :defer
        b (make [dynamic]byte (len a))]
    b))
(defn copied [] -> [dynamic]byte
  (let [xs (make [dynamic]byte 3) :defer
        data (make [dynamic]byte (len xs))
        item xs[0]]
    (set! data[0] item)
    data))
(defn fresh [] -> [dynamic]byte
  (let [xs (make [dynamic]byte 3) :defer
        n (count xs)]
    (make [dynamic]byte n (cap xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect(t, strings.contains(result.output, "b := make([dynamic]byte, len(a))"))
    testing.expect_value(t, strings.count(result.output, "defer delete(a)"), 1)
    testing.expect(t, strings.contains(result.output, "return b"))
    testing.expect(t, strings.contains(result.output, "make([dynamic]byte, n, cap(xs))"))
}

@(test)
explicit_return_checks_deferred_inputs_by_slot :: proc(t: ^testing.T) {
    source := `(package main)
(defn sizes [] -> [a: int b: int]
  (let [m (make (map int bool)) :defer]
    (return (len m) 0)))
(defn mixed [keep: []int] -> [a: int b: []int]
  (let [xs (make [dynamic]int 3) :defer]
    (return xs[0] keep)))
(defn reversed [keep: []int] -> [a: []int b: int]
  (let [xs (make [dynamic]int 3) :defer]
    (return keep xs[0])))`

    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "defer delete(m)"), 1)
    testing.expect(t, strings.contains(output, "return len(m), 0"))
    testing.expect_value(t, strings.count(output, "defer delete(xs)"), 2)
}

@(test)
deferred_measurements_do_not_hide_borrowed_storage :: proc(t: ^testing.T) {
    for sample in ([]string{
        `(defn bad [] -> []byte
  (let [xs (make [dynamic]byte 3) :defer]
    xs[:(len xs)]))`,
        `(defn len [xs: [dynamic]byte] -> []byte xs[:])
(defn bad [] -> []byte
  (let [xs (make [dynamic]byte 3) :defer] (len xs)))`,
        `(defn view [xs: [dynamic]byte] -> []byte xs[:])
(defn bad [] -> []byte
  (let [len view xs (make [dynamic]byte 3) :defer] (len xs)))`,
        `(odin "cap :: proc(xs: [dynamic]byte) -> []byte { return xs[:] }")
(defn bad [] -> []byte
  (let [xs (make [dynamic]byte 3) :defer] (cap xs)))`,
        `(defn bad [] -> [length: int view: []byte]
  (let [xs (make [dynamic]byte 3) :defer v xs[:]]
    (return (len xs) v)))`,
        `(defn bad [] -> [view: []byte length: int]
  (let [xs (make [dynamic]byte 3) :defer]
    (return xs[:] (len xs))))`,
        `(defn pair [xs: [dynamic]byte] -> [length: int view: []byte]
  (return (len xs) xs[:]))
(defn bad [] -> [length: int view: []byte]
  (let [xs (make [dynamic]byte 3) :defer] (return (pair xs))))`,
        `(defn bad [] -> [dynamic][]byte
  (let [xs (make [dynamic]byte 3) :defer
        view xs[:]
        out (make [dynamic][]byte 1)]
    (when true (set! out[0] view))
    out))`,
        `(defn bad [] -> [dynamic][]byte
  (let [xs (make [dynamic]byte 3) :defer
        out (make [dynamic][]byte (len xs))]
    (set! out[0] xs[:])
    out))`,
        `(defn bad [] -> [dynamic][]byte
  (let [xs (make [dynamic]byte 3) :defer
        out (make [dynamic][]byte 0)]
    (append (mut out) xs[:])
    out))`,
    }) {
        source := strings.concatenate({"(package main)\n", sample})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "returned value depends on `xs`"),
                        "%s got %s", sample, err.message)
    }
}

@(test)
deferred_inputs_allow_enum_and_scalar_aliases :: proc(t: ^testing.T) {
    source := `(package main)
(defenum Code [Ready Corrupt])
(def Status Code)
(def Read-Status Status)
(def Size int)
(defstruct Header [code: Status])
(defn inspect [data: []byte] -> Status (if (= (len data) 0) .Corrupt .Ready))
(defn read [] -> Status
  (let [data (make []byte 160) :defer
        result: Status (if (= (len data) 0) .Corrupt (inspect data))]
    result))
(defn sizes [] -> [status: Read-Status n: Size]
  (let [data (make []byte 16) :defer]
    (return (inspect data) (int data[0]))))
(defn header [] -> Header
  (let [data (make []byte 1) :defer] (Header (inspect data))))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.count(result.output, "defer delete(data)"), 3)
    testing.expect(t, strings.contains(result.output, "read :: proc() -> Status"))
    testing.expect(t, strings.contains(result.output, "return result"))
}

@(test)
deferred_aliases_do_not_hide_borrowed_storage :: proc(t: ^testing.T) {
    for sample in ([]string{
        `(def View []Status)
(def Alias View)
(defn bad [] -> Alias (let [data (make []Status 1) :defer] data))`,
        `(def Address ^Status)
(defn bad [] -> Address (let [data (make []Status 1) :defer] (addr data[0])))`,
        `(defn bad [] -> [^]Status (let [data (make []Status 1) :defer] (raw-data data)))`,
        `(defstruct Result [code: Status bytes: []byte])
(defn bad [] -> Result (let [data (make []byte 1) :defer] (Result .Ready data)))`,
        `(def View []byte)
(defn bad [] -> [code: Status bytes: View]
  (let [data (make []byte 1) :defer] (return .Ready data)))`,
        `(defn bad [view: (fn [x: []byte] -> $Status)] -> Status
  (let [data (make []byte 1) :defer] (view data)))`,
        `(defn bad [$Status: typeid] -> Status
  (let [data (make []byte 1) :defer] (Status data)))`,
        `(def A B) (def B A)
(defn bad [] -> A (let [data (make []byte 1) :defer] data))`,
    }) {
        source := strings.concatenate({"(package main) (defenum Code [Ready Corrupt]) (def Status Code)\n", sample})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "returned value depends on `data`"),
                        "%s got %s", sample, err.message)
    }
}
