package tests

import "base:runtime"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Use the lowered call so the test can compare the exact same program
// with ordinary destructuring. Normal destructures retain existing policy.
try_lifecycle_program :: proc(t: ^testing.T, source: string, mark: bool, reject := false) -> string {
    forms, read_err, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, read_err.message) { return "" }
    wrapper := forms[len(forms)-1].form
    binding := wrapper.items[len(wrapper.items)-1].items[1]
    binding.items[1].try_operand = mark
    program, parse_err, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, parse_err.message) { return "" }
    ir, issue, lowered := kvist.lower_program(program)
    if !testing.expect(t, lowered, issue.message) { return "" }
    code, err, ok := kvist.emit_ir_program(ir)
    if reject {
        testing.expect(t, !ok && strings.contains(err.message, "try cannot prove cleanup"), err.message)
    } else {
        testing.expect(t, ok, err.message)
    }
    return code
}

@(test)
try_array_result_cleanup_tracks_only_proven_owned_slots :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn read [input: []int success: bool] -> [a: [dynamic]int b: []int ok: bool]
  (if (not success)
    (return ([dynamic]int [5 6]) input false))
  (let [out (make [dynamic]int)]
    (append &out 7)
    (return out input true)))
(defn use [input: []int success: bool] -> [n: int good: bool]
  (let [[owned borrowed status] (read input success)]
    (if (not status) (do (set! good status) (return)))
    (return (+ (len owned) (len borrowed)) true)))`
    for mark in ([]bool{false, true}) {
        code := try_lifecycle_program(t, source, mark)
        testing.expect(t, strings.count(code, "delete(owned)") == (1 if mark else 0), code)
        testing.expect(t, !strings.contains(code, "delete(borrowed)"), code)
    }
}

@(test)
try_array_result_transfer_releases_only_the_discarded_partial :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn read [success: bool] -> [a: [dynamic]int ok: bool]
  (return ([dynamic]int [5 6]) success))
(defn forward [success: bool] -> [out: [dynamic]int good: bool]
  (let [[xs status] (read success)]
    (if (not status) (do (set! good status) (return)))
    (return xs true)))`
    code := try_lifecycle_program(t, source, true)
    testing.expect(t, strings.count(code, "delete(xs)") == 1, code)
    testing.expect(t, !strings.contains(code, "defer delete(xs)"), code)
    testing.expect(t, strings.index(code, "delete(xs)") < strings.index(code, "return xs"), code)
}

@(test)
try_array_result_never_frees_a_borrowed_alternative :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn read [input: [dynamic]int success: bool] -> [a: [dynamic]int ok: bool]
  (if success (return ([dynamic]int [7]) true))
  (return input false))
(defn use [input: [dynamic]int success: bool] -> [n: int good: bool]
  (let [[xs status] (read input success)]
    (if (not status) (do (set! good status) (return)))
    (return (len xs) true)))`
    code := try_lifecycle_program(t, source, true, reject = true)
    testing.expect(t, !strings.contains(code, "delete(xs)"), code)
}

@(test)
try_zero_return_requires_an_untouched_named_result :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    for before in ([]string{"", "(set! data input)", "(mutate &data)"}) {
        source := strings.concatenate({`(package main)
(defn collect [input: [dynamic]int success: bool] -> [data: [dynamic]int good: bool]
  `, before, `
  (let [out (make [dynamic]int)]
    (append &out 1)
    (if (not success) (do (set! good false) (return)))
    (return out true)))
(defn use [input: [dynamic]int]
  (let [[xs status] (collect input false) :defer]
    (println xs status)))`})
        forms, read_err, read := kvist.read_top_forms(source)
        if !testing.expect(t, read, read_err.message) { return }
        collect := forms[1].form
        body := collect.items[len(collect.items)-1]
        exit := &body.items[3].items[2].items[2]
        testing.expect(t, kvist.decl_head_name(exit^) == "return")
        exit.try_operand = true
        program, parse_err, parsed := kvist.parse_program(forms[:])
        if !testing.expect(t, parsed, parse_err.message) { return }
        ir, issue, lowered := kvist.lower_program(program)
        if !testing.expect(t, lowered, issue.message) { return }
        result, err, ok := kvist.emit_ir_program_with_source_map(ir)
        if !testing.expect(t, ok, err.message) { return }
        found := false
        for warning in result.warnings {
            if warning.code == .Ownership_Automatic_Cleanup_Skipped { found = true }
        }
        testing.expect(t, found == (before != ""), result.output)
    }
}
