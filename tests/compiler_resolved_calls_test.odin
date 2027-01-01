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

@(test)
storage_evidence_follows_the_argument_and_guard :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defstruct Row [items: [dynamic]int])
(defn finish [dry?: bool row: Row]
  (if dry? (return) (delete row.items)))
(defn consume [dry?: bool row: Row] (finish :row row :dry? dry?))`
    forms, read_err, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, read_err.message) { return }
    program, parse_err, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, parse_err.message) { return }
    ir, issue, lowered := kvist.lower_program(program)
    if !testing.expect(t, lowered, issue.message) { return }
    e := kvist.Emitter{decls = ir.decls[:], direct_returns = ir.direct_returns}
    e.decls[2].source_file = source
    form := e.decls[3].proc_decl.body[0]
    call := kvist.direct_arguments(&e, form)
    if !testing.expect(t, call.decl == &e.decls[2].proc_decl) { return }
    arg := kvist.call_argument(call, 1)
    fact := kvist.argument_storage(&e, arg, "items")
    testing.expect_value(t, fact.argument.slot, 1)
    testing.expect_value(t, fact.argument.actual, 1)
    testing.expect_value(t, kvist.call_argument(call, 3).slot, 0)
    testing.expect_value(t, fact.argument.site.start, form.items[2].span.start)
    testing.expect_value(t, fact.field, "items")
    testing.expect(t, fact.kind == .Conditional_Delete)
    testing.expect(t, fact.guard.when_false)
    testing.expect_value(t, fact.guard.decl_index, 2)
    testing.expect_value(t, source[fact.guard.span.start:fact.guard.span.end], "dry?")
    testing.expect(t, kvist.argument_storage(&e, arg, "another").kind == .Unknown)
    for i in ([]int{-1, 0, 2, 4}) {
        other := kvist.call_argument(call, i)
        testing.expect(t, other.decl == nil && other.slot == -1)
        testing.expect(t, kvist.argument_storage(&e, other, "items").kind == .Unknown)
    }
    kvist.bind_local_type(&e, "finish", "proc(dry: bool, row: Row)")
    hidden := kvist.call_argument(kvist.direct_arguments(&e, form), 1)
    testing.expect(t, hidden.decl == nil && hidden.site == arg.site)
    testing.expect(t, kvist.argument_storage(&e, hidden, "items").kind == .Unknown)
}

@(test)
storage_evidence_distinguishes_iteration_disposal_and_transfer :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(package main)
(defn finish [other: int xs: [dynamic]int] (for [x xs] (println x)) (delete xs))
(defn sum [n: int source: map[int]int] -> int
  (let [acc n] (for [k v source] (set! acc (+ acc v))) acc))
(defn pass [xs: [dynamic]int] -> [dynamic]int xs)
(defn run [rows: [dynamic]int m: map[int]int]
  (finish :xs rows :other 7) (sum 0 m) (pass rows))`
    forms, read_err, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, read_err.message) { return }
    program, parse_err, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, parse_err.message) { return }
    ir, issue, lowered := kvist.lower_program(program)
    if !testing.expect(t, lowered, issue.message) { return }
    e := kvist.Emitter{decls = ir.decls[:], direct_returns = ir.direct_returns}
    body := e.decls[4].proc_decl.body
    release := kvist.direct_arguments(&e, body[0])
    fact := kvist.argument_storage(&e, kvist.call_argument(release, 1))
    testing.expect(t, fact.kind == .Delete)
    if !testing.expect_value(t, len(fact.before_delete), 1) { return }
    testing.expect(t, kvist.is_symbol(fact.before_delete[0].items[0], "for"))
    testing.expect(t, kvist.argument_storage(&e, kvist.call_argument(release, 3)).kind == .Unknown)
    reader := kvist.direct_arguments(&e, body[1])
    testing.expect(t, kvist.argument_storage(&e, kvist.call_argument(reader, 1)).kind == .Read)
    // Use the contract selected during specialization. A consuming procedure
    // can return the buffer without deleting it.
    e.decls[3].proc_decl.params[0].ownership = .Owned
    pass := kvist.direct_arguments(&e, body[2])
    moved := kvist.argument_storage(&e, kvist.call_argument(pass, 0))
    testing.expect(t, moved.kind == .Consume && len(moved.before_delete) == 0)
}

@(test)
keyword_values_share_parameter_slots_and_deferred_cleanup :: proc(t: ^testing.T) {
    for sample in ([]struct{args, emitted: string}{
        {":example a", "keyword(\":example\"), a, false"},
        {"(keyword :example) a", "keyword(keyword(\":example\")), a, false"},
        {":mode :example :rows a", "mode = keyword(\":example\"), rows = a, detail = false"},
        {":example a :detail true", "keyword(\":example\"), a, detail = true"},
    }) {
        source := fmt.tprintf(`(package main)
(defn finish [mode: keyword rows: [dynamic]int detail: bool :default false] (delete rows))
(defn main []
  (let [a (make [dynamic]int)]
    (delete a)
    (set! a (make [dynamic]int 2))
    (defer (finish %s))))`, sample.args)
        result, issue, ok := kvist.compile_source_with_map(source)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        testing.expectf(t, len(result.warnings) == 0, "%s: %v", sample.args, result.warnings)
        testing.expect(t, strings.contains(result.output, fmt.tprintf("defer finish(%s)", sample.emitted)), result.output)
        locals, err, inspected := kvist.lifetimes_locals_source("main.kvist", source)
        defer delete(locals)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, inspected, err.message) { continue }
        testing.expect_value(t, strings.count(locals, "\tmain\ta\t4\t9\tdefer\ta"), 1)
    }
}

@(test)
ambiguous_keyword_call_has_no_parameter_contract :: proc(t: ^testing.T) {
    source :: `(package main)
(defn pick [mode: keyword value: keyword :default :other] -> keyword mode)
(defn example [] -> keyword (pick :mode :tag))`
    output, failure, compiled := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, !compiled && strings.contains(failure.message, "keyword arguments are ambiguous"), failure.message)

    original := context.allocator
    defer { context.allocator = original }
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, read_err, read := kvist.read_top_forms(source)
    if !testing.expect(t, read, read_err.message) { return }
    program, parse_err, parsed := kvist.parse_program(forms[:])
    if !testing.expect(t, parsed, parse_err.message) { return }
    ir, issue, lowered := kvist.lower_program(program)
    if !testing.expect(t, lowered, issue.message) { return }
    e := kvist.Emitter{decls = ir.decls[:], direct_returns = ir.direct_returns}
    form := ir.decls[2].proc_decl.body[0]
    call := kvist.direct_arguments(&e, form)
    for _, i in call.actuals {
        testing.expect_value(t, kvist.call_argument(call, i).slot, -1)
        _, known := kvist.call_arg_expected_type(&e, form, i+1)
        testing.expect(t, !known)
    }
}

@(test)
keyword_value_counts_as_a_borrow_argument :: proc(t: ^testing.T) {
    for sample in ([]struct{args, report: string}{
        {":example a", "argument 2 (a)"},
        {":mode :example :rows a", "argument 2 (a)"},
        {":rows a :mode :example", "argument 1 (a)"},
    }) {
        source := fmt.tprintf(`(package main)
(defn pick [mode: keyword rows: []int] -> []int rows)
(defn actual [a: []int] -> []int (pick %s))`, sample.args)
        rows, issue, ok := kvist.lifetimes_calls_source("main.kvist", source)
        defer delete(rows)
        defer kvist.compile_error_delete(&issue)
        if !testing.expect(t, ok, issue.message) { continue }
        testing.expect(t, strings.contains(rows, fmt.tprintf("result may borrow %s", sample.report)), rows)
    }
}
