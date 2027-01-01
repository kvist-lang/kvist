package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
flat_collections_follow_captures_overloads_and_source_maps :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := `(package main)
(defn select [xs: []string, key: string] -> [dynamic]string
  (keep (fn [x: string] -> [value: string, ok: bool] (return x (= x key))) xs))
(defn main []
  (let [ys (select ([]string ["a" "b" "a"]) "a") :defer]
    (println (len ys))))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    output := result.output
    for token in ([]string{
        "__initial_capacity :: proc{", "__array_capacity ::", "__unknown_capacity ::",
        "__append_native_bang(dst, item)", "__append_native_bang ::", "__reduce_slice__kvist_capture_",
    }) {
        testing.expect(t, strings.contains(output, token), token)
    }
    for token in ([]string{
        "kvist_data_", "Data :: struct", "__append_copy_bang", "__distinct_nodes", "__count_slice__kvist_managed_",
    }) {
        testing.expect(t, !strings.contains(output, token), token)
    }
    // A captured callback generates a second specialization. Keep only the
    // captured implementation and its call, dropping the unused template.
    testing.expect_value(t, strings.count(output, "__native_keep__kvist_mapping_"), 2)
    offset := strings.index(output, "fmt.println(len(ys))")
    testing.expect(t, offset >= 0)
    if offset < 0 { return }
    line := strings.count(output[:offset], "\n")+1
    entry, found := kvist.source_map_entry_for_generated_line(result.source_map[:], line)
    testing.expect(t, found)
    if found {
        testing.expect(t, strings.contains(source[entry.source_span.start:entry.source_span.end], "(len ys)"))
    }
}

@(test)
flat_collections_retain_data_overloads_and_runtime_dependencies :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := `(package main)
(defn select [xs: []Data] -> [dynamic]Data
  (filter (fn [x: Data] -> bool true) xs))
(defn main []
  (let [ys (select ([]Data ['42 '12])) :defer]
    (println (len ys))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    for token in ([]string{
        "Data :: struct", "__append_copy_bang :: proc{", "__append_native_bang ::",
        "__append_retained_bang ::", "kvist_data_append_retained ::", "kvist_data_retain ::",
    }) {
        testing.expect(t, strings.contains(output, token), token)
    }
    testing.expect(t, !strings.contains(output, "__distinct_nodes"))
    testing.expect(t, !strings.contains(output, "kvist_data_write_repr ::"))
}

@(test)
flat_collections_keep_user_procedures_and_raw_references :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    source := `(package main)
(import c "kvist:coll")
(defn unused [xs: []int] -> int (odin-call "c__count_slice" xs))
(defn another [] -> int 42)
(defn main [] (println 0))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    testing.expect(t, strings.contains(output, "unused :: proc("))
    testing.expect(t, strings.contains(output, "another :: proc("))
    testing.expect(t, strings.contains(output, "c__count_slice ::"))
    testing.expect(t, !strings.contains(output, "c__nth_fixed ::"))
}

@(test)
native_string_writer_respects_shadowed_overloads_and_members :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source := `(package main)
(defn native [dst: ^[dynamic]$T, x: T] (append dst x))
(defn managed [dst: ^[dynamic]Data, x: Data] (append dst x))
(def write-items (overload native managed))
(defn write [dst: ^[dynamic]string, value: string] (write-items dst value))
(defn shadow [dst: ^[dynamic]string, value: string, native: int] (write-items dst value))
(defn shadow-group [dst: ^[dynamic]string, value: string,
                    write-items: (fn [dst: ^[dynamic]string, value: string])]
  (write-items dst value))
(defn main [] (println '42))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    testing.expect_value(t, strings.count(output, "native(dst, value)"), 1)
    testing.expect_value(t, strings.count(output, "write_items(dst, value)"), 2)
}

@(test)
collection_enums_follow_native_specializations :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    for sample in ([]struct {source: string, needed: bool}{
        {`(package main)
(import c "kvist:coll")
(defn main [] (let [[x status] (c.single ([]int [7]))] (println x status)))`, true},
        {`(package main)
(import c "kvist:coll")
(defn main [] (let [[x ok] (c.first ([]int [7]))] (println x ok)))`, false},
    }) {
        output, issue, ok := kvist.compile_source(sample.source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect_value(t, strings.contains(output, "__Multiplicity :: enum"), sample.needed)
        testing.expect(t, !strings.contains(output, "kvist_data_"))
    }
}
