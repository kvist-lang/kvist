package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
deferred_record_per_field_sources :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Report [text: string converted: int])
(defn migrate [text: string ops: ^[dynamic]int] -> Report
  (append ops 1)
  (Report text 1))
(defn install [text: string] -> Report
  (let [ops (make [dynamic]int) :defer
        report (migrate text (addr ops))]
    report))
(defn convert [text: string ops: ^[dynamic]byte] -> Report
  (append ops 1)
  (return (Report :converted 1 :text text)))
(defn preview [text: string] -> Report
  (let [ops (make [dynamic]byte) :defer]
    (return (convert :ops (addr ops) :text text))))`
    out, err, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(out, "defer delete(ops)"), 2)
    testing.expect(t, strings.contains(out, "return report"), out)
}

@(test)
deferred_record_keeps_uncertain_dependencies :: proc(t: ^testing.T) {
    header :: `(package main)
(defstruct Report [text: string converted: int])
(defn inspect [ops: ^[dynamic]byte] -> string "test")
(defn migrate [text: string ops: ^[dynamic]byte] -> Report
  (append ops 1)
  `
    caller :: `)
(defn install [text: string] -> Report
  (let [ops (make [dynamic]byte) :defer
        report (migrate text (addr ops))]
    report))`
    for body in ([]string{
        "(Report (string ops^[:]) 1)",
        "(Report (inspect ops) 1)",
        "(when (= (len ops^) 1) (return (Report (string ops^[:]) 0))) (Report text 1)",
        "(if (= (len ops^) 1) (Report text 1) (Report (string ops^[:]) 2))",
        "(let [out (Report text 1)] (set! out.text (string ops^[:])) out)",
        "(let [text (string ops^[:])] (Report text 1))",
    }) {
        source := strings.concatenate({header, body, caller})
        defer delete(source)
        check_deferred_record_rejection(t, source, "ops")
    }
    check_deferred_record_rejection(t, `(package main)
(defstruct Report [text: string buffer: ^[dynamic]byte])
(defn migrate [text: string ops: ^[dynamic]byte] -> Report (Report text ops)` + caller, "ops")
    check_deferred_record_rejection(t, `(package main)
(defstruct Report [text: string :default "none" converted: int])
(defn migrate [text: string ops: ^[dynamic]byte] -> Report (Report :converted 1)` + caller, "ops")
    check_deferred_record_rejection(t, `(package main)
(defstruct Report [text: string converted: int])
(defn migrate [text: string ops: ^[dynamic]byte label: string :default "none"] -> Report (Report label 1)` + caller, "ops")
    check_deferred_record_rejection(t, header + `(Report text 1))
(defn install [text: string hit: bool] -> Report
  (let [ops (make [dynamic]byte) :defer selected text]
    (when hit (set! selected (string ops[:])))
    (migrate selected (addr ops))))`, "ops")
    check_deferred_record_rejection(t, `(package main)
(import strings "core:strings")
(defstruct Report [text: string converted: int])
(defn migrate [text: string ops: ^[dynamic]byte] -> Report (Report text 1))
(defn install [text: string] -> Report
  (let [label (strings.clone text) :defer ops (make [dynamic]byte) :defer
        report (migrate label (addr ops))]
    report))`, "label")
}

check_deferred_record_rejection :: proc(t: ^testing.T, source, owner: string) {
    out, err, ok := kvist.compile_source(source)
    defer delete(out)
    defer kvist.compile_error_delete(&err)
    testing.expectf(t, !ok && strings.contains(err.message, "returned value depends on") &&
        strings.contains(err.message, owner), "%s: %s", source, err.message)
}
