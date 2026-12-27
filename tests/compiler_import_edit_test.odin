package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

expect_import_edit_maps :: proc(t: ^testing.T, a, b: []kvist.Source_Map_Entry) {
    testing.expect_value(t, len(a), len(b))
    if len(a) == len(b) {
        for entry, i in a { testing.expect_value(t, entry, b[i]) }
    }
}

@(test)
import_snapshot_rewrites_private_procedures_in_place :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-import-edit-*", context.allocator)
    testing.expect(t, dir_err == nil)
    if dir_err != nil { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"names", "mid", "tail", "cache"}) {
        testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, name)) == nil)
    }
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/mid/library.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    // Earlier and later packages use the same macro to allocate names.
    // The edited package imports that macro through a different alias.
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/names/lib.kvist", dir), `(package names)
(defmacro once [x]
  (let [n (gensym "once")]
    (quasiquote (let [(unquote n) (unquote x)] (unquote n)))))
(defn before [] -> int (once 42))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/tail/lib.kvist", dir), `(package tail)
(import n "../names")
(defn after [] -> int (n.once 12))`) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import names "names")
(import m "mid")
(import tail "tail")
(defn main [] (println (names.before) (m.value) (tail.after) (names.once 7)))`) == nil)
    prelude :: `(package mid)
(import helper "../names")
(defn- secret [] -> int `
    suffix :: `)
(defn value [] -> int (secret))`
    for edit, i in ([]struct{source: string, reused: bool}{
        {prelude + "(helper.once 1)" + suffix, false},
        {prelude + "(helper.once 1234567)" + suffix, true},
        {prelude + "(helper.once\n  (+ 2 3))" + suffix, true},
        // A changed gensym count requires fresh expansion of the suffix.
        {prelude + "44" + suffix, false},
        // The original package alias must not leak into the new call.
        {`(package mid)
(import renamed "../names")
(defn- secret [] -> int (renamed.once 9))` + "\n(defn value [] -> int (secret))", false},
        {`(package mid)
(import renamed "../names")
(defn- secret [] -> int (renamed.once 11))
(defn value [] -> int (+ 1 (secret)))`, false},
    }) {
        testing.expect(t, os.write_entire_file_from_string(path, edit.source) == nil)
        profile: kvist.Compile_Profile
        inputs := [?]kvist.Import_Fingerprint{{path, u64(i+1)}}
        cached, err, ok := kvist.compile_path_with_package_artifacts(
            main, &profile, cache, imports_key = "graph", import_inputs = inputs[:],
        )
        defer kvist.compile_error_delete(&err)
        testing.expect(t, ok, err.message)
        if !ok { return }
        defer kvist.package_emit_result_delete(&cached)
        testing.expectf(t, profile.imports_reused == edit.reused, "unexpected import reuse at revision %d", i)
        clean, clean_err, fresh := kvist.compile_path_with_package_artifacts(main)
        defer kvist.compile_error_delete(&clean_err)
        testing.expect(t, fresh, clean_err.message)
        if !fresh { return }
        defer kvist.package_emit_result_delete(&clean)
        testing.expect_value(t, cached.root.output, clean.root.output)
        expect_import_edit_maps(t, cached.root.source_map[:], clean.root.source_map[:])
        testing.expect_value(t, len(cached.artifacts), len(clean.artifacts))
        if len(cached.artifacts) != len(clean.artifacts) { return }
        for artifact, j in cached.artifacts {
            testing.expect_value(t, artifact.id, clean.artifacts[j].id)
            testing.expect_value(t, artifact.output, clean.artifacts[j].output)
            expect_import_edit_maps(t, artifact.source_map[:], clean.artifacts[j].source_map[:])
        }
    }
}

@(test)
import_snapshot_keeps_typed_macro_inputs_and_invalidates_evaluated_helpers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    dir, err := os.make_directory_temp("", "kvist-typed-snapshot-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    for name in ([]string{"policy", "lib", "cache"}) {
        testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", dir, name)) == nil)
    }
    main := fmt.tprintf("%s/main.kvist", dir)
    policy := fmt.tprintf("%s/policy/policy.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    // An imported package has already used the policy. Rewriting just the
    // private procedure would leave that package's generated constant stale.
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib/lib.kvist", dir), `(package lib)
(import p "../policy")
(defstruct Row [id: int])
(def Alias Row)
(def n (comptime (p.size 5)))
(defn- plus-one [v: int] -> int (+ v 1))
(defmacro describe [T: Type]
  (plus-one (count (type.fields T))))`) == nil)
    for edit, i in ([]struct{revision: int, reused: bool}{
        {1, false}, {1, true}, {2, false}, {2, true},
    }) {
        helper := fmt.tprintf(`(package policy)
(defn- adjust [x: int] -> int (+ x %d))
(defn size [x: int] -> int (adjust x))`, edit.revision)
        testing.expect(t, os.write_entire_file_from_string(policy, helper) == nil)
        source := fmt.tprintf(`(package main)
(import l "lib")
(defn main [] (println l.n (l.describe l.Alias) %d))`, i)
        testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
        profile: kvist.Compile_Profile
        inputs := [?]kvist.Import_Fingerprint{{policy, u64(edit.revision)}}
        cached, issue, ok := kvist.compile_path_with_package_artifacts(
            main, &profile, cache, imports_key = "typed", import_inputs = inputs[:],
        )
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { return }
        defer kvist.package_emit_result_delete(&cached)
        testing.expectf(t, profile.imports_reused == edit.reused, "unexpected reuse on edit %d", i)
        clean, failure, valid := kvist.compile_path_with_package_artifacts(main)
        defer kvist.compile_error_delete(&failure)
        if !testing.expect(t, valid, failure.message) { return }
        defer kvist.package_emit_result_delete(&clean)
        testing.expect_value(t, cached.root.output, clean.root.output)
        expect_import_edit_maps(t, cached.root.source_map[:], clean.root.source_map[:])
        if !testing.expect_value(t, len(cached.artifacts), len(clean.artifacts)) { return }
        for artifact, j in cached.artifacts {
            testing.expect_value(t, artifact.output, clean.artifacts[j].output)
            expect_import_edit_maps(t, artifact.source_map[:], clean.artifacts[j].source_map[:])
        }
    }
}

@(test)
import_snapshot_retains_unexpanded_calls_in_scalar_helpers :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    dir, err := os.make_directory_temp("", "kvist-raw-helper-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory_all(cache) == nil)
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/lib", dir)) == nil)
    testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/lib/lib.kvist", dir), `(package lib)
(defmacro- constant [] 42)
(defmacro- layout [T: Symbol]
  (quasiquote (defstruct (unquote T) [id: int title: string])))
(defmacro- width [f: Symbol T: Type]
  (let [n (count (type.fields T))]
    (quasiquote (defn (unquote f) [] -> int (unquote n)))))
(width columns Row)
(layout Row)
(defn before [n: int] -> int (+ n 1))
(defn hidden [] -> int (constant))
(defn after [n: int] -> int (before n))`) == nil)
    for expr, i in ([]string{"(l.after 1)", "(l.after 2)", "(l.hidden)", "(l.hidden)"}) {
        source := fmt.tprintf(`(package main)
(import l "lib")
(defn main [] (println (l.columns) (comptime %s)))`, expr)
        testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
        profile: kvist.Compile_Profile
        // The last run uses no cache. Its rejection must agree with the hit.
        key := "original" if i != 3 else ""
        result, issue, ok := kvist.compile_path_with_package_artifacts(main, &profile, cache, imports_key = key)
        defer kvist.compile_error_delete(&issue)
        defer kvist.package_emit_result_delete(&result)
        testing.expectf(t, profile.imports_reused == (i == 1 || i == 2), "reuse on step %d", i)
        if i < 2 {
            if !testing.expect(t, ok, issue.message) { return }
            emitted := false
            for artifact in result.artifacts {
                if strings.contains(artifact.output, "columns :: proc") &&
                   strings.contains(artifact.output, "return 2") { emitted = true }
            }
            testing.expect(t, emitted, "expected generated procedure in imported package")
        } else {
            testing.expect(t, !ok && strings.contains(issue.message, "unsupported call"), issue.message)
        }
    }
}
