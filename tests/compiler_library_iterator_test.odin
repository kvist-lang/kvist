package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

library_cursor_fixture :: open_step_fixture + `
(defstruct Cursor [slot: [1]int])
(defn pull [src: ^Cursor] -> [x: []int ok?: bool] (return src.slot[:] true))
(defn dispose [src: ^Cursor] (set! src.slot[0] 0))
(defiter views [] -> Cursor :yield []int :next pull :dispose dispose (zero Cursor))
(defn snapshot [x: []int] -> int x[0])
`

@(test)
library_iterator_streams_borrowed_items :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    src :: library_cursor_fixture + `
(defn run [] -> int (transduce (comp (map snapshot) (pass 1) (take 1)) + 0 (views)))`
    output, err, ok := kvist.compile_source(src)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for token in ([]string{":= views()", "defer dispose(&kvist_source)", ":= pull(&kvist_source)", "defer close("}) {
        testing.expect_value(t, strings.count(output, token), 1)
    }
    testing.expect(t, !strings.contains(output, "[dynamic]"), "a cursor reduction must not materialize the input")
}

@(test)
library_iterator_diagnoses_invalid_stages_and_stores :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    for sample in ([]struct{body, message, place: string}{
        {`(defn bad [] -> int (transduce (pass 1) + 0 (views)))`, "expects int but pipeline produces []int", ""},
        {`(defn bad [] -> int (transduce (pass 1) + 0 (views 1)))`, "expects 0 arguments", ""},
        {`(defn bad [] -> [dynamic]bool
             (into [dynamic]bool (comp (map snapshot) (pass 1)) (views)))`, "pipeline produces int", ""},
        {`(defstruct Sink [saved: []int])
          (defn bad [s: ^Sink] -> int
            (transduce (comp (map (fn [x: []int] -> int (set! s.saved x) x[0])) (pass 1)) + 0 (views)))`,
            "borrowed reduction item", "s.saved"},
        {`(defiter scratch [] -> Cursor :yield []int :next pull (zero Cursor))
          (defn bad [out: ^[dynamic][]int] -> int
            (transduce (comp (filter (fn [x: []int] -> bool (append out x) true))
                             (map snapshot) (pass 1)) + 0 (scratch)))`,
            "borrowed reduction item", "out"},
    }) {
        src := strings.concatenate({library_cursor_fixture, sample.body})
        defer delete(src)
        output, err, ok := kvist.compile_source(src)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, sample.body) { continue }
        testing.expect(t, strings.contains(err.message, sample.message), err.message)
        if sample.place != "" { testing.expect_value(t, src[err.span.start:err.span.end], sample.place) }
    }
}
