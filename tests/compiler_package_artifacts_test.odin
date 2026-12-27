package tests

import "base:runtime"
import fmt "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
imported_explicit_aggregate_destructor_covers_owned_result_fields :: proc(
    t: ^testing.T,
) {
    dir, dir_err := os.make_directory_temp(
        "",
        "kvist-package-explicit-aggregate-cleanup-*",
        context.allocator,
    )
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil do return
    defer os.remove_all(dir)
    defer delete(dir)

    support_dir, support_dir_err := os.join_path(
        {dir, "support"},
        context.allocator,
    )
    support_path, support_path_err := os.join_path(
        {support_dir, "support.kvist"},
        context.allocator,
    )
    main_path, main_path_err := os.join_path(
        {dir, "main.kvist"},
        context.allocator,
    )
    cache_dir, cache_dir_err := os.join_path(
        {dir, "cache"},
        context.allocator,
    )
    testing.expect_value(
        t,
        support_dir_err == nil && support_path_err == nil &&
        main_path_err == nil && cache_dir_err == nil,
        true,
    )
    if support_dir_err != nil || support_path_err != nil ||
       main_path_err != nil || cache_dir_err != nil {
        delete(support_dir)
        delete(support_path)
        delete(main_path)
        delete(cache_dir)
        return
    }
    defer delete(support_dir)
    defer delete(support_path)
    defer delete(main_path)
    defer delete(cache_dir)
    testing.expect_value(t, os.make_directory_all(support_dir) == nil, true)
    testing.expect_value(t, os.make_directory_all(cache_dir) == nil, true)

    support_source := `(package support)
(import fmt "core:fmt")

(defstruct State [manual: string automatic: string])

(defn make-state [] -> State
  (State
    :manual (fmt.aprintf "manual=%d" 42)
    :automatic (fmt.aprintf "automatic=%d" 42)))

(defn delete-state! [state: ^State]
  (delete state^.manual))`
    main_source := `(package main)
(import support "support")

(defn use [] -> int
  (let [state (support.make-state)]
    (defer (support.delete-state! (addr state)))
    (count state.manual)))`
    testing.expect_value(
        t,
        os.write_entire_file_from_string(support_path, support_source) == nil,
        true,
    )
    testing.expect_value(
        t,
        os.write_entire_file_from_string(main_path, main_source) == nil,
        true,
    )

    result, err, ok := kvist.compile_path_with_package_artifacts(
        main_path,
        cache_dir = cache_dir,
    )
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    testing.expect_value(t, len(result.root.warnings), 0)
    testing.expect_value(
        t,
        strings.contains(result.root.output, "defer delete(state.manual)"),
        false,
    )
    testing.expect_value(
        t,
        strings.contains(result.root.output, "defer delete(state.automatic)"),
        true,
    )
    kvist.package_emit_result_delete(&result)

    cached, cached_err, cached_ok :=
        kvist.compile_path_with_package_artifacts(
            main_path,
            cache_dir = cache_dir,
        )
    testing.expect_value(t, cached_ok, true)
    if !cached_ok {
        testing.expect_value(t, cached_err.message, "")
        return
    }
    defer kvist.package_emit_result_delete(&cached)
    testing.expect_value(t, cached.packages_reused > 0, true)
    testing.expect_value(
        t,
        strings.contains(cached.root.output, "defer delete(state.manual)"),
        false,
    )
    testing.expect_value(
        t,
        strings.contains(cached.root.output, "defer delete(state.automatic)"),
        true,
    )
}

@(test)
compile_path_emits_imported_package_artifacts :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-package-artifacts-*", context.allocator)
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    support_dir, support_dir_err := os.join_path({dir, "support"}, context.allocator)
    main_path, main_err := os.join_path({dir, "main.kvist"}, context.allocator)
    support_path, support_err := os.join_path({support_dir, "support.kvist"}, context.allocator)
    testing.expect_value(t, support_dir_err == nil && main_err == nil && support_err == nil, true)
    if support_dir_err != nil || main_err != nil || support_err != nil {
        return
    }
    defer delete(support_dir)
    defer delete(main_path)
    defer delete(support_path)
    testing.expect_value(t, os.make_directory_all(support_dir) == nil, true)
    testing.expect_value(t, os.write_entire_file_from_string(main_path, `(package main)
(import support "support")
(defn main [] (println support.answer))`) == nil, true)
    testing.expect_value(t, os.write_entire_file_from_string(support_path, `(package support)
(def answer 42)`) == nil, true)

    result, err, ok := kvist.compile_path_with_package_artifacts(main_path)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer kvist.package_emit_result_delete(&result)
    testing.expect_value(t, len(result.artifacts) > 0, true)
    testing.expect_value(t, strings.contains(result.root.output, "__KVIST_PACKAGE_"), true)
    testing.expect_value(t, strings.contains(result.root.output, ".support__answer"), true)
}
@(test)
package_artifacts_keep_parallel_helpers_with_their_calling_package :: proc(t: ^testing.T) {
    repo_root := compiler_test_repo_root()
    example_path, path_err := os.join_path(
        {repo_root, "examples", "packages", "parallel.kvist"},
        context.allocator,
    )
    testing.expect_value(t, path_err == nil, true)
    if path_err != nil {
        return
    }
    defer delete(example_path)

    result, err, ok := kvist.compile_path_with_package_artifacts(example_path)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer kvist.package_emit_result_delete(&result)

    testing.expect_value(
        t,
        strings.contains(result.root.output, "thread_start_square_int_int :: proc"),
        true,
    )
    testing.expect_value(
        t,
        strings.contains(result.root.output, ".parallel_Task(int)"),
        true,
    )

    found_parallel_package := false
    for artifact in result.artifacts {
        if artifact.id == "kvp_shared" {
            testing.expect_value(t, strings.contains(artifact.output, "thread_start_"), false)
            testing.expect_value(t, strings.contains(artifact.output, "thread_detach_"), false)
            continue
        }
        if strings.contains(artifact.output, "parallel_Task :: struct") {
            found_parallel_package = true
            testing.expect_value(
                t,
                strings.contains(artifact.output, "thread_start_p__map_worker"),
                true,
            )
            testing.expect_value(
                t,
                strings.contains(artifact.output, "thread_start_p__for_worker"),
                true,
            )
        }
    }
    testing.expect_value(t, found_parallel_package, true)
}

@(test)
package_artifacts_preserve_explicitly_qualified_foreign_types :: proc(
	t: ^testing.T,
) {
	origins := make(map[string]kvist.Package_Symbol_Origin)
	defer delete(origins)
	origins["Data"] = {
		package_id = "kvp_shared",
		symbol = "Data",
	}
	qualified, dependencies := kvist.qualify_generated_package_output(
		"wrapped: native.Data\nplain: Data\n",
		origins,
	)
	defer delete(qualified)
	defer kvist.delete_string_slice(&dependencies)
	testing.expect_value(
		t,
		strings.contains(qualified, "wrapped: native.Data"),
		true,
	)
	testing.expect_value(
		t,
		strings.contains(qualified, "native.kvp_shared.Data"),
		false,
	)
	testing.expect_value(
		t,
		strings.contains(qualified, "plain: kvp_shared.Data"),
		true,
	)
	testing.expect_value(t, len(dependencies), 1)
	testing.expect_value(t, dependencies[0], "kvp_shared")
}

@(test)
package_artifact_source_hash_includes_resolved_declaration_identity :: proc(t: ^testing.T) {
    path, ok_path := repo_temp_test_path(".tmp-package-artifact-hash.kvist")
    testing.expect_value(t, ok_path, true)
    if !ok_path do return
    defer {
        _ = os.remove(path)
        delete(path)
    }
    testing.expect_value(
        t,
        os.write_entire_file_from_string(path, "(package helper)\n(defn value [] -> int 1)\n") == nil,
        true,
    )
    first := kvist.IR_Package_Group{decls = make([dynamic]kvist.IR_Decl)}
    second := kvist.IR_Package_Group{decls = make([dynamic]kvist.IR_Decl)}
    a_decl := kvist.IR_Decl{
        kind = .Proc,
        source_path = path,
        proc_decl = kvist.Proc_Decl{name = "a__helper__value"},
    }
    append(&first.decls, a_decl)
    append(&second.decls, a_decl)
    append(&second.decls, kvist.IR_Decl{
        kind = .Proc,
        source_path = path,
        proc_decl = kvist.Proc_Decl{name = "b__helper__value"},
    })
    defer {
        delete(first.decls)
        delete(second.decls)
    }
    first_hash, first_ok := kvist.package_group_source_hash(
        first, kvist.package_decls_interface_hash(first.decls[:]),
    )
    second_hash, second_ok := kvist.package_group_source_hash(
        second, kvist.package_decls_interface_hash(second.decls[:]),
    )
    testing.expect_value(t, first_ok, true)
    testing.expect_value(t, second_ok, true)
    testing.expect_value(t, first_hash != second_hash, true)
}

@(test)
package_artifact_cache_tracks_aggregate_result_ownership_contracts :: proc(
    t: ^testing.T,
) {
    dir, dir_err := os.make_directory_temp(
        "",
        "kvist-package-owned-result-*",
        context.allocator,
    )
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    support_dir, support_dir_err := os.join_path(
        {dir, "support"},
        context.allocator,
    )
    support_path, support_path_err := os.join_path(
        {support_dir, "support.kvist"},
        context.allocator,
    )
    main_path, main_path_err := os.join_path(
        {dir, "main.kvist"},
        context.allocator,
    )
    cache_dir, cache_dir_err := os.join_path(
        {dir, "cache"},
        context.allocator,
    )
    testing.expect_value(
        t,
        support_dir_err == nil && support_path_err == nil &&
        main_path_err == nil && cache_dir_err == nil,
        true,
    )
    if support_dir_err != nil || support_path_err != nil ||
       main_path_err != nil || cache_dir_err != nil {
        delete(support_dir)
        delete(support_path)
        delete(main_path)
        delete(cache_dir)
        return
    }
    defer delete(support_dir)
    defer delete(support_path)
    defer delete(main_path)
    defer delete(cache_dir)
    testing.expect_value(t, os.make_directory_all(support_dir) == nil, true)
    testing.expect_value(t, os.make_directory_all(cache_dir) == nil, true)

    main_source := `(package main)
(import support "support")

(defn use [path: string, borrowed: []byte] -> int
  (let [box (support.make-owned-bytes path borrowed)]
    (count box.data)))`
    owned_support_source := `(package support)
(import os "core:os")

(defstruct Owned-Bytes [data: []byte])

(defn make-owned-bytes [path: string, borrowed: []byte] -> Owned-Bytes
  (let [[data err] (os.read_entire_file path context.allocator)
        boxed (Owned-Bytes :data data)]
    (discard borrowed)
    (discard err)
    boxed))`
    borrowed_support_source := `(package support)
(import os "core:os")

(defstruct Owned-Bytes [data: []byte])

(defn make-owned-bytes [path: string, borrowed: []byte] -> Owned-Bytes
  (discard (os.exists path))
  (Owned-Bytes :data borrowed))`
    testing.expect_value(
        t,
        os.write_entire_file_from_string(main_path, main_source) == nil,
        true,
    )
    testing.expect_value(
        t,
        os.write_entire_file_from_string(
            support_path,
            owned_support_source,
        ) == nil,
        true,
    )

    first, first_err, first_ok := kvist.compile_path_with_package_artifacts(
        main_path,
        cache_dir = cache_dir,
    )
    testing.expect_value(t, first_ok, true)
    if !first_ok {
        testing.expect_value(t, first_err.message, "")
        return
    }
    testing.expect_value(
        t,
        strings.contains(first.root.output, "defer delete(box.data)"),
        true,
    )
    testing.expect_value(t, len(first.root.warnings), 0)
    kvist.package_emit_result_delete(&first)

    lifetimes, lifetimes_err, lifetimes_ok := kvist.lifetimes_path(
        support_path,
    )
    testing.expect_value(t, lifetimes_ok, true)
    if lifetimes_ok {
        testing.expect_value(
            t,
            strings.contains(
                lifetimes,
                "result field data: owned; ownership transfers to the caller and automatic scoped cleanup is available",
            ),
            true,
        )
        delete(lifetimes)
    } else {
        testing.expect_value(t, lifetimes_err.message, "")
    }

    testing.expect_value(
        t,
        os.write_entire_file_from_string(
            support_path,
            borrowed_support_source,
        ) == nil,
        true,
    )
    second, second_err, second_ok := kvist.compile_path_with_package_artifacts(
        main_path,
        cache_dir = cache_dir,
    )
    testing.expect_value(t, second_ok, true)
    if !second_ok {
        testing.expect_value(t, second_err.message, "")
        return
    }
    testing.expect_value(
        t,
        strings.contains(second.root.output, "defer delete(box.data)"),
        false,
    )
    testing.expect_value(t, len(second.root.warnings), 0)
    testing.expect_value(t, second.packages_reused, 0)
    kvist.package_emit_result_delete(&second)

    third, third_err, third_ok := kvist.compile_path_with_package_artifacts(
        main_path,
        cache_dir = cache_dir,
    )
    testing.expect_value(t, third_ok, true)
    if !third_ok {
        testing.expect_value(t, third_err.message, "")
        return
    }
    defer kvist.package_emit_result_delete(&third)
    testing.expect_value(
        t,
        strings.contains(third.root.output, "defer delete(box.data)"),
        false,
    )
    testing.expect_value(t, third.packages_reused >= 2, true)
}

@(test)
package_artifact_cache_tracks_imported_macro_expansions :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-package-macro-*", context.allocator)
    testing.expect(t, dir_err == nil)
    if dir_err != nil do return
    defer delete(dir)
    defer os.remove_all(dir)

    cache := fmt.tprintf("%s/cache", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    support := fmt.tprintf("%s/support/support.kvist", dir)
    for child in ([]string{"cache", "support", "client"}) {
        testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, child)) == nil)
    }
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import client "client")
(defn main [] (println (client.value)))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/client/client.kvist", dir),
        `(package client)
(import support "../support")
(defn value [] -> int (support.answer))`) == nil)

    // The macro-only package leaves no emitted import edge. Changing the
    // expansion must invalidate client while main can keep its cached call.
    for value, i in ([]string{"41", "42", "42", "41"}) {
        definition := fmt.tprintf("(package support)\n(defmacro answer [] %s)\n", value)
        testing.expect(t, os.write_entire_file_from_string(support, definition) == nil)
        result, err, ok := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        testing.expect(t, ok)
        if !ok {
            testing.expect_value(t, err.message, "")
            return
        }
        defer kvist.package_emit_result_delete(&result)
        found := false
        for artifact in result.artifacts {
            if strings.contains(artifact.output, "client__value :: proc") {
                found = true
                testing.expect(t, strings.contains(artifact.output, fmt.tprintf("return %s", value)))
            }
        }
        testing.expect(t, found)
        if i > 0 do testing.expect(t, result.packages_reused >= 1)
        if i >= 2 do testing.expect(t, result.packages_reused >= 2)
    }
}

@(test)
package_artifact_cache_preserves_emission_and_compacts_paths :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-cache-map-*", context.allocator)
    testing.expect_value(t, err == nil, true)
    if err != nil do return
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/group.bin", dir)

    emitted := kvist.Emit_Result{
        output = "package main\n// blåbær \"x\"\n",
        ownership_plan_adoptions = 17,
    }
    defer delete(emitted.source_map)
    defer delete(emitted.warnings)
    append(&emitted.source_map,
        kvist.Source_Map_Entry{1, 1, 0, 0, {0, 0, .File}, ""},
        kvist.Source_Map_Entry{2, 3, 5, 7, {13, 31, .File}, "src/one.kvist"},
        kvist.Source_Map_Entry{3, 4, 0, 8, {32, 40, .Eval}, "src/two.kvist"},
        kvist.Source_Map_Entry{4, 4, 3, 9, {41, 47, .File}, "src/one.kvist"},
    )
    append(&emitted.warnings, kvist.Compile_Warning{
        message = "inspect result",
        span = {13, 31, .File},
        source_path = "src/two.kvist",
        line = 2, column = 5,
        code = .Ownership_Discarded_Result,
        confidence = .Conservative,
    })
    features := kvist.Emitter_Features{keyword_type = true, core_fmt = true}
    kvist.publish_cached_package_group(path, emitted, features)
    bytes, read_err := os.read_entire_file_from_path(path, context.allocator)
    testing.expect_value(t, read_err == nil, true)
    if read_err != nil do return
    defer delete(bytes)
    testing.expect_value(t, strings.count(string(bytes), "src/one.kvist"), 1)

    cached, flags, ok := kvist.load_cached_package_group(path)
    testing.expect_value(t, ok, true)
    if !ok do return
    defer delete(cached.output)
    defer kvist.source_map_slice_delete(cached.source_map)
    defer kvist.compile_warning_slice_delete(cached.warnings)
    defer kvist.delete_cached_emitter_features(&flags)
    testing.expect_value(t, cached.output, emitted.output)
    testing.expect_value(t, cached.ownership_plan_adoptions, emitted.ownership_plan_adoptions)
    testing.expect_value(t, flags.keyword_type && flags.core_fmt && !flags.core_strings, true)
    testing.expect_value(t, len(cached.warnings), 1)
    if len(cached.warnings) == 1 {
        testing.expect_value(t, cached.warnings[0], emitted.warnings[0])
    }
    testing.expect_value(t, len(cached.source_map), len(emitted.source_map))
    if len(cached.source_map) == len(emitted.source_map) {
        for entry, idx in emitted.source_map {
            testing.expect_value(t, cached.source_map[idx], entry)
        }
    }
}

@(test)
package_artifact_cache_rejects_damaged_source_maps :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-cache-invalid-*", context.allocator)
    testing.expect_value(t, err == nil, true)
    if err != nil do return
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/group.bin", dir)
    for invalid in ([]string{"", `{"version":`, `{"version":9,"output":"old"}`}) {
        testing.expect_value(t, os.write_entire_file_from_string(path, invalid) == nil, true)
        _, _, ok := kvist.load_cached_package_group(path)
        testing.expect(t, !ok)
    }
    // Valid checksums must not mask a bad count, source kind, path index,
    // trailing data or a truncated variable-length integer.
    header := fmt.tprintf(`{"version":%d,"paths":["p"]}`, kvist.PACKAGE_ARTIFACT_CACHE_VERSION)
    cases := [][]byte{
        {}, {1, 2, 3}, {1, 1, 0, 0, 0, 0, 0, 1}, {1, 1, 0, 0, 9, 0, 0, 0},
        {1, 1, 0, 0, 0, 0, 0, 0x80}, {1, 1, 0, 0, 0, 0, 0, 0, 0},
    }
    for values in cases {
        w: kvist.Cache_Writer
        defer delete(w.data)
        kvist.cache_write_text(&w, header)
        kvist.cache_write_text(&w, "package main")
        kvist.cache_write_size(&w, min(len(values), 8))
        append(&w.data, ..values)
        kvist.cache_write_packet(&w, path)
        _, _, ok := kvist.load_cached_package_group(path)
        testing.expect(t, !ok)
    }
}

@(test)
package_linking_uses_whole_aliases_outside_literals_and_comments :: proc(t: ^testing.T) {
    origins := make(map[string]kvist.Package_Symbol_Origin)
    defer delete(origins)
    origins["Data"] = {package_id = "shared", symbol = "Data"}
    used := make(map[string]bool)
    defer delete(used)
    prefix :: "x: t__testing.T\ny: nested.testing.T\n// testing.Data\n/* /* nested */ testing.Data */\n" +
              "s := \"testing.Data\"\nr := \x60testing.Data\x60\n"
    qualified, deps := kvist.qualify_generated_package_output(prefix + "z: Data\n", origins, &used)
    defer delete(qualified)
    defer kvist.delete_string_slice(&deps)
    testing.expect_value(t, qualified, prefix + "z: shared.Data\n")
    testing.expect(t, used["t__testing"] && used["nested"] && !used["testing"])
}

@(test)
package_linking_excludes_explicit_and_default_local_aliases :: proc(t: ^testing.T) {
    used := make(map[string]bool)
    defer delete(used)
    for name in ([]string{"fmt", "out", "clock", "os"}) { used[name] = true }
    output :: `package app
import "core:fmt"
import clock "core:time"
import alias "core:os"
out :: proc() {}
other :: proc() {}
out :: proc() {}
`
    kvist.exclude_local_imports(output, &used)
    testing.expect_value(t, len(used), 2)
    testing.expect(t, used["out"] && used["os"])
    names := kvist.collect_top_level_odin_symbols(output)
    defer kvist.delete_string_slice(&names)
    testing.expect_value(t, len(names), 2)
    if len(names) == 2 {
        testing.expect_value(t, names[0], "out")
        testing.expect_value(t, names[1], "other")
    }
}

@(test)
native_selection_packages_follow_indirect_helpers :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    dir, dir_err := os.make_directory_temp("", "kvist-native-selection-*", context.allocator)
    testing.expect(t, dir_err == nil)
    if dir_err != nil { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory_all(cache) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(defn odd? [x: int] -> bool (= 1 (% x 2)))
(defn main []
  (let [xs ([]int [1 2 3]) ys (filter odd? xs) :defer]
    (println (len ys))))`) == nil)

    // Only reserve-selection! occurs directly in the specialized caller.
    // Its dependency on selection-capacity must survive linking on both paths.
    for pass in 0..<2 {
        result, err, ok := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, ok, err.message)
        if !ok { return }
        defer kvist.package_emit_result_delete(&result)
        if pass > 0 { testing.expect(t, result.packages_reused > 0) }
        testing.expect(t, strings.contains(result.root.output, "__reserve_selection_bang("))
        testing.expect(t, !strings.contains(result.root.output, "kvist_data_"))
        found := false
        for artifact in result.artifacts {
            testing.expect(t, !strings.contains(artifact.output, "kvist_data_"))
            if strings.contains(artifact.output, "__reserve_selection_bang ::") {
                found = true
                testing.expect(t, strings.contains(artifact.output, "__selection_capacity ::"))
                testing.expect(t, !strings.contains(artifact.output, "__distinct_nodes ::"))
            }
        }
        testing.expect(t, found)
    }
}

@(test)
data_decode_aliases_live_in_the_package_owning_the_type :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-decode-alias-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory(cache) == nil)
    // Cache the library before any consumer requests a decoder.
    for body, i in ([]string{
        "(println 0)",
        "(let [[row err ok] (d.decode-strict Row {:id 7})] (println ok))",
        "(let [[err ok] (d.validate Row {:id 7})] (println ok))",
    }) {
        source := fmt.tprintf(`(package main)
(import d "kvist:data")
(defstruct Row [id: int])
(defn main [] %s)`, body)
        testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
        graph, failure, ok := kvist.compile_path_with_package_artifacts(path, cache_dir = cache)
        if !testing.expect(t, ok, failure.message) { return }
        defer kvist.package_emit_result_delete(&graph)
        owner := ""
        for artifact in graph.artifacts {
            if artifact.id == "kvp_shared" {
                testing.expect(t, !strings.contains(artifact.output, "Decode_Error"))
            }
            if strings.contains(artifact.output, "d__Decode_Error :: struct") {
                owner = artifact.id
                testing.expect(t, strings.contains(artifact.output, "data__Decode_Error :: d__Decode_Error"))
                testing.expect(t, strings.contains(artifact.output, "kvist_managed_destroy_data__Decode_Error :: kvist_managed_destroy_d__Decode_Error"))
            }
        }
        testing.expect(t, owner != "")
        if i > 0 {
            testing.expect(t, graph.packages_reused > 0)
            testing.expect(t, strings.contains(graph.root.output, fmt.tprintf("%s.data__Decode_Error", owner)))
        }
    }
}
