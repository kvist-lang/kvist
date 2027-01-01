package tests

import kvist "../src/odin/kvist"
import "core:testing"

// Compile only. Returning a view into the local Data value would leave
// its caller with a dangling string.
@(test)
collection_item_borrows_follow_named_results :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import data "kvist:data")
(defn numbered [xs: (coll.Reducible $Source $Entry)] -> [n: int entry: Entry]
  (let [[item _] (coll.first xs)] (return 1 item)))
(defn choose [xs: (coll.Reducible $Left $X) ys: (coll.Reducible $Right $Y)] -> [a: X b: Y]
  (let [[x _] (coll.first xs) [y _] (coll.first ys)] (return x y)))
(defn demo [] -> string
  (let [owner (data.from-string "Ada")
        names ([]string [(data.string owner)])
        labels ([]string ["stable"])
        `
    for example in ([]struct {body: string, escapes: bool}{
        {`] (get names 0)))`, true},
        {`] (nth names 0)))`, true},
        {`] (coll.first-item names)))`, true},
        {`[x _] (coll.single names)] x))`, true},
        {`typed: []string [(data.string owner)] [x _] (coll.single typed)] x))`, true},
        {`fixed ([1]string [(data.string owner)])] fixed[0]))`, true},
        {`[x _] (first names)] x))`, true},
        {`[_ x] (numbered names)] x))`, true},
        {`copy names[:] [x _] (last copy)] x))`, true},
        {`] (or-else (first names) "none")))`, true},
        {`[x _] (coll.single ([]string [(data.string owner)]))] x))`, true},
        {`[a b] (choose labels names)] b))`, true},
        {`[a b] (choose labels names)] a))`, false},
        {`[item status] (coll.single names)] (if (= status .One) "one" "other")))`, false},
        {`] (set! names labels) (get names 0)))`, false},
        {`[x _] (coll.single labels)] x))`, false},
        {`] (let [names labels [x _] (coll.single names)] x)))`, false},
    }) {
        check_reduction_borrow(t, prefix, example.body, "owner" if example.escapes else "")
    }
}

@(test)
collection_item_slots_protect_cursor_views :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(defstruct Log [events: []byte metadata: []byte])
(defstruct Scan [bytes: []byte])
(defn read [scan: ^Scan] -> [item: []byte ok: bool]
  (return scan.bytes true))
(defiter entries [log: Log] -> Scan :yield []byte
  :next read
  (Scan log.events))
(coll.reducible-from entries)
(defn indexed [xs: (coll.Reducible $C $T)] -> [index: int value: T]
  (let [[item _] (coll.first xs)] (return 0 item)))
(defn demo [input: Log] -> []byte
  (let [log input `
    check_reduction_borrow(t, prefix, `[x _] (coll.single log)] (defer (delete log.events)) x))`, "log.events")
    check_reduction_borrow(t, prefix, `[_ x] (indexed log)] (defer (delete log.events)) x))`, "log.events")
    check_reduction_borrow(t, prefix, `[x _] (coll.single log)] (defer (delete log.metadata)) x))`, "")
}

@(test)
collection_item_slots_reject_scratch_storage :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defenum Status [Missing Present])
(defn locate [xs: (coll.Reducible $C $T)] -> [status: Status found: T]
  (let [[value ok] (coll.first xs)] (return (if ok .Present .Missing) value)))
`
    check_scratch_contract(t, prefix, `(defn test [] -> []int (let [[_ x] (locate (Scratch 1))] x))`, true)
    check_scratch_contract(t, prefix, `(defn test [] -> []int (let [[x _] (coll.single (Scratch 1))] x))`, true)
    check_scratch_contract(t, prefix, `(defn test [src: [][]int] -> []int (let [[_ x] (locate src)] x))`, false)
}

@(test)
callback_result_slots_follow_only_the_selected_view :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: `(package main)
(import coll "kvist:coll")
(import data "kvist:data")
(defn left [x: string] -> [k: string v: string] (return x "stable"))
(defn right [x: string] -> [k: string v: string] (return "stable" x))
(defn key [a: string k: string v: string] -> [next: string done?: bool] (return k (= v "")))
(defn value [a: string k: string v: string] -> [next: string done?: bool] (return v (= k "")))
(defn demo [] -> string
  (let [owner (data.from-string "Ada")
        labels ([]string [(data.string owner)])]
    `
    check_reduction_borrow(t, prefix, `(coll.keyed left key "" labels)))`, "owner")
    check_reduction_borrow(t, prefix, `(coll.keyed left value "" labels)))`, "")
    check_reduction_borrow(t, prefix, `(coll.keyed right key "" labels)))`, "")
    check_reduction_borrow(t, prefix, `(coll.keyed right value "" labels)))`, "owner")
    check_reduction_borrow(t, prefix, `(coll.keyed left value (data.string owner) (zero []string))))`, "owner")
}

@(test)
callback_result_slots_reject_scratch_views_in_user_libraries :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: scratch_adapter + `
(defn route [$split: (fn [x: T] -> [a: $X b: $Y c: $Z])
             $select: (fn [x: X y: Y z: Z] -> $U)
             xs: (coll.Reducible $C $T)] -> [dynamic]U
  (coll.collect (fn [x: T] -> U
                  (let [[a b c] (split x)] (select a b c))) xs))
(defn parts [x: []int] -> [n: int empty: []int item: []int]
  (return (len x) (zero []int) x))
(defn safe [n: int empty: []int item: []int] -> []int empty)
(defn unsafe [n: int empty: []int item: []int] -> []int item)
`
    check_scratch_contract(t, prefix, `(defn test [] -> [dynamic][]int (route parts unsafe (Scratch 1)))`, true)
    check_scratch_contract(t, prefix, `(defn test [] -> [dynamic][]int (route parts safe (Scratch 1)))`, false)
}
