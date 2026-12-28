package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

nested_cleanup_fixture :: `(package main)
(defn release [groups: (dynamic (dynamic $T))]
  (for [group groups] (delete group))
  (delete groups))
(defn owned [] -> (dynamic (dynamic int))
  (experimental-result-cleanup release)
  (let [out (make (dynamic (dynamic int)))]
    (append &out ([dynamic]int [7 8]))
    out))
`

@(test)
nested_cleanup_follows_producers_and_preserves_explicit_release :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: nested_cleanup_fixture + `
(defn wrap [flag: bool] -> (dynamic (dynamic int))
  (when flag (return (owned)))
  (let [rows (owned)] rows))
(defn shallow [] -> (dynamic (dynamic int)) (make (dynamic (dynamic int))))
(defn consume [] -> int
  (let [a (wrap true)
        b (owned) :defer-with release
        c (shallow)]
    (+ (len a) (+ (len b) (len c)))))`
    out, err, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(out, "release(kvist_place^)"), 1)
    testing.expect_value(t, strings.count(out, "delete(kvist_place^)"), 1)
    testing.expect_value(t, strings.count(out, "defer release(b)"), 1)
    testing.expect(t, !strings.contains(out, "experimental_result_cleanup"))
}

@(test)
nested_cleanup_rejects_bad_producers_and_escaping_storage :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{body, diagnostic: string}{
        {`(defn bad [] -> int (experimental-result-cleanup release) 3)`, "nested dynamic array result"},
        {`(defn bad [x: (dynamic (dynamic int))] -> (dynamic (dynamic int))
              (experimental-result-cleanup release) x)`, "owned outer array"},
        {`(defn bad [] -> (dynamic (dynamic int))
              (experimental-result-cleanup missing) (make (dynamic (dynamic int))))`, "destructor must accept"},
        {`(defn wrong [groups: (dynamic (dynamic bool))] (delete groups))
          (defn bad [] -> (dynamic (dynamic int))
              (experimental-result-cleanup wrong) (make (dynamic (dynamic int))))`, "must match"},
        {`(defn identity-row [row: [dynamic]int] -> [dynamic]int row)
          (defn bad [] -> (dynamic (dynamic int)) (let [rows (owned)] (map identity-row rows)))`, "borrow from an owned group"},
        {`(defn borrow-row [rows: (dynamic (dynamic int))] -> [dynamic]int rows[0])
          (defn bad [] -> [dynamic]int (let [rows (owned) x (borrow-row rows)] x))`, "borrow from an owned group"},
        {`(defn bad [] -> [dynamic]int (let [rows (owned)] rows[0]))`, "borrow from an owned group"},
        {`(defn bad [] -> [dynamic]int (let [rows (owned) first rows[0]] first))`, "borrow from an owned group"},
        {`(defn bad [] -> [dynamic]int (let [rows (owned)] (let [rows rows[0]] rows)))`, "borrow from an owned group"},
        {`(defn bad [] -> [dynamic]int (let [rows (owned)] (for [rows rows] (return rows)) nil))`, "borrow from an owned group"},
        {`(defn bad [] (let [rows (owned)] (let [row rows[0] :defer] (println row))))`, "cannot separately clean up"},
        {`(defn bad [row: [dynamic]int] (let [rows (owned)] (set! rows[0] row)))`, "cannot replace or resize"},
        {`(defn bad [row: [dynamic]int] (let [rows (owned)] (append &rows row)))`, "cannot replace or resize"},
        {`(defn bad [] (let [rows (owned)] (delete rows[0])))`, "cannot delete storage"},
        {`(defn bad [] (let [rows (owned) :defer] (println rows)))`, "producer's destructor"},
        {`(defn other [groups: (dynamic (dynamic int))] (release groups))
          (defn second [] -> (dynamic (dynamic int))
              (experimental-result-cleanup other) (make (dynamic (dynamic int))))
          (defn bad [flag: bool] -> (dynamic (dynamic int))
              (if flag (owned) (second)))`, "same cleanup"},
    }) {
        source := strings.concatenate({nested_cleanup_fixture, sample.body})
        defer delete(source)
        out, err, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, sample.diagnostic), "%s: %s", sample.body, err.message)
    }
}

@(test)
nested_cleanup_does_not_reserve_an_ordinary_name_in_stock :: proc(t: ^testing.T) {
    when kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: `(package main)
(defn experimental-result-cleanup [n: int] -> int n)
(defn invoke [] -> int (experimental-result-cleanup 7))`
    out, err, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&err)
    if testing.expect(t, ok, err.message) {
        testing.expect(t, strings.contains(out, "return experimental_result_cleanup(7)"))
    }
}

@(test)
lifetimes_explains_nested_return_slots :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source :: nested_cleanup_fixture + `
(defn checked [valid?: bool] -> [rows: (dynamic (dynamic int)) ok: bool]
  (return (owned) valid?))
(defn shallow [] -> (dynamic (dynamic int)) (make (dynamic (dynamic int))))`
    info, err, ok := kvist.lifetimes_source(source)
    defer delete(info)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(info, " cleanup: "), 2)
    testing.expect(t, strings.contains(info, "result cleanup: release\n"), info)
    testing.expect(t, strings.contains(info, "result rows cleanup: release\n"), info)
}
