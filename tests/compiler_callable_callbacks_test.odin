package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

CALLABLE_CALLBACKS :: `(package attributes)
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type Callable])
(defstruct User [amount: int active: bool])
(defstruct Number [key: string])
(defstruct Predicate [key: string])
(defstruct Optional [key: string])
(defstruct Text [key: string])
(defenum Status [Ok Missing])
(def amount (Number "user/amount"))
(def active? (Predicate "user/active"))
(def present (Optional "user/present"))
(def email (Text "user/email"))
(defn- read-amount [attr: Number user: User] -> int user.amount)
(defn- enabled? [attr: Predicate user: User] -> bool user.active)
(defn- read-present [attr: Optional user: User] -> [n: int found: bool]
  (return user.amount user.active))
(defn- read-email [attr: Text user: User] -> [value: string status: Status]
  (return "" .Missing))
(extend-type Number Callable (invoke read-amount))
(extend-type Predicate Callable (invoke enabled?))
(extend-type Optional Callable (invoke read-present))
(extend-type Text Callable (invoke read-email))
`

@(test)
callable_package_constants_as_unary_callbacks :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-callable-callbacks-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/attrs", dir)) == nil) { return }
    main := fmt.tprintf("%s/main.kvist", dir)
    attrs := fmt.tprintf("%s/attrs/attrs.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(attrs, CALLABLE_CALLBACKS) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import u "./attrs")
(def selected (comp (filter u.active?) (map u.amount)))
(def kept (keep u.present))
(defn label [attr: u.Number] -> int (len attr.key))
(defn read-one [f: (fn [x: u.User] -> int) user: u.User] -> int (f user))
(defn apply-one [$f: (fn [x: u.User] -> int) user: u.User] -> int (f user))
(defn check-email [f: (fn [x: u.User] -> [text: string state: u.Status]) user: u.User] -> bool
  (let [[_ state] (f user)] (= state .Missing)))
(defn report [users: []u.User]
  (let [values (map u.amount users)
        active (filter u.active? users)
        totals (into [dynamic]int selected users)
        amounts (into [dynamic]int kept users)]
    (println amounts (transduce (keep u.present) + 0 users))
    (println values active totals (transduce selected + 0 users))
    (println (check-email u.email users[0]))
    (println (label u.amount) (read-one u.amount users[0]) (apply-one u.amount users[1]))))`) == nil)
    code, issue, ok := kvist.compile_path(main)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(code, "u__present__kvist_invoke(kvist_item)"), 2)
    for fragment in ([]string{
        "(u__amount__kvist_invoke, users)", "(u__active_p__kvist_invoke, users)",
        "u__active_p__kvist_invoke(kvist_item)", "u__amount__kvist_invoke(kvist_item)",
        "check_email(u__email__kvist_invoke,", "label(u__amount)", "read_one(u__amount__kvist_invoke,", "apply_one(u__amount__kvist_invoke,",
    }) {
        testing.expect(t, strings.contains(code, fragment), fragment)
    }
}

@(test)
callable_callbacks_require_matching_input_and_result :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    for sample in ([]struct{expr, label, expected: string}{
        {"(transduce (keep email) + 0 users)", "email", "must return [value: T ok: bool]"},
        {"(into [dynamic]int (keep amount) users)", "amount", "must return [value: T ok: bool]"},
        {"(transduce (keep present) + 0 ([]int [1]))", "present", "expects User, got int"},
        {"(map email users)", "email", "handle the status"},
        {"(filter email users)", "email", "handle the status"},
        {"(into [dynamic]string (map email) users)", "email", "handle the status"},
        {"(read-one email users[0])", "email", "handle the status"},
        {"(wrong-status email users[0])", "email", "matching concrete result types"},
        {"(map amount ([]int [1]))", "amount", "expects User, got int"},
        {"(filter amount users)", "amount", "must return bool, got int"},
        {"(read-one active? users[0])", "active?", "must return int, got bool"},
    }) {
        source := strings.concatenate({CALLABLE_CALLBACKS,
            `(defn read-one [f: (fn [x: User] -> int) user: User] -> int (f user))
(defn wrong-status [f: (fn [x: User] -> [text: string state: bool]) user: User] -> bool
  (let [[_ state] (f user)] state))
(defn bad [users: []User] (let [v `, sample.expr, "] (println v)))"})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, !ok && strings.contains(issue.message, sample.expected), "%s: %s", sample.expr, issue.message) { continue }
        testing.expect_value(t, source[issue.span.start:issue.span.end], sample.label)
    }
}

@(test)
callable_callback_shadowing_respects_saved_rule :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    source :: CALLABLE_CALLBACKS + `
(def saved (map amount))
(defn read-one [f: (fn [x: User] -> int) user: User] -> int (f user))
(defn apply [amount: (fn [x: User] -> int) users: []User] -> int
  (+ (read-one amount users[0]) (transduce saved + 0 users)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(code, "read_one(amount,"))
    testing.expect(t, strings.contains(code, "amount__kvist_invoke(kvist_item)"))
}

@(test)
callable_keep_preserves_reader_ownership :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    for sample in ([]struct{body: string, deletes: int}{
        {"(return (make [dynamic]int 3) (> (len xs) 0))", 1},
        {"(return xs true)", 0},
        {"(delete xs) (return (make [dynamic]int 3) true)", -1},
    }) {
        source := fmt.tprintf(`(package main)
(import "kvist:protocols" :refer [extend-type Callable])
(defstruct Field [])
(def row (Field))
(defn read-row [field: Field xs: [dynamic]int] -> [value: [dynamic]int present: bool]
  %s)
(extend-type Field Callable (invoke read-row))
(defn run [rows: [][dynamic]int] -> [dynamic][dynamic]int
  (into [dynamic][dynamic]int (keep row) rows))`, sample.body)
        code, issue, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&issue)
        if sample.deletes < 0 {
            testing.expect(t, !ok && strings.contains(issue.message, "callback inputs are borrowed"), issue.message)
        } else if testing.expect(t, ok, issue.message) {
            testing.expect_value(t, strings.count(code, "delete(kvist_xform_"), sample.deletes)
        }
    }
}

@(test)
saved_callable_keep_rechecks_reader_after_import_edit :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    dir, err := os.make_directory_temp("", "kvist-callable-keep-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    if !testing.expect(t, os.make_directory(cache) == nil) { return }
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/attrs", dir)) == nil) { return }
    source :: `(package main)
(import a "./attrs")
(def selected (keep a.row))
(defn run [rows: [][dynamic]int] -> [dynamic][dynamic]int
  (into [dynamic][dynamic]int selected rows))`
    if !testing.expect(t, os.write_entire_file_from_string(path, source) == nil) { return }
    for fresh, i in ([]bool{true, true, false, true}) {
        code := fmt.tprintf(`(package attrs)
(import "kvist:protocols" :refer [extend-type Callable])
(defstruct Field [])
(def row (Field))
(defn- read-row [field: Field xs: [dynamic]int] -> [value: [dynamic]int ok: bool]
  (return %s (> (len xs) 0)))
(extend-type Field Callable (invoke read-row))`, fresh ? "(make [dynamic]int 3)" : "xs")
        testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/attrs/attrs.kvist", dir), code) == nil)
        graph, issue, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        if i == 1 { testing.expect(t, graph.packages_reused >= 2) }
        testing.expectf(t, strings.count(graph.root.output, "delete(kvist_xform_") == (fresh ? 1 : 0),
                        "step %d: %s", i, graph.root.output)
    }
}

@(test)
callable_keep_cannot_retain_scratch_storage :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS || !kvist.STATIC_PROTOCOLS { return }
    source :: scratch_adapter + `
(defstruct Field [])
(def row (Field))
(defn read-row [field: Field xs: []int] -> [value: []int ok: bool]
  (return xs true))
(extend-type Field Callable (invoke read-row))
(def selected (keep row))
(defn bad [] -> [dynamic][]int (into [dynamic][]int selected (Scratch 3)))`
    code, issue, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "borrowed reduction item"), issue.message)
}

@(test)
callable_readers_bind_all_mapping_results :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    // A library's callback can bind independent result types. Preserve
    // the enum status just as a presence flag is preserved by coll.some.
    prefix :: CALLABLE_CALLBACKS + `
(defn read-head [$f: (fn [x: T] -> [v: $V status: $S]) xs: (coll.Reducible $C $T)] -> [v: V status: S]
  (let [[row found] (coll.first xs)]
    (when (not found) (panic "empty report"))
    (f row)))
`
    code, issue, ok := kvist.compile_source(prefix + `
(defn inspect [users: []User]
  (let [[text status] (read-head email users)
        [amount known] (coll.some present users)]
    (println text status amount known)))`)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for expected in ([]string{"(v: string, status: Status)", "(email__kvist_invoke, users)", "(present__kvist_invoke, users)"}) {
        testing.expect(t, strings.contains(code, expected), code)
    }
    for sample in ([][3]string{
        {"amount users", "amount", "returns one value"},
        {"email users", "email", "matching concrete result types"},
        {"present ([]int [1])", "present", "expects User, got int"},
    }) {
        source := fmt.tprintf("%s(defn invalid [users: []User] (let [[v ok] (coll.some %s)] (println v ok)))", prefix, sample[0])
        out, err, accepted := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !accepted && strings.contains(err.message, sample[2]), err.message) { continue }
        testing.expect_value(t, source[err.span.start:err.span.end], sample[1])
    }
}

@(test)
local_callable_callbacks_respect_signatures_and_borrowing :: proc(t: ^testing.T) {
    when !kvist.STATIC_PROTOCOLS { return }
    prefix :: `(package main)
(import "kvist:protocols" :refer [extend-type Callable])
(import coll "kvist:coll")
(defstruct Lookup [limit: int])
(defn fetch [db: Lookup id: int] -> [value: int found: bool]
  (return id (< id db.limit)))
(extend-type Lookup Callable (invoke fetch))
`
    for sample in ([][2]string{
        {`(transduce (keep bills) + 0 ([]string ["x"]))`, "callback bills parameter 1 must be string, got int"},
        {`(coll.some bills ([]string ["x"]))`, "callback bills expects int, got string"},
        {`(transduce (map bills) + 0 ([]int [1]))`, "bills returns multiple values"},
        {`(let [fetch 1] (transduce (keep bills) + 0 ([]int [1])))`, "shadows the Callable implementation"},
    }) {
        source := fmt.tprintf("%s(defn main [] (let [bills (Lookup 3)] (println %s)))", prefix, sample[0])
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, !ok && strings.contains(issue.message, sample[1]), issue.message) { continue }
        testing.expect_value(t, source[issue.span.start:issue.span.end], "bills")
    }

    // A function taking the receiver by value owns its own call syntax.
    code, issue, ok := kvist.compile_source(prefix + `
(defn keep [db: Lookup] -> int db.limit)
(defn main [] (let [bills (Lookup 3)] (println (keep bills))))`)
    defer delete(code)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, ok && strings.contains(code, "keep(bills)"), issue.message)

    invalid, failure, valid := kvist.compile_source(`(package main)
(import "kvist:protocols" :refer [extend-type Callable])
(defstruct Reader [])
(defn consume [r: Reader row: [dynamic]int] -> [v: int ok: bool]
  (delete row) (return 1 true))
(extend-type Reader Callable (invoke consume))
(defn run [rows: [][dynamic]int] -> int
  (let [reader (Reader)] (transduce (keep reader) + 0 rows)))`)
    defer delete(invalid)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, !valid && strings.contains(failure.message, "callback inputs are borrowed"), failure.message)
}
