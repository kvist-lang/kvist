package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
shared_data_helpers_follow_cached_packages_and_literal_initializers :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-shared-data-*", context.allocator)
    testing.expect(t, err == nil)
    if err != nil { return }
    defer delete(dir)
    defer os.remove_all(dir)
    cache := fmt.tprintf("%s/cache", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.make_directory_all(cache) == nil)
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/lib", dir)) == nil)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib/lib.kvist", dir),
        `(package lib)
(defmacro lift [x] (quasiquote (odin-call "kvist_data_lift" (unquote x))))
(defn answer [x: int] -> Data (lift x))`) == nil)

    // Only the imported package uses the overload. Only the shared literal
    // initializer invokes the map normalization helper.
    for has_map, i in ([]bool{false, true, false}) {
        extra := "(def settings: Data (quote {:a 1 :a 2}))" if has_map else ""
        source := fmt.tprintf(`(package main)
(import lib "lib")
%s
(defn main [] (println (odin-call "kvist_data_int" (lib.answer 42))))`, extra)
        testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
        result, failure, ok := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        if !ok {
            testing.expect_value(t, failure.message, "")
            return
        }
        defer kvist.package_emit_result_delete(&result)
        if i > 0 { testing.expect(t, result.packages_reused > 0) }
        shared := ""
        for artifact in result.artifacts {
            if artifact.id == "kvp_shared" { shared = artifact.output }
        }
        for name in ([]string{"lift", "lift_i8", "lift_keyword", "make_text", "new_node", "int", "retain", "release"}) {
            testing.expect(t, strings.contains(shared, fmt.tprintf("kvist_data_%s :: proc", name)), name)
        }
        for name in ([]string{"unique_static_entries", "equal", "map_find", "hash_mix"}) {
            testing.expect(t, strings.contains(shared, fmt.tprintf("kvist_data_%s :: proc", name)) == has_map, name)
        }
        testing.expect(t, !strings.contains(shared, "kvist_data_repr :: proc"))
        testing.expect(t, !strings.contains(shared, "kvist_data_make_map :: proc"))
    }
}

@(test)
shared_data_helpers_keep_unrecognized_templates_intact :: proc(t: ^testing.T) {
    template :: "kvist_data_one :: proc() {}\nkvist_data_two :: #force_inline proc() {}\n"
    groups := [1]kvist.IR_Package_Group{}
    kept := kvist.select_shared_data_helpers(template, {0, len(template)}, groups[:])
    defer delete(kept)
    testing.expect_value(t, kept, template)
}

@(test)
shared_data_literals_only_deduplicate_sets :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-shared-items-*", context.allocator)
    testing.expect(t, err == nil)
    if err != nil { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    for is_set in ([]bool{false, true}) {
        literal := "#{1 1 2}" if is_set else "[1 1 2]"
        source := fmt.tprintf(`(package main)
(defn main [] (let [xs: Data %s] (println (count xs))))`, literal)
        testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
        result, failure, ok := kvist.compile_path_with_package_artifacts(path)
        testing.expect(t, ok)
        if !ok {
            testing.expect_value(t, failure.message, "")
            return
        }
        defer kvist.package_emit_result_delete(&result)
        shared := ""
        for artifact in result.artifacts {
            if artifact.id == "kvp_shared" { shared = artifact.output }
        }
        testing.expect(t, strings.contains(shared, "kvist_data_make_items_copy :: proc"))
        testing.expect(t, strings.contains(shared, "kvist_data_retain :: proc"))
        testing.expect_value(t, strings.contains(shared, "kvist_data_equal :: proc"), is_set)
        testing.expect_value(t, strings.contains(shared, "kvist_data_hash :: proc"), is_set)
    }
}
