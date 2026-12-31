package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
protocol_named_results_select_concrete_members :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defstruct Row [n: int])
(defstruct Bounds [lo: int hi: int])
(defn bounds-of [row: Row] -> [out: Bounds found: bool]
  (return (Bounds row.n (+ row.n 1)) true))
(defprotocol Measured
  (measure [x: $Self] -> [value: Bounds ok: bool] (overload bounds-of)))
(defn via [x: (Measured $T)] -> [b: Bounds accepted: bool] (measure x))
(defn main []
  (let [row (Row 3)
        [a first] (measure row)
        [b second] (via row)]
    (println a.lo b.hi first second)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for part in ([]string{"a, first := bounds_of(row)", "return bounds_of(x)", "b, second := via__kvist_mapping_"}) {
        testing.expect(t, strings.contains(output, part), output)
    }
}

@(test)
protocol_named_results_require_positional_types :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{result, message: string}{
        {"int", "must return 2 named values"},
        {"[v: int]", "must return 2 named values"},
        {"[v: int pass: bool extra: int]", "must return 2 named values"},
        {"[ok: bool value: int]", "result 1 (value) must be int, got bool"},
        {"[v: int pass: int]", "result 2 (ok) must be bool, got int"},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct Row [n: int])
(defn read-row [x: Row] -> %s (return))
(defprotocol Readable (read [x: $Self] -> [value: int ok: bool] (overload read-row)))`, sample.result)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "invalid implementation read_row of read") &&
                          strings.contains(issue.message, sample.message), issue.message)
        testing.expect_value(t, issue.span.start, strings.index(source, "(defn read-row"))
    }
}

@(test)
protocol_named_results_reject_hidden_lifetimes :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    // Even an unused protocol must reject unsupported result storage.
    for ty in ([]string{"Managed", "DataAlias", "string", "^int", "[dynamic]int", "[2]string", "Borrow", "Nested",
                         "Alias", "$T", "Self", "io.Writer", "^io.Error"}) {
        source := fmt.aprintf(`(package main)
(import io "core:io")
(defstruct Borrow [bytes: []byte])
(defstruct Nested [field: Borrow])
(def Alias Borrow)
(defstruct Managed [value: Data])
(def DataAlias Data)
(defprotocol Reader (read [x: $Self] -> [id: int payload: %s ok: bool]))`, ty)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "read result 2 (payload) must be a concrete plain value"),
                       fmt.tprintf("%s: %s", ty, issue.message))
        testing.expect_value(t, issue.span.start, strings.index(source, "[id: int"))
    }
}

@(test)
protocol_result_diagnostics_reference_the_method :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{signature, message: string}{
        {"[x: $Self] -> [only: Data]", "cannot be a lone named Data result"},
        {"[x: $Self] -> [only: []int]", "requires a slice of concrete plain elements in a tuple"},
        {"[x: $Self] -> [v: []Data ok: bool]", "requires a slice of concrete plain elements in a tuple"},
        {"[x: $Self] -> [v: []string ok: bool]", "requires a slice of concrete plain elements in a tuple"},
        {"[x: $Self] -> [v: []int w: []int]", "supports only one native slice result"},
        {"[x: $Self] -> []", "read expects a concrete type or named results"},
        {"[x: $Self] -> [int bool]", "read expects a concrete type or named results"},
        {"[x: $Self] -> [value: int value: bool]", "duplicate result name value in read"},
        {"[x: $Self] -> [value: int status:]", "invalid named results of read"},
        {"[f: (fn [item: $T] -> int) xs: $C] -> [value: int ok: bool]", "read is a callback operation and requires one result"},
    }) {
        source := fmt.aprintf("(package main)\n(defprotocol Reader (read %s))", sample.signature)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.message) &&
                          !strings.contains(issue.message, "defstruct"), issue.message)
    }
}

@(test)
protocol_result_storage_remains_checked_at_each_slot :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for value in ([]string{"r.bytes", "(make []int 3)"}) {
        source := fmt.aprintf(`(package main)
(defstruct Row [bytes: []int])
(defn read-row [r: Row] -> [v: Data bytes: []int pass: bool]
  (return [1] %s true))
(defprotocol Reader
  (read [x: $Self] -> [item: Data payload: []int ok: bool] (overload read-row)))
(defn run [r: Row] (let [[v items valid] (read r)] (println (len items) valid)))`, value)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.contains(output, "defer delete(items)"), value == "(make []int 3)")
    }
}

@(test)
protocol_managed_result_rejects_overwriting_an_output :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for callee in ([]string{"fetch", "forward"}) {
        source := fmt.aprintf(`(package main)
(defstruct Row [value: int])
(defn read-row [r: Row] -> [item: Data pass: bool] (return [r.value] true))
(defprotocol Reader (fetch [x: $Self] -> [payload: Data ok: bool] (overload read-row)))
(defn forward [x: (Reader $T)] -> [v: Data present: bool] (fetch x))
(defn read [r: Row] -> [v: Data ok: bool]
  (let [[v ok] (%s r) :or-return] (return v ok)))`, callee)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, ":or-return cannot forward a managed Data result safely"), issue.message)
    }
}

@(test)
protocol_slice_requires_a_stable_source :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for body in ([]string{
        "(return (make []int 3 context.allocator) true)",
        "(let [xs (make []int 2) :defer] (return xs true))",
        "(if r.ok (return r.items true) (return (make []int 3) false))",
        "(let [xs (make []int 2)] (set! xs r.items) (return xs true))",
        "(let [storage ([2]int [1 2])] (return storage[:] true))",
    }) {
        source := fmt.aprintf(`(package main)
(defstruct Row [items: []int ok: bool])
(defn read-row [r: Row] -> [xs: []int valid: bool] %s)
(defprotocol Reader (read [r: $Self] -> [items: []int ok: bool] (overload read-row)))`, body)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "cannot prove slice ownership"),
                       fmt.tprintf("%s: %s", body, issue.message))
    }
}

@(test)
protocol_slice_boundaries_reject_invalid_cleanup_and_escape :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{body, error: string}{
        {"(let [[xs ok] (read r) :defer] (println ok))", "borrowed protocol slice"},
        {"(let [[xs ok] (read r) ys xs :defer] (println ok))", "borrowed protocol slice"},
        {"(let [[xs ok] (read r) ys xs] (delete ys))", "borrowed protocol slice"},
        {"(let [xs (let [[ys ok] (read r)] ys) :defer] (println xs))", "borrowed protocol slice"},
        {"(let [xs (let [[ys ok] (read r)] ys)] (delete xs))", "borrowed protocol slice"},
        {"-> [xs: []int ok: bool] (let [[xs ok] (read x) :or-return] (return xs ok))", ":or-return cannot overwrite"},
        {"-> [xs: []int ok: bool] (if r.ok (read r) (read x))", "cannot prove slice ownership"},
        {"-> [xs: []int ok: bool] (when r.ok (return (read x))) (read r)", "cannot prove slice ownership"},
        {"-> [xs: []int ok: bool] (let [a ([2]int [1 2]) v (Row a[:] true)] (read v))", "cannot prove slice ownership"},
        {"-> [xs: []int ok: bool] (let [[ys valid] (read x)] (return ys[1:] valid))", "cannot prove slice ownership"},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct Row [items: []int ok: bool])
(defstruct Source [n: int])
(defn borrow [r: Row] -> [v: []int good: bool] (return r.items r.ok))
(defn fresh [x: Source] -> [v: []int good: bool] (return (make []int x.n) true))
(defprotocol Reader (read [x: $Self] -> [items: []int ok: bool] (overload borrow fresh)))
(defn run [r: Row x: Source] %s)`, sample.body)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, sample.error),
                       fmt.tprintf("%s: %s", sample.body, issue.message))
    }
}

@(test)
protocol_slice_forwarders_cannot_duplicate_cleanup :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{receiver, body: string}{
        {"Source", "(let [[buf present] (read s)] (return buf buf present))"},
        {"Source", "(let [[buf present] (read s) alias buf] (return alias buf present))"},
        {"(Chunked $T)", "(let [[buf present] (read s)] (return buf buf present))"},
        {"Source", "(let [[buf present] (read s)] (return nil buf present))"},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct Source [size: int])
(defn allocate [s: Source] -> [buffer: []byte ok: bool]
  (return (make []byte s.size) true))
(defprotocol Chunked (read [s: $Self] -> [items: []byte ok: bool] (overload allocate)))
(defn both [s: %s] -> [x: []byte y: []byte ok: bool]
  %s)
(defn main []
  (let [[a b valid] (both (Source 3))]
    (println (len a) (len b) valid)))`, sample.receiver, sample.body)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "cannot forward a protocol slice alongside another slice"),
                       fmt.tprintf("%s: %s", sample.body, issue.message))
        testing.expect(t, issue.span.start >= strings.index(source, "(defn both"), issue.message)
    }
}

@(test)
ordinary_slice_pair_remains_available :: proc(t: ^testing.T) {
    source :: `(package main)
(defn split [input: []byte n: int] -> [before: []byte after: []byte]
  (return input[:n] input[n:]))
(defn run [input: []byte]
  (let [[a b] (split input 0)] (println (len a) (len b))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, !strings.contains(output, "delete(a)") && !strings.contains(output, "delete(b)"), output)
}

@(test)
protocol_slice_alias_cleanup_follows_the_result_expression :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{body: string, allowed: bool}{
        {"(delete body[:])", false},
        {"(let [bytes body[:1] :defer] (println bytes))", false},
        {"(let [bytes (let [alias body] alias)] (delete bytes))", false},
        {"(let [bytes (if (> k 0) body (zero []byte))] (delete bytes))", false},
        {"(let [bytes (case k 0 (zero []byte) body)] (delete bytes))", false},
        {"(let [bytes (make []byte (len body)) :defer] (discard (copy bytes body)))", true},
        {"(let [bytes (let [body (make []byte 2)] body)] (delete bytes))", true},
    }) {
        source := fmt.aprintf(`(package main)
(defstruct Row [bytes: []byte])
(defn borrow [r: Row k: int] -> [rev: int attrs: Data bytes: []byte ok: bool]
  (return 1 [k] r.bytes true))
(defprotocol Lookup
  (lookup [r: $Self k: int] -> [rev: (result Self) attrs: Data bytes: []byte ok: bool] (overload borrow)))
(defn forward [r: (Lookup $C $V) k: int] -> [rev: V attrs: Data bytes: []byte ok: bool]
  (lookup r k))
(defn run [r: Row k: int] -> [n: int valid: bool]
  (let [[_ _ body] (try (forward r k))]
    %s
    (return (len body) true)))`, sample.body)
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, ok == sample.allowed && (ok || strings.contains(issue.message, "borrowed protocol slice")),
                       fmt.tprintf("%s: %s", sample.body, issue.message))
    }
}

@(test)
reducible_callback_checks_applied_result_against_destination :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import map "kvist:map")
(defn write! [$entry: (fn [item: T] -> (map.entry $K $V))
              dst: (ptr (map K V)) xs: (coll.Reducible $C $T)] -> int
  (coll.reduce-step
    (fn [n: int x: T] -> [next: int done?: bool]
      (let [pair (entry x)]
        (set! (get (deref dst) pair.key) pair.value)
        (return (+ n 1) false)))
    0 xs))
(defn reading [x: int] -> (map.entry bool int)
  ((map.entry bool int) :key (< x 0) :value x))
(defn flag [x: bool] -> (map.entry bool int)
  ((map.entry bool int) :key x :value 0))
(def project (overload reading flag))
`
    for callback in ([]string{"reading", "project"}) {
        for dest in ([]string{"bool int", "int int", "bool bool"}) {
            source := fmt.aprintf(`%s(defn main []
  (let [dst (make (map %s)) :defer]
    (println (write! %s (addr dst) ([]int [1 2])))))`, prefix, dest, callback)
            defer delete(source)
            output, issue, ok := kvist.compile_source(source)
            defer delete(output)
            defer kvist.compile_error_delete(&issue)
            if dest == "bool int" {
                testing.expect(t, ok, issue.message)
                testing.expect(t, strings.contains(output, "(reading, &dst,"), output)
            } else {
                testing.expect(t, !ok, dest)
                testing.expect(t, strings.contains(issue.message, "must return"), issue.message)
                testing.expect(t, strings.contains(issue.message, "entry(bool, int)"), issue.message)
                testing.expect(t, !strings.contains(issue.message, "$"), issue.message)
            }
        }
    }
}
