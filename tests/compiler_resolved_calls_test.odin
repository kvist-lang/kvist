package tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
direct_return_call_mapping_is_per_node_and_scope :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn pass [native-value: $Item] -> Item native-value)
(defn other [x: $Item] -> Item (if true x x))
(defn run [xs: []int] -> []int (pass :native-value (pass xs)))
(defn choose [n: int] -> int (other n))`
    forms, read_err, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, read_err.message) { return }
    program, parse_err, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, parse_err.message) { return }
    // A macro may give both calls the same source span.
    outer := program.decls[3].proc_decl.body[0]
    outer.items[2].span = outer.span
    outer.items[2].items[0].span = outer.items[0].span
    ir, issue, lowered := kvist.lower_program(program)
    if !testing.expect(t, lowered, issue.message) { return }
    testing.expect_value(t, len(ir.direct_returns), 2)
    e := kvist.Emitter{decls = ir.decls[:], direct_returns = ir.direct_returns}
    kvist.bind_local_type(&e, "xs", "[]int")
    named := ir.decls[3].proc_decl.body[0]
    positional := named.items[2]
    for call, index in ([]kvist.CST_Form{positional, named}) {
        fact, found := ir.direct_returns[&call.items[1]]
        if !testing.expect(t, found) { return }
        testing.expect_value(t, fact.target, 1)
        testing.expect_value(t, fact.slot, index+1)
        _, decl, slot := kvist.resolve_source_call(&e, "pass", call.items[1:])
        if !testing.expect(t, decl == &ir.decls[1].proc_decl) { return }
        testing.expect_value(t, slot, fact.slot)
        resolution := kvist.keyword_args_call_resolution(&e, decl, call.items[1:])
        testing.expect_value(t, resolution.split, index-1)
        ty, known := kvist.obvious_form_type(&e, call)
        testing.expect(t, known && ty == "[]int", ty)
        origin, forwarded := kvist.forwarded_generic_argument(&e, call)
        testing.expect(t, forwarded && origin.text == "xs")
    }
    // The keyword labels the argument. It cannot be a value or an owner.
    testing.expect(t, !kvist.call_arg_transfers_owned_result(&e, named, 1))
    _, keyword := kvist.call_arg_expected_type(&e, named, 1)
    testing.expect(t, !keyword)
    expected, actual := kvist.call_arg_expected_type(&e, named, 2)
    testing.expect(t, actual && expected == "$Item", expected)
    // Reuse in another scope cannot turn a callback into the global proc.
    kvist.bind_local_type(&e, "pass", "proc(x: []int) -> int")
    _, target, slot := kvist.resolve_source_call(&e, "pass", positional.items[1:])
    testing.expect(t, target == nil && slot == 0)
    _, forwarded := kvist.forwarded_generic_argument(&e, positional)
    testing.expect(t, !forwarded)
    testing.expect(t, !kvist.call_arg_transfers_owned_result(&e, positional, 1))
}

@(test)
direct_return_call_preserves_source_location_across_consumers :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "kvist-origins-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    source := `(package main)
(import arr "kvist:arr")
(defn pass [native-value: $Item] -> Item native-value)
(defn local [pass: (fn [x: int] -> int)] -> int (pass 1))
(defn work []
  (let [xs (arr.dynamic int [1 2 3]) :defer
        view (arr.slice xs 0 1)
        alias (pass :native-value (pass view))]
    (arr.push! xs 4)
    (println alias[0])))
(defn fresh [] -> int
  (let [items (pass :native-value (make [dynamic]int 1))] (len items)))`
    path := fmt.tprintf("%s/main.kvist", dir)
    testing.expect(t, os.write_entire_file_from_string(path, source) == nil)
    result, failure, compiled := kvist.compile_path_with_map(path)
    defer kvist.compile_error_delete(&failure)
    if !testing.expect(t, compiled, failure.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    offset := strings.index(result.output, "alias := pass(native_value = pass(view))")
    if !testing.expect(t, offset >= 0) { return }
    line := strings.count(result.output[:offset], "\n")+1
    entry, mapped := kvist.source_map_entry_for_generated_line(result.source_map[:], line)
    if !testing.expect(t, mapped) { return }
    testing.expect_value(t, source[entry.source_span.start:entry.source_span.end], "(pass :native-value (pass view))")
    if !testing.expect_value(t, len(result.warnings), 1) { return }
    testing.expect_value(t, result.warnings[0].code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
    testing.expect_value(t, result.warnings[0].span.start, strings.index(source, "alias[0]"))
    info, issue, ok := kvist.lifetimes_calls_path(path)
    defer delete(info)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(info, "\tforward\t"), 3)
    testing.expect(t, strings.contains(info, "\t12\t16\tpass\tforward\tpass\t"), info)
    testing.expect(t, !strings.contains(info, "kvist_thread_"), info)
    testing.expect_value(t, strings.count(result.output, "(&items, &kvist_owner_"), 1)
    testing.expect(t, strings.contains(info, "\t8\t16\tpass\tforward\tpass\t"), info)
    testing.expect(t, strings.contains(info, "\t8\t36\tpass\tforward\tpass\t"), info)
    testing.expect(t, strings.contains(info, "\t3\t7\tpass\tresult is argument 1 (view)"), info)
}
