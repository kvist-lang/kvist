package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
temporary_split_projection_releases_only_the_descriptor_array :: proc(t: ^testing.T) {
    source := `(package main)
(import text "core:strings")
(defn segment [s: string, i: u8] -> string (get (text.split s ":") i))
(defn numbered [s: string] -> string (get (text.split-n s ":" 2) 1))
(defn line [s: string] -> string (get (text.split-lines s) 0))
(defn after [s: string] -> string (get (text.split-lines-after s) 0))
(defn delimiter [s: string] -> string
  (let [sep (text.clone ":") :defer]
    (get (text.split s sep) 0)))
(defn manual [s: string] -> string (get (text.split s ":" context.allocator) 0))
(defn nested [s: string] -> int (len (get (text.split (text.clone s) ":") 0)))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok { defer delete(err.message); testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    testing.expect_value(t, strings.count(output, "kvist_split_part(text.split"), 5)
    testing.expect_value(t, strings.count(output, "defer kvist_runtime.delete(parts, allocator)"), 1)
    testing.expect_value(t, strings.contains(output, "return parts[index]"), true)
    testing.expect_value(t, strings.contains(output, `return text.split(s, ":", context.allocator)[0]`), true)
    // Both nested allocations were hoisted. No second cleanup at the index.
    testing.expect_value(t, strings.count(output, "defer delete(kvist_thread_"), 2)
}

@(test)
temporary_split_projection_rejects_invalid_views :: proc(t: ^testing.T) {
    cases := [][2]string{
        {`(defn bad [s: string] -> string (get (text.split (text.clone s) ":") 0))`, "owned intermediate"},
        {`(defn bad [s: string] -> string (return (get (text.split (text.clone s) ":") 0)))`, "owned intermediate"},
        {`(defn bad [s: string] -> string
            (let [owner (text.clone s) :defer part (get (text.split owner ":") 0)] part))`, "cleans up"},
        {`(defn bad [s: string] -> ^string (addr (get (text.split s ":") 0)))`, "temporary split element"},
    }
    for test in cases {
        source := fmt.tprintf("(package main)\n(import text \"core:strings\")\n%s", test[0])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer delete(err.message)
        testing.expect_value(t, ok, false)
        if !strings.contains(err.message, test[1]) { testing.expect_value(t, err.message, test[1]) }
    }
}
