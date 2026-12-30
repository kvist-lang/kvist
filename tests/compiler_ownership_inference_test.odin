package tests

import "base:runtime"
import fmt "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
core_str_discarded_result_is_deleted_automatically :: proc(t: ^testing.T) {
    source := `(package main)

(defn main [name: string]
  (str "hello " name)
  (let [message (str "goodbye " name) :defer]
    (println message)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "delete(kvist_thread_"), true)
    testing.expect_value(t, strings.contains(result.output, "defer delete(message)"), true)
}

@(test)
compile_nested_owned_argument_transfer_does_not_delete_temporary :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Node
  [values: [dynamic]int])

(defn inc [value: int] -> int
  (+ value 1))

(defn node [values: [dynamic]int] -> Node
  (Node :values values))

(defn add-node! [node-value: Node] -> int
  1)

(defn map-and-add! [values: []int] -> int
  (let [result (add-node! (node (arr.map inc values)))]
    result))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    testing.expect_value(t, strings.contains(output, "kvist_thread_"), true)
    testing.expect_value(t, strings.contains(output, "defer delete(kvist_thread_"), false)
}

@(test)
compile_transitive_owned_parameter_transfer_does_not_release_temporary :: proc(t: ^testing.T) {
    source := `(package main)

(defn consume [value: Data] -> bool
  (defer (data.release value))
  true)

(defn forward [value: Data] -> bool
  (consume value))

(defn make-command [] -> Data
  {:status :ready})

(defn demo [] -> bool
  (forward (make-command)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)

    demo_start := strings.index(output, "demo :: proc()")
    testing.expect(t, demo_start >= 0)
    if demo_start < 0 {
        return
    }
    demo_end_relative := strings.index(output[demo_start:], "\n}")
    testing.expect(t, demo_end_relative >= 0)
    if demo_end_relative < 0 {
        return
    }
    demo := output[demo_start:demo_start+demo_end_relative]
    testing.expect_value(t, strings.contains(demo, " := make_command()"), true)
    testing.expect_value(t, strings.contains(demo, "return forward(kvist_thread_"), true)
    testing.expect_value(t, strings.contains(demo, "kvist_data_release"), false)
}

@(test)
reject_returning_owned_result_from_with_temp_allocator :: proc(t: ^testing.T) {
    source := `(package main)
(import runtime "base:runtime")

(defn inc [x: int] -> int
  (+ x 1))

(defn bad [xs: []int] -> [dynamic]int
  (with-temp-allocator [allocator]
    (arr.map inc xs)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
}

@(test)
reject_returning_owned_result_from_with_temp_allocator_through_local_wrapper :: proc(t: ^testing.T) {
    source := `(package main)
(import runtime "base:runtime")

(defstruct Box [
  xs: [dynamic]int
])

(defn inc [x: int] -> int
  (+ x 1))

(defn bad [xs: []int] -> Box
  (with-temp-allocator [allocator]
    (let [box (Box :xs (map inc xs))]
      box)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
}

@(test)
reject_returning_owned_result_from_with_temp_allocator_through_set_bang_wrapper :: proc(t: ^testing.T) {
    source := `(package main)
(import runtime "base:runtime")

(defstruct Box [
  xs: [dynamic]int
])

(defn inc [x: int] -> int
  (+ x 1))

(defn bad [xs: []int] -> Box
  (with-temp-allocator [allocator]
    (let [box (Box :xs ([dynamic]int []))]
      (set! box (Box :xs (map inc xs)))
      box)))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer delete(err.message)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
}

@(test)
reject_returning_owned_result_from_with_temp_allocator_in_final_if_points_to_alias_branch :: proc(t: ^testing.T) {
    source := `(package main)
(import runtime "base:runtime")

(defstruct Box [
  xs: [dynamic]int
])

(defn inc [x: int] -> int
  (+ x 1))

(defn bad [xs: []int flag: bool] -> Box
  (with-temp-allocator [allocator]
    (let [box (Box :xs (map inc xs))]
      (if flag
        box
        (Box :xs ([dynamic]int []))))))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer delete(err.message)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
    testing.expect_value(t, source[err.span.start:err.span.end], "box")
}

@(test)
reject_returning_conditionally_assigned_third_party_owned_result_from_with_temp_allocator :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-temp-owned-conditional-source-*", context.allocator)
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    pkg_dir, pkg_dir_err := os.join_path({dir, "support"}, context.allocator)
    testing.expect_value(t, pkg_dir_err == nil, true)
    if pkg_dir_err != nil {
        return
    }
    defer delete(pkg_dir)
    mk_pkg_err := os.make_directory_all(pkg_dir)
    testing.expect_value(t, mk_pkg_err == nil, true)
    if mk_pkg_err != nil {
        return
    }

    pkg_path, pkg_path_err := os.join_path({pkg_dir, "support.kvist"}, context.allocator)
    testing.expect_value(t, pkg_path_err == nil, true)
    if pkg_path_err != nil {
        return
    }
    defer delete(pkg_path)
    pkg_source := `(package support)

(defn copy [xs: []int] -> [dynamic]int #force_inline
  (let [out (make [dynamic]int)]
    (for [x xs]
      (append (addr out) x))
    out))`
    pkg_write_err := os.write_entire_file_from_string(pkg_path, pkg_source)
    testing.expect_value(t, pkg_write_err == nil, true)
    if pkg_write_err != nil {
        return
    }

    main_path, main_path_err := os.join_path({dir, "main.kvist"}, context.allocator)
    testing.expect_value(t, main_path_err == nil, true)
    if main_path_err != nil {
        return
    }
    defer delete(main_path)
    main_source := `(package main)
(import runtime "base:runtime")
(import support "support")

(defn bad [xs: []int fallback: [dynamic]int flag: bool] -> [dynamic]int
  (with-temp-allocator [allocator]
    (let [out fallback]
      (if flag
        (set! out (support.copy xs)))
      out)))`
    main_write_err := os.write_entire_file_from_string(main_path, main_source)
    testing.expect_value(t, main_write_err == nil, true)
    if main_write_err != nil {
        return
    }

    _, err, ok := kvist.compile_path_with_map(main_path)
    testing.expect_value(t, ok, false)
    defer kvist.compile_error_delete(&err)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
}

@(test)
reject_returning_wrapped_owned_result_from_with_temp_allocator :: proc(t: ^testing.T) {
    source := `(package main)
(import runtime "base:runtime")

(defstruct Box [
  xs: [dynamic]int
])

(defn inc [x: int] -> int
  (+ x 1))

(defn bad [xs: []int] -> Box
  (with-temp-allocator [allocator]
    (Box :xs (arr.map inc xs))))`

    _, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, false)
    defer delete(err.message)
    testing.expect_value(t, err.message, "owned value cannot escape with-temp-allocator; allocate it outside the temp scope or copy it before returning")
}

@(test)
compile_transfers_owned_result_into_composite_literal :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Batch [
  values: [dynamic]int
])

(defn inc [x: int] -> int
  (+ x 1))

(defn make-batch [xs: []int] -> Batch
  (Batch :values (arr.map inc xs)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    delete(output)
}

@(test)
compile_transfers_owned_result_through_composite_wrapper :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Batch [
  values: [dynamic]int
])

(defn inc [x: int] -> int
  (+ x 1))

(defn wrap [values: [dynamic]int] -> Batch
  (Batch :values values))

(defn make-batch [xs: []int] -> Batch
  (wrap (arr.map inc xs)))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    delete(output)
}

@(test)
compile_binds_owned_result_from_both_if_branches :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn inc [x: int] -> int
  (+ x 1))

(defn choose-map [xs: []int, choose?: bool] -> [dynamic]int
  (let [values (if choose?
                 (arr.map inc xs)
                 (arr.map inc xs))]
    values))`

    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    delete(output)
}

@(test)
clean_discarded_regex_owned_results_from_alloc_shape :: proc(t: ^testing.T) {
    source := `(package main)
(import re "kvist:regex")

(defn bad-compile []
  (re.compile #"^a+$")
  (return))

(defn bad-match [compiled: re.Regex]
  (re.match compiled "aaa")
  (return))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, strings.contains(result.output, "re__compile :: #force_inline proc(pattern: re__Pattern) -> (value: re__Regex, err: re__Error)"), true)
    testing.expect_value(t, strings.contains(result.output, "re__match :: #force_inline proc(compiled: re__Regex, s: string) -> (capture: re__Capture, ok: bool)"), true)
    testing.expect_value(t, strings.contains(result.output, "#owned"), false)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "if kvist_thread_2 == nil {"), true)
    testing.expect_value(t, strings.contains(result.output, "rx.destroy(kvist_thread_1)"), true)
    testing.expect_value(t, strings.contains(result.output, "if kvist_thread_4 {"), true)
    testing.expect_value(t, strings.contains(result.output, "rx.destroy(kvist_thread_3)"), true)
}

@(test)
compile_cleans_explicitly_discarded_owned_multi_result :: proc(
    t: ^testing.T,
) {
    source := `(package main)
(import re "kvist:regex")

(defn demo []
  (discard (re.compile #"^a+$")))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "if kvist_thread_2 == nil {"), true)
    testing.expect_value(t, strings.contains(result.output, "rx.destroy(kvist_thread_1)"), true)
}

@(test)
clean_discarded_third_party_regex_owned_result_from_alloc_shape :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-owned-regex-package-*", context.allocator)
    testing.expect_value(t, dir_err == nil, true)
    if dir_err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir)

    pkg_dir, pkg_dir_err := os.join_path({dir, "support"}, context.allocator)
    testing.expect_value(t, pkg_dir_err == nil, true)
    if pkg_dir_err != nil {
        return
    }
    defer delete(pkg_dir)
    mk_pkg_err := os.make_directory_all(pkg_dir)
    testing.expect_value(t, mk_pkg_err == nil, true)
    if mk_pkg_err != nil {
        return
    }

    pkg_path, pkg_path_err := os.join_path({pkg_dir, "support.kvist"}, context.allocator)
    testing.expect_value(t, pkg_path_err == nil, true)
    if pkg_path_err != nil {
        return
    }
    defer delete(pkg_path)
    pkg_source := `(package support)
(import r "core:text/regex")

(def Regex r.Regular_Expression)
(def Error r.Error)

(defn compile [pattern: string] -> [value: Regex, err: Error] #force_inline
  (r.create pattern))`
    pkg_write_err := os.write_entire_file_from_string(pkg_path, pkg_source)
    testing.expect_value(t, pkg_write_err == nil, true)
    if pkg_write_err != nil {
        return
    }

    main_path, main_path_err := os.join_path({dir, "main.kvist"}, context.allocator)
    testing.expect_value(t, main_path_err == nil, true)
    if main_path_err != nil {
        return
    }
    defer delete(main_path)
    main_source := `(package main)
(import support "support")

(defn main []
  (support.compile #"^a+$")
  (return))`
    main_write_err := os.write_entire_file_from_string(main_path, main_source)
    testing.expect_value(t, main_write_err == nil, true)
    if main_write_err != nil {
        return
    }

    result, err, ok := kvist.compile_path_with_map(main_path)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, strings.contains(result.output, "support__compile :: #force_inline proc(pattern: string) -> (value: support__Regex, err: support__Error)"), true)
    testing.expect_value(t, strings.contains(result.output, "return r.create(pattern)"), true)
    testing.expect_value(t, strings.contains(result.output, "#owned"), false)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "if kvist_thread_2 == nil {"), true)
    testing.expect_value(t, strings.contains(result.output, "r.destroy(kvist_thread_1)"), true)
}

@(test)
compile_deletes_discarded_owned_result_inside_discard :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn make-values [] -> [dynamic]int
  (make [dynamic]int))

(defn demo []
  (discard (make-values)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, result.ownership_plan_adoptions, 1)
    testing.expect_value(t, strings.contains(result.output, "kvist_thread_1 := make_values()"), true)
    testing.expect_value(t, strings.contains(result.output, "delete(kvist_thread_1)"), true)
}

@(test)
compile_does_not_warn_for_owned_local_transferred_into_final_composite :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Box [
  xs: [dynamic]int
])

(defn demo [] -> Box
  (let [xs (arr.empty int)]
    (Box :xs xs)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "kvist_owner"), false)
}

@(test)
compile_does_not_warn_for_owned_local_transferred_into_later_composite_binding :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Box [
  xs: [dynamic]int
])

(defn demo [] -> int
  (let [xs (arr.empty int)
        box (Box :xs xs)]
    (defer (delete box.xs))
    (count box.xs)))

(defn managed-alias [] -> int
  (let [xs (arr.empty int) :defer
        box (Box :xs xs)]
    (arr.push! xs 1)
    (count box.xs)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "kvist_owner"), false)
}

@(test)
compile_does_not_warn_for_owned_local_transferred_into_returned_composite :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Box [
  xs: [dynamic]int
])

(defn demo [] -> Box
  (let [xs (arr.empty int)]
    (return (Box :xs xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
}

@(test)
compile_does_not_warn_for_owned_local_deleted_in_all_if_branches :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [flag: bool]
  (let [xs (arr.empty int)]
    (if flag
      (delete xs)
      (delete xs))
    (println 1)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
}

@(test)
compile_warns_for_owned_local_used_after_deleted_in_all_if_branches :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [flag: bool]
  (let [xs (arr.empty int)]
    (if flag
      (delete xs)
      (delete xs))
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(t, result.warnings[0].message, "owned local xs is used after ownership transfer")
        testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Use_After_Transfer)
        testing.expect_value(t, result.warnings[0].confidence, kvist.Compile_Warning_Confidence.Definite)
    }
}

@(test)
compile_warns_for_owned_local_used_after_deleted_in_all_type_case_branches :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defstruct Connected [
  id: int
])

(defstruct Disconnected [
  reason: string
])

(defunion Event [
  connected: Connected
  disconnected: Disconnected
])

(defn demo [event: Event]
  (let [xs (arr.empty int)]
    (case event
      (Connected _) (delete xs)
      (Disconnected _) (delete xs)
      (delete xs))
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(t, result.warnings[0].message, "owned local xs is used after ownership transfer")
        testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Use_After_Transfer)
        testing.expect_value(t, result.warnings[0].confidence, kvist.Compile_Warning_Confidence.Definite)
    }
}

@(test)
compile_warns_conservatively_for_use_after_transfer_in_one_branch :: proc(
    t: ^testing.T,
) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [flag: bool]
  (let [xs (arr.empty int)]
    (if flag
      (delete xs)
      (println 1))
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(
            t,
            result.warnings[0].message,
            "owned local xs is used after ownership transfer",
        )
        testing.expect_value(
            t,
            result.warnings[0].code,
            kvist.Compile_Warning_Code.Ownership_Use_After_Transfer,
        )
        testing.expect_value(
            t,
            result.warnings[0].confidence,
            kvist.Compile_Warning_Confidence.Conservative,
        )
    }
}

@(test)
compile_automatically_cleans_up_owned_local_in_remaining_if_branch :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [flag: bool]
  (let [xs (arr.empty int)]
    (if flag
      (delete xs)
      (println 1))
    (println 2)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, result.ownership_plan_adoptions, 1)
    testing.expect_value(t, strings.contains(result.output, "if kvist_owner^ { delete(kvist_place^) }"), true)
    testing.expect_value(t, strings.contains(result.output, "delete(xs)\n        kvist_owner_1 = false"), true)
}

@(test)
compile_automatically_cleans_up_owned_local_after_conditional_call_transfer :: proc(
    t: ^testing.T,
) {
    source := `(package main)
(import arr "kvist:arr")

(defn consume [values: [dynamic]int] -> int
  (let [n (count values)]
    (delete values)
    n))

(defn demo [flag: bool]
  (let [xs (arr.empty int)]
    (if flag
      (println (consume xs))
      (println 1))
    (println 2)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, result.ownership_plan_adoptions, 1)
    testing.expect_value(t, strings.contains(result.output, "if kvist_owner^ { delete(kvist_place^) }"), true)
    testing.expect_value(t, strings.contains(result.output, "consume((proc(kvist_value: [dynamic]int, kvist_owner: ^bool)"), true)
    testing.expect_value(t, strings.contains(result.output, "kvist_owner^ = false; return kvist_value"), true)
}

@(test)
compile_warns_for_overwritten_owned_local :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo []
  (let [xs (arr.empty int 1)]
    (set! xs (arr.empty int))
    (defer (delete xs))
    (println 1)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(t, result.warnings[0].message, "owned local xs is overwritten before cleanup; delete it or return it before set!")
        testing.expect_value(
            t,
            result.warnings[0].code,
            kvist.Compile_Warning_Code.Ownership_Overwrite,
        )
        testing.expect_value(
            t,
            result.warnings[0].confidence,
            kvist.Compile_Warning_Confidence.Definite,
        )
    }
}

@(test)
compile_warns_conservatively_for_overwrite_after_conditional_transfer :: proc(
    t: ^testing.T,
) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [release?: bool]
  (let [xs (arr.empty int 1)]
    (if release?
      (delete xs)
      (println 1))
    (set! xs (arr.empty int))
    (defer (delete xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(
            t,
            result.warnings[0].code,
            kvist.Compile_Warning_Code.Ownership_Overwrite,
        )
        testing.expect_value(
            t,
            result.warnings[0].confidence,
            kvist.Compile_Warning_Confidence.Conservative,
        )
    }
}

@(test)
compile_warns_definitely_for_unreleased_owned_replacement :: proc(
    t: ^testing.T,
) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo []
  (let [xs (arr.empty int 1)]
    (set! xs (arr.empty int))
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 2)
    testing.expect_value(t, result.ownership_plan_adoptions, 0)
    unreleased := 0
    overwritten := 0
    for warning in result.warnings {
        if warning.code == .Ownership_Unreleased_Local {
            unreleased += 1
            testing.expect_value(
                t,
                warning.confidence,
                kvist.Compile_Warning_Confidence.Definite,
            )
        }
        if warning.code == .Ownership_Overwrite {
            overwritten += 1
        }
    }
    testing.expect_value(t, unreleased, 1)
    testing.expect_value(t, overwritten, 1)
}

@(test)
compile_warns_conservatively_for_owned_local_released_on_one_path :: proc(
    t: ^testing.T,
) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [release?: bool]
  (let [xs (arr.empty int)]
    (delete xs)
    (set! xs (arr.empty int))
    (if release?
      (delete xs)
      (println (count xs)))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(
            t,
            result.warnings[0].code,
            kvist.Compile_Warning_Code.Ownership_Unreleased_Local,
        )
        testing.expect_value(
            t,
            result.warnings[0].confidence,
            kvist.Compile_Warning_Confidence.Conservative,
        )
    }
}

@(test)
compile_warns_for_use_after_ownership_transfer :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo []
  (let [xs (arr.empty int)]
    (delete xs)
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(t, result.warnings[0].message, "owned local xs is used after ownership transfer")
        testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Use_After_Transfer)
        testing.expect_value(t, result.warnings[0].confidence, kvist.Compile_Warning_Confidence.Definite)
    }
}

@(test)
multi_return_may_read_an_earlier_transferred_result :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn values-and-valid [] -> [values: [dynamic]int, valid: bool]
  (let [values (arr.empty int)]
    (return values (= (count values) 0))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(
        t,
        strings.contains(result.output, "return values, (len(values)) == (0)"),
        true,
    )
    testing.expect_value(t, strings.contains(result.output, "defer delete(values)"), false)
}

@(test)
compile_warns_for_use_after_transfer_inside_branch :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo [flag: bool]
  (let [xs (arr.empty int)]
    (if flag
      (do
        (delete xs)
        (println (count xs)))
      (delete xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(t, result.warnings[0].message, "owned local xs is used after ownership transfer")
    }
}

@(test)
compile_warns_for_direct_append_ownership_transfer :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn demo []
  (let [dst (arr.empty [dynamic]int) :defer
        xs (arr.empty int)]
    (append (addr dst) xs)
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(t, result.warnings[0].message, "owned local xs is used after ownership transfer")
    }
}

@(test)
compile_warns_for_use_after_named_ownership_transfer :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn consume [value: [dynamic]int]
  (delete value))

(defn demo []
  (let [xs (arr.empty int)]
    (consume :value xs)
    (println (count xs))))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect_value(
            t,
            result.warnings[0].code,
            kvist.Compile_Warning_Code.Ownership_Use_After_Transfer,
        )
        testing.expect_value(
            t,
            result.warnings[0].confidence,
            kvist.Compile_Warning_Confidence.Definite,
        )
    }
}

@(test)
compile_allows_managed_local_reuse_after_struct_store :: proc(t: ^testing.T) {
    source := `(package main)

(defstruct Box [
  value: Data
])

(defn demo []
  (let [value: Data {:answer 42}
        box (Box :value value)]
    (println (count value))
    (discard box)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "})(&value, &kvist_owner_"), true)
}

@(test)
compile_does_not_treat_generated_append_names_as_ownership_transfer :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(foreign-import support "support")

(defn demo []
  (let [dst (arr.empty [dynamic]int) :defer
        xs (arr.empty int)]
    (support__append (addr dst) xs)
    (println (count xs))
    (delete xs)))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
}

@(test)
compile_deletes_discarded_owned_result :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")

(defn make-values [] -> [dynamic]int
  (make [dynamic]int))

(defn demo []
  (make-values)
  (println 1))`

    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.contains(result.output, "kvist_thread_1 := make_values()"), true)
    testing.expect_value(t, strings.contains(result.output, "delete(kvist_thread_1)"), true)
}

@(test)
lifetime_inference_revisits_forward_calls_and_selected_overloads :: proc(t: ^testing.T) {
    // Both consuming procedures are declared after their callers. The first
    // procedure needs another visit after the second one learns its contract.
    source := `(package main)
(defn outer [xs: [dynamic]int] (inner xs))
(defn inner [xs: [dynamic]int] (consume xs))
(defn consume [xs: [dynamic]int] (delete xs))
(defn recurse [xs: [dynamic]int] (loop-back xs))
(defn loop-back [xs: [dynamic]int] (recurse xs))
(defn pass-data [value: Data] (take-any value))
(defn pass-arr [xs: [dynamic]int] (take-any xs))
(def take-any (overload take-data peek-arr))
(defn take-data [value: Data] (data.release value))
(defn peek-arr [xs: [dynamic]int] (println (count xs)))
(defn data-forward [value: Data] -> Data value)`
    output, err, ok := kvist.lifetimes_source(source)
    testing.expect(t, ok)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    for expected in ([]string{
        "(outer [xs: [dynamic]int])\n  xs: consumed",
        "(inner [xs: [dynamic]int])\n  xs: consumed",
        "(recurse [xs: [dynamic]int])\n  xs: borrowed",
        "(loop-back [xs: [dynamic]int])\n  xs: borrowed",
        "(pass-data [value: Data])\n  value: consumed",
        "(pass-arr [xs: [dynamic]int])\n  xs: borrowed",
        "value: borrowed; no consuming path",
    }) {
        testing.expect(t, strings.contains(output, expected), expected)
    }
}

@(test)
reject_consuming_callback_when_the_proc_type_loses_the_transfer :: proc(t: ^testing.T) {
    prefix :: `(package main)
(defn drop-buffer [ys: [dynamic]int] (delete ys))
(defn forward [values: [dynamic]int] (drop-buffer values))
(defn number [value: int] (println value))
(def visit (overload drop-buffer number))
(defn apply [f: (fn [xs: [dynamic]int]), xs: [dynamic]int] (f xs))
(defn pass [f: $F, xs: [dynamic]int] (f xs))
(defn main [] (let [xs ([dynamic]int [1 2])] `
    for expr in ([]string{
        "(apply drop-buffer xs)",
        "(apply :f forward :xs xs)",
        "(apply visit xs)",
        "(let [f drop-buffer] (apply f xs))",
        "(apply (fn [x: [dynamic]int] (delete x)) xs)",
        "(let [f (fn [x: [dynamic]int] (delete x))] (apply f xs))",
        "(pass (fn [x: [dynamic]int] (delete x)) xs)",
        "(pass drop-buffer xs)",
        "(let [n 42] (apply (fn [x: [dynamic]int] (println n) (forward x)) xs))",
    }) {
        source := fmt.tprintf("%s%s))", prefix, expr)
        output, err, ok := kvist.compile_source(source)
        if ok { delete(output) }
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "callback inputs are borrowed"),
                        "%s produced %s", expr, err.message)
        testing.expect(t, err.span.start >= len(prefix) && err.span.end > err.span.start)
    }
}

@(test)
reject_data_array_cleanup_as_callback :: proc(t: ^testing.T) {
    source := `(package main)
(import d "kvist:data")
(defn apply-delete [f: (fn [xs: [dynamic]Data]), xs: [dynamic]Data] (f xs))
(defn main []
  (let [xs (make [dynamic]Data)]
    (d.append-retained! (addr xs) 1)
    (apply-delete d.delete-owned-array! xs)))`
    output, err, ok := kvist.compile_source(source)
    if ok { delete(output) }
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok)
    testing.expect_value(t, strings.contains(err.message, "callback consumes parameter values"), true)
    testing.expect_value(t, source[err.span.start:err.span.end], "d.delete-owned-array!")
}

@(test)
borrowed_callback_and_direct_consuming_calls_remain_valid :: proc(t: ^testing.T) {
    source :: `(package main)
(import d "kvist:data")
(defn drop-buffer [xs: [dynamic]int] (delete xs))
(defn inspect [xs: [dynamic]int] (println (len xs)))
(defn apply [f: (fn [xs: [dynamic]int]), xs: [dynamic]int] (f xs))
(defn number [value: int] (println value))
(def visit (overload drop-buffer number))
(defn apply-number [f: (fn [x: int])] (f 7))
(defn identity [x: Data] -> Data (return x))
(defn transform [f: (fn [x: Data] -> Data), x: Data] -> Data (f x))
(defn main []
  (let [xs ([dynamic]int [1]) :defer-with drop-buffer
        docs (make [dynamic]Data) :defer-with d.delete-owned-array!
        values (make [dynamic]Data)]
    (d.append-retained! (addr values) 1)
    (d.delete-owned-array! values)
    (let [drop-buffer inspect] (apply drop-buffer xs))
    (apply-number visit)
    (println (transform identity [1]))))`
    output, err, ok := kvist.compile_source(source)
    defer kvist.compile_error_delete(&err)
    defer delete(output)
    testing.expectf(t, ok, "%s", err.message)
    testing.expect(t, strings.contains(output, "defer drop_buffer(xs)"))
    testing.expect(t, strings.contains(output, "defer d__delete_owned_array_bang(docs)"))
}

@(test)
transform_steps_borrow_callback_inputs :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import d "kvist:data")
(defn project [x: Data] -> int (d.release x) 1)
(defn pick [x: Data] -> bool (d.release x) true)
(defn idx [i: int, x: Data] -> int (d.release x) i)
(defn keep-row [x: Data] -> [v: int, ok: bool] (d.release x) (return 1 true))
(defn add [acc: int, x: Data] -> int (d.release x) (+ acc 1))
(defn test [rows: []Data] (let [result `
    for expr in ([]string{
        "(into [dynamic]int (map project) rows)",
        "(into [dynamic]int (map (fn [x: Data] -> int (d.release x) 1)) rows)",
        "(into [dynamic]int (comp (filter pick) (map project)) rows)",
        "(into [dynamic]int (map-indexed idx) rows)",
        "(into [dynamic]int (keep keep-row) rows)",
        "(transduce (take 1) add 0 rows)",
        "(transduce (take 1) (fn [v: int, x: Data] -> int (d.release x) v) 0 rows)",
    }) {
        source := fmt.tprintf("%s%s] (println result)))", prefix, expr)
        output, err, ok := kvist.compile_source(source)
        if ok { delete(output) }
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, !ok && strings.contains(err.message, "callback inputs are borrowed"),
                        "%s produced %s", expr, err.message)
        testing.expect(t, err.span.start >= len(prefix) && err.span.end > err.span.start)
    }
}

@(test)
replacement_record_fields_are_live_without_assuming_cleanup :: proc(t: ^testing.T) {
    prelude :: `(package main)
(defstruct Row [items: [dynamic]int])
(defn fresh [] -> Row (Row (make [dynamic]int)))
(defn dispose [r: Row] (delete r.items))
(defn run [flag: bool, replacement: Row]
  (let [current (fresh)]
    (dispose current)
    `
    for test in ([]struct{expression: string, warn: bool}{
        {"(set! current (fresh))", false},
        {"(set! current replacement)", false},
        {"(let [other (fresh)] (set! current other))", false},
        {"(when flag (set! current (fresh)))", true},
        {"(set! current current)", true},
        {"(set! current (if flag (fresh) current))", true},
        {"(let [other (fresh)] (dispose other) (set! current other))", true},
        {"(set! current (fresh)) (dispose current)", true},
    }) {
        source := fmt.tprintf("%s%s (dispose current)))", prelude, test.expression)
        result, err, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, ok, err.message)
        if !ok { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        flagged := false
        for warning in result.warnings {
            if warning.code == .Ownership_Use_After_Transfer &&
               strings.contains(warning.message, "current.items") { flagged = true }
        }
        testing.expect(t, flagged == test.warn, test.expression)
        testing.expect(t, !strings.contains(result.output, "defer delete(current.items)"), result.output)
    }
}

@(test)
early_nil_array_exit_keeps_owned_tail_cleanup :: proc(t: ^testing.T) {
    source := `(package main)
(defn collect-valid [input: []int] -> [items: [dynamic]int, ok: bool]
  (let [out (make [dynamic]int)]
    (for [n input]
      (when (< n 0)
        (delete out)
        (return nil false))
      (append &out n))
    (return out true)))
(defn single [flag: bool] -> [dynamic]int
  (when flag (return nil))
  ([dynamic]int [1]))
(defn main []
  (let [[items valid] (collect-valid [1 2]) :defer
        other (single true)]
    (println items valid other)))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.count(result.output, "defer delete(items)"), 1)
    testing.expect_value(t, strings.contains(result.output, "(&other, &kvist_owner_"), true)
}

@(test)
nil_does_not_prove_ownership_of_borrowed_or_unrelated_results :: proc(t: ^testing.T) {
    source := `(package main)
(defn mixed [flag: bool, input: [dynamic]int] -> [items: [dynamic]int, ok: bool]
  (when flag (return nil false))
  (when (> (count input) 1) (return input true))
  (return ([dynamic]int [1]) true))
(defn wrong-slot [flag: bool, input: [dynamic]int] -> [items: [dynamic]int, other: []int]
  (when flag (return input nil))
  (return ([dynamic]int [1]) nil))
(defn only-nil [] -> [dynamic]int (return nil))
(defn main []
  (let [input ([dynamic]int [3 4])
        [xs ok] (mixed true input)
        [ys unused] (wrong-slot true input)
        empty (only-nil)]
    (println xs ys empty)))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect_value(t, ok, true)
    if !ok {
        defer kvist.compile_error_delete(&err)
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    expected := []string{"(mixed true input)", "(wrong-slot true input)"}
    testing.expect_value(t, len(result.warnings), len(expected))
    if len(result.warnings) != len(expected) { return }
    for warning, i in result.warnings {
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Automatic_Cleanup_Skipped)
        testing.expect_value(t, warning.confidence, kvist.Compile_Warning_Confidence.Conservative)
        testing.expect_value(t, source[warning.span.start:warning.span.end], expected[i])
    }
    unowned := []string{"xs", "ys", "empty"}
    for name in unowned {
        testing.expect_value(t, strings.contains(result.output, fmt.tprintf("(&%s, &kvist_owner_", name)), false)
        testing.expect_value(t, strings.contains(result.output, fmt.tprintf("delete(%s)", name)), false)
    }
}

@(test)
destructured_managed_assignment_releases_the_previous_value :: proc(t: ^testing.T) {
    source := `(package main)
(import arr "kvist:arr")
(defn pair [x: $T] -> [value: T, ok: bool] (return x true))
(defn replace-managed [d: Data] -> Data
  (let [[item found] (pair d)]
    (set! item [9])
    item))
(defn fresh [] -> [value: [dynamic]int, ok: bool] (return (arr.empty int) true))
(defn replace-native []
  (let [[items found] (fresh)]
    (set! items (arr.empty int))
    (defer (delete items))
    (println found)))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    if !ok { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)

    testing.expect(t, strings.contains(result.output, "kvist_data_move_assign(&(item),"))
    testing.expect(t, len(result.warnings) == 1)
    if len(result.warnings) == 1 {
        testing.expect(t, result.warnings[0].code == .Ownership_Overwrite)
        testing.expect(t, strings.contains(result.warnings[0].message, "owned local items is overwritten"))
    }
}

@(test)
unchanged_generic_result_preserves_native_array_owner :: proc(t: ^testing.T) {
    source :: `(package main)
(defn same [native-value: $Item] -> Item native-value)
(defn build [] -> [dynamic]int
  (let [owner (make [dynamic]int 1)
        alias (same :native-value owner)]
    alias))
(defn probe [xs: [dynamic]int] -> int
  (let [borrowed (same xs)
        nested (same :native-value (same (make [dynamic]int 2)))
        owner (build)
        alias (same owner)]
    (+ (len borrowed) (len nested) (len alias))))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "borrowed := same(xs)"))
    testing.expect(t, strings.contains(output, "alias := same(native_value = owner)"))
    testing.expect(t, !strings.contains(output, "defer delete(kvist_thread_"))
    testing.expect_value(t, strings.count(output, "(&nested, &kvist_owner_"), 1)
    testing.expect_value(t, strings.count(output, "(&owner, &kvist_owner_"), 1)
    testing.expect_value(t, strings.count(output, "delete(kvist_place^)"), 2)
}
