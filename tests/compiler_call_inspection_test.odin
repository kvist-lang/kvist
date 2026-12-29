package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
call_inspection_distinguishes_odin_groups_and_specializations :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-call-inspection-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    lib := fmt.tprintf("%s/lib", dir)
    testing.expect(t, os.make_directory_all(lib) == nil)
    support :: `(package lib)
(defn convert-int [x: int] -> int x)
(defn convert-bool [b: bool] -> int (if b 1 0))
(def convert (overload convert-int convert-bool))
(defn via [g: (fn [n: int] -> int) x: int] -> int (g x))`
    source :: `(package main)
(import p "lib")
(defn via [x: int] -> int x)
(defn total [x: int] -> int
  (+ (p.convert x) (p.convert true)))
(defn local [via: (fn [x: int] -> int)] -> int (via 7))
(defn run [x: int] -> int
  (p.via (fn [n: int] -> int (via (+ n x))) x))`
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/members.kvist", lib), support) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    info, issue, ok := kvist.lifetimes_calls_path(main)
    defer delete(info)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(info, "\n"), 5)
    testing.expect(t, strings.contains(info, "\t5\t7\tp.convert\tgroup\tconvert\t"), info)
    testing.expect(t, strings.contains(info, "\t5\t21\tp.convert\tgroup\tconvert\t"), info)
    testing.expect_value(t, strings.count(info, "members.kvist\t4\t6\tp__convert\tresolved by Odin"), 2)
    testing.expect(t, strings.contains(info, "\t8\t4\tp.via\tdirect\tvia\t"), info)
    testing.expect(t, strings.contains(info, "members.kvist\t5\t7\tp__via__kvist_capture_0_1\t"), info)
    // A lexical parameter shadows via on line 6. The free call inside
    // the literal on line 8 still reaches the local declaration.
    testing.expect(t, strings.contains(info, "\t8\t31\tvia\tdirect\tvia\t"), info)
    testing.expect(t, strings.contains(info, "main.kvist\t3\t7\tvia\t"), info)
}

@(test)
call_inspection_agrees_with_emitted_core_implementations :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, err := os.make_directory_temp("", "kvist-call-core-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    source :: `(package main)
(defn odd? [n: int] -> bool (= (% n 2) 1))
(defn keep? [d: Data] -> bool true)
(defn run [xs: []int values: Data] -> int
  (let [a (filter odd? xs) b (filter keep? values)]
    (+ (len a) (count b))))`
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    info, issue, ok := kvist.lifetimes_calls_path(main)
    defer delete(info)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect(t, strings.contains(info, "\t5\t12\tfilter\tselected\tnative-filter\t"), info)
    testing.expect(t, strings.contains(info, "\t5\t31\tfilter\tselected\tfilter\t"), info)
    output, failure, compiled := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, compiled, failure.message) { return }
    lines := strings.split_lines(info)
    defer delete(lines)
    matches := 0
    for line in lines {
        if !strings.contains(line, "\tselected\t") { continue }
        columns := strings.split(line, "\t")
        defer delete(columns)
        if !testing.expect(t, len(columns) == 11, line) { return }
        testing.expect(t, strings.contains(output, fmt.tprintf(":= %s(", columns[9])), line)
        matches += 1
    }
    testing.expect_value(t, matches, 2)
}

@(test)
call_inspection_follows_concrete_protocol_paths :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    dir, err := os.make_directory_temp("", "kvist-call-paths-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    source :: `(package main)
(defstruct Score [n: int])
(defstruct Rank [n: int])
(defn score [x: Score] -> int x.n)
(defn rank [x: Rank] -> int x.n)
(defprotocol Measured (measure [x: $Self] -> int (overload score rank)))
(defn evaluate [x: (Measured $T) n: int] -> int
  (if (= n 0) (measure x) (evaluate x (- n 1))))
(defn relay [x: (Measured $T)] -> int (evaluate x 1))
(defn run [s: Score r: Rank] -> int
  (+ (relay s) (relay r) (relay s)))`
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    info, issue, ok := kvist.lifetimes_calls_path(main)
    defer delete(info)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    // A recursive edge must terminate. Reusing the first specialization
    // must preserve the third call without importing the second's adapter.
    testing.expect_value(t, strings.count(info, "\trelay\timplementation\t"), 3)
    for row in ([]string{"7\trelay\timplementation\tscore", "17\trelay\timplementation\trank", "27\trelay\timplementation\tscore"}) {
        testing.expect(t, strings.contains(info, fmt.tprintf("\t11\t%s\t", row)), info)
    }
    testing.expect_value(t, strings.count(info, "relay -> evaluate -> Measured.measure"), 3)
}

@(test)
missing_protocol_through_a_generic_call_keeps_both_sites :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    dir, err := os.make_directory_temp("", "kvist-call-missing-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    // Direct input requirements propagate while linking. The type of
    // the nested result only becomes available during specialization.
    for input in ([]string{"x", "(choose x)"}) {
        source := fmt.tprintf(`(package main)
(defstruct Score [n: int])
(defn score [x: Score] -> int x.n)
(defprotocol Measured (measure [x: $Self] -> int (overload score)))
(defprotocol Rated (rate [x: $Self] -> int))
(defn choose [x: (Measured $T)] -> T x)
(defn evaluate [x: (Measured $T)] -> int (rate %s))
(defn relay [x: (Measured $T)] -> int (evaluate x))
(defn run [s: Score] -> int (relay s))`, input)
        testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
        output, issue, ok := kvist.compile_path(main)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, !ok && issue.note != nil, issue.message) { continue }
        testing.expect(t, strings.contains(issue.message, "no implementation of rate for Score"), issue.message)
        testing.expect_value(t, issue.span.start, strings.index(source, "(relay s)") + 1)
        testing.expect_value(t, issue.note.message, "relay -> evaluate -> Rated.rate")
        testing.expect_value(t, issue.note.line, 7)
        testing.expect_value(t, issue.note.column, 43)
    }
}

@(test)
call_inspection_identifies_exact_generic_returns :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-forward-inspection-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    source :: `(package main)
(defn pass [native-value: $T] -> T native-value)
(defn other [x: $T] -> T (if true x x))
(defn local [pass: (fn [x: int] -> int)] -> int (pass 3))
(defn items [xs: []int] -> []int (pass :native-value xs))
(defn run [n: int] -> int (pass (other n)))`
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    info, issue, ok := kvist.lifetimes_calls_path(main)
    defer delete(info)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(info, "\tforward\t"), 2)
    testing.expect_value(t, strings.count(info, "\tpass\tdirect\tpass\t"), 2)
    testing.expect(t, strings.contains(info, "\tother\tdirect\tother\t"), info)
    testing.expect(t, strings.contains(info, "\tpass\tresult is argument 1 (xs)\n"), info)
    testing.expect(t, strings.contains(info, "\tpass\tresult is argument 1\n"), info)
}
