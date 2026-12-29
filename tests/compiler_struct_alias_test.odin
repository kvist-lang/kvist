package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
plain_struct_aliases_keep_constructors_and_conversions :: proc(t: ^testing.T) {
    source :: `(package main)
(defstruct Point [x: int y: int])
(def Pair Point)
(def Other Pair)
(def Mark (distinct Point))
(defn convert [p: Point] -> Pair (Pair p))
(defn mark [p: Point] -> Mark (Mark p))
(defn shadow [Pair: (fn [x: int] -> int)] -> int (Pair 4))
(defn run [] (let [z (Other) p (Other 1 2) q (Other :x 3)] (println z.x p.x q.x)))
(defstruct Box [value: Data])
(def Thing Box)
(defn managed [] (let [x (Thing :value '[1])] (println x.value)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for text in ([]string{"z := Other{}", "p := Other{1, 2}", "q := Other{x = 3}",
                          "return Pair(p)", "return Mark(p)", "return Pair(4)",
                          "kvist_managed_destroy_Box(kvist_place^)"}) {
        testing.expect(t, strings.contains(output, text), text)
    }
    testing.expect(t, !strings.contains(output, "kvist_managed_destroy_Thing"))
}

@(test)
reexported_struct_alias_uses_public_constructor :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-struct-alias-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for folder in ([]string{"dep", "export"}) {
        testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, folder)) == nil)
    }
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/dep/dep.kvist", dir),
        `(package dep) (defstruct Point [x: int y: int])`) == nil)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/export/re.kvist", dir),
        `(package export) (import d "../dep") (def Point d.Point)`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import api "./export")
(defn main [] (let [a (api.Point) b (api.Point 1 2) c (api.Point :y 3)]
                (println a.x b.x c.y)))`) == nil)
    output, issue, ok := kvist.compile_path(main)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for text in ([]string{"a := api__Point{}", "b := api__Point{1, 2}", "c := api__Point{y = 3}"}) {
        testing.expect(t, strings.contains(output, text), text)
    }
}
