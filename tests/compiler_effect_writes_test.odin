package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// All versions touch the same map. A visible in-place write is insufficient
// if another use can replace the descriptor, leak the pointer or free it.
@(test)
storage_writes_follow_the_selected_pointer_through_helpers :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for sample in ([]struct{body: string, safe: bool}{
        {"(store :key n :dst p)", true},
        {"(when (> n 0) (store n p))", true},
        {"(if (> n 0) (store n p) (store 0 p))", true},
        {"(store n p) (delete (deref p))", false},
        {"(store n p) (when (> n 0) (set! saved p))", false},
        {"(store n p) (set! (deref p) (make (map int int)))", false},
        {"(store n p) (step p n)", false},
        {"(store n p) (let [alias p] (delete (deref alias)))", false},
        {"(store n p) (when (> n 0) (odin \"delete(p^)\"))", false},
    }) {
        source := storage_pointer_program(sample.body)
        if sample.safe { expect_threaded_owner(t, source, sample.body) }
        else { expect_unproven_storage(t, source, sample.body) }
    }
}

@(test)
storage_writes_check_every_alias_of_a_projected_record :: proc(t: ^testing.T) {
    for sample in ([]struct{call: string, safe: bool}{
        {"(adjust :other spare :selected p)", true},
        {"(adjust p p)", false},
        {"(adjust spare p)", false},
    }) {
        source := fmt.tprintf(`(package main)
(defstruct Badge [text: string position: int])
(defn adjust [selected: ^Badge other: ^Badge]
  (set! selected^.position 2)
  (set! other^.text "other"))
(defn mark [p: ^Badge spare: ^Badge] %s)
(defn number [rows: [dynamic]Badge spare: ^Badge]
  (for [_ i rows] (mark (addr rows[i]) spare)))
(defn emit [name: string] -> [dynamic]Badge
  (let [extra (zero Badge) rows ([dynamic]Badge [(Badge name 0)])]
    (number rows (addr extra))
    rows))
(defn collect [names: []string] -> [dynamic]Badge
  (into [dynamic]Badge (mapcat emit) names))`, sample.call)
        out, issue, ok := kvist.compile_source(source)
        defer delete(out)
        defer kvist.compile_error_delete(&issue)
        if sample.safe {
            testing.expect(t, ok && strings.count(out, "defer delete(kvist_xform_") == 1, issue.message)
        } else {
            testing.expect(t, !ok && strings.contains(issue.message, "mapcat"), issue.message)
        }
    }
}

@(test)
storage_writes_respect_shadowed_static_callbacks :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for declaration in ([]string{
        `(defn apply-update [dst: (ptr (map int int)) n: int] (store n dst))`,
        `(defn by-id [dst: (ptr (map int int)) n: int] (store n dst))
(defn by-flag [dst: (ptr (map int int)) flag: bool] (store 0 dst))
(def apply-update (overload by-id by-flag))`,
    }) {
        extra := fmt.tprintf(`%s
(defn release [dst: (ptr (map int int)) n: int]
  (store n dst)
  (delete (deref dst)))
(defn invoke [p: (ptr (map int int)) n: int $apply-update: (fn [dst: (ptr (map int int)) n: int])]
  (apply-update p n))`, declaration)
        source := storage_pointer_program("(invoke p n release)", extra)
        expect_unproven_storage(t, source, declaration)
    }
}

storage_pointer_program :: proc(body: string, extra := "") -> string {
    return fmt.tprintf(`(package main)
(defvar saved: (ptr (map int int)) nil)
(defn store [key: int dst: (ptr (map int int))]
  (set! (deref dst)[key] 1))
%s
(defn step [p: (ptr (map int int)) n: int] %s)
(defn update! [dst: (ptr (map int int)) n: int] -> (ptr (map int int))
  (step :n n :p dst)
  dst)
(defn build [rows: []int ok: bool] -> [table: (map int int) valid: bool]
  (let [out (make (map int int))]
    (discard (reduce update! (addr out) rows))
    (when (not ok) (delete out) (return nil false))
    (return out true)))
(defn inspect [rows: []int]
  (let [[table _] (build rows true)] (println (len table))))`, extra, body)
}
