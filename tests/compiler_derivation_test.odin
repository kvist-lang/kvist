package tests

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
derivation_opt_in_preserves_existing_macro_names :: proc(t: ^testing.T) {
    when kvist.EXPERIMENTAL_DERIVATION { return }
    code, err, ok := kvist.compile_source(`(package main)
(defmacro derive [x] x)
(defn value [] -> int (derive 42))`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok, err.message)
    testing.expect(t, strings.contains(code, "return 42"))
}

@(test)
derivation_reads_ordered_syntax_after_ordinary_expansion :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    source := `(package main)
(defmacro declare [T] (quasiquote (defstruct (unquote T) "Doc"
  [hello-world: int :default 3, ids : []int, test: fn [x: int] -> bool])))
(defmacro describe [T f]
  (let [fields (struct-fields T)]
    (quasiquote (defn (unquote f) [] -> string
      (unquote (str (source (first fields)) "/" (source (nth fields 1)) "/" (source (nth fields 2))))))))
(derive describe Row summary)
(declare Row)`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect(t, strings.contains(result.output, "[hello-world int]/[ids []int]/[test fn [x: int] -> bool]"))
    at := strings.index(source, "(derive ")
    found := false
    for entry in result.source_map {
        if entry.source_span.start == at { found = true }
    }
    testing.expect(t, found)
}

@(test)
derivation_borrows_no_mutable_field_syntax :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    source := `(defstruct Example [item-id: int :default 42, table: (map string int)])`
    forms, _, read := kvist.read_top_forms(source)
    if !testing.expect(t, read) { return }
    members := forms[0].form.items[2]
    syntax: [dynamic]kvist.CST_Form
    _, failure, parsed := kvist.parse_defstruct_fields(members, &syntax)
    if !testing.expect(t, parsed, failure.message) { return }
    if !testing.expect_value(t, len(syntax), 2) { return }
    for row, i in syntax {
        testing.expect_value(t, len(row.items), 2)
        testing.expect_value(t, source[row.span.start:row.span.end], "item-id: int" if i == 0 else "table: (map string int)")
    }
    testing.expect_value(t, syntax[0].items[0].text, "item-id")
    syntax[1].items[1].items[1].text = "changed"
    testing.expect_value(t, members.items[5].items[1].text, "string")
}

@(test)
derivation_supports_enums_and_delegation :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    source := `(package main)
(defenum Status {:OK 200 :Not-Found 404})
(defenum- Letter [First Second])
(defmacro name-at [T f i]
  (quasiquote (defn (unquote f) [] -> string (unquote (name (nth (enum-variants T) i))))))
(defmacro second-label [T f]
  (quasiquote (derive name-at (unquote T) (unquote f) 1)))
(derive second-label Status status)
(derive second-label Letter letter)`
    code, err, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(code, "Not-Found") && strings.contains(code, "Second"))
}

@(test)
derivation_rejects_cycles_ambiguous_output_and_unrelated_reads :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    prefix := `(package main)
(defstruct A [x: int])
(defstruct B [y: bool])
(defenum Tag [On Off])
(defmacro inspect [T name] (struct-fields T))
(defmacro wrong [T name] (struct-fields 'B))
(defmacro labels [T name] (enum-variants T))
(defmacro other [T name] '(defn surprise [] -> int 42))
(defmacro empty [T name] (forms))
(defmacro left [T f] (quasiquote (derive right (unquote T) (unquote f))))
(defmacro right [T f] (quasiquote (derive left (unquote T) (unquote f))))
`
    for pair in ([][2]string{
        {"(derive)", "expected (derive"},
        {"(derive inspect A)", "expected (derive"},
        {"(derive inspect [] f)", "expected (derive"},
        {"(derive inspect Missing f)", "visible defstruct or defenum"},
        {"(derive absent A f)", "derive expects a macro"},
        {"(derive inspect Tag f)", "expects a defstruct"},
        {"(derive labels A f)", "expects a defenum"},
        {"(derive wrong A f)", "only inspect the requested type"},
        {"(derive other A f)", "must generate defn f"},
        {"(derive empty A f)", "exactly one defn"},
        {"(derive left A f)", "left -> right -> left"},
        {"(inspect A f)", "type passed to derive"},
    }) {
        source := fmt.aprintf("%s%s", prefix, pair[0])
        defer delete(source)
        code, err, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, pair[1]), fmt.tprintf("%s gave %s", pair[0], err.message))
        if !ok { testing.expect(t, err.span.start >= len(prefix), pair[0]) }
    }
}

@(test)
derivation_tools_keep_request_name_and_eval_location :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    source := `(package main)
(defstruct A [x: int])
(defmacro size-of-row [T f] (quasiquote (defn (unquote f) [] -> int (unquote (count (struct-fields T))))))`
    query := "(derive size-of-row A n-fields)"
    expansion, err, ok := kvist.macroexpand_eval_source_with_map(source, query)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(expansion.output)
    defer kvist.source_map_slice_delete(expansion.source_map)
    testing.expect_value(t, strings.trim_space(expansion.output), "(defn n-fields [] -> int 1)")
    if testing.expect_value(t, len(expansion.source_map), 1) {
        testing.expect(t, expansion.source_map[0].source_span.source == .Eval)
    }
    infos := kvist.repl_definition_infos(query)
    defer kvist.repl_definition_info_slice_delete(infos[:])
    if testing.expect_value(t, len(infos), 1) {
        testing.expect_value(t, infos[0].name, "n-fields")
    }
    deps := kvist.repl_definition_dependencies(query, []string{"n-fields", "A", "size-of-row"})
    defer kvist.repl_string_slice_delete(deps[:])
    testing.expect_value(t, len(deps), 2)
    remaining := kvist.repl_without_definition_source(query, "n-fields")
    defer delete(remaining)
    testing.expect_value(t, remaining, "")
}

@(test)
derivation_private_only_package_has_no_exports :: proc(t: ^testing.T) {
    dir, problem := os.make_directory_temp("", "kvist-private-only-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    lib := fmt.tprintf("%s/lib", dir)
    if !testing.expect(t, os.make_directory(lib) == nil) { return }
    path := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(fmt.tprintf("%s/person.kvist", lib),
        "(package lib)\n(defstruct- Secret [id: int])") == nil) { return }
    use := "(derive inspect l.Secret details)" if kvist.EXPERIMENTAL_DERIVATION else "(defn hidden [] -> int (l.Secret 1).id)"
    if !testing.expect(t, os.write_entire_file_from_string(path, fmt.tprintf("(package main)\n(import l \"lib\")\n%s", use)) == nil) { return }
    code, err, ok := kvist.compile_path(path)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "private or undefined: l.Secret"), err.message)
}

@(test)
macro_indices_accept_literal_syntax_and_reject_fractions :: proc(t: ^testing.T) {
    prefix := `(package main)
(defmacro pick [xs i start end]
  (nth (slice xs start end) i))
(defn run [] -> int `
    for index in ([]string{"1", "0.5", "18446744073709551617"}) {
        source := fmt.tprintf("%s(pick [0 12 42 9] %s 1 3))", prefix, index)
        code, err, ok := kvist.compile_source(source)
        defer delete(code)
        defer kvist.compile_error_delete(&err)
        if index == "1" {
            testing.expect(t, ok && strings.contains(code, "return 42"), err.message)
        } else {
            testing.expect(t, !ok && strings.contains(err.message, "nth index must be an integer"), err.message)
        }
    }
}

@(test)
build_call_checked_unary_minus_does_not_wrap :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    input, _, parsed := kvist.read_single_eval_form("(- n)")
    if !testing.expect(t, parsed) { return }
    for n in ([]int{min(int), min(int)+1, 0}) {
        features: kvist.Emitter_Features
        emitter := kvist.Emitter{features = &features}
        kvist.bind_local_type(&emitter, "n", "int")
        analyzer := kvist.Repl_Semantic_Analyzer{emitter = &emitter, next_local = 1}
        append(&analyzer.locals, kvist.Repl_Semantic_Local{name = "n", value = {kind = .Int, constant = true, int_value = n}})
        append(&analyzer.local_kinds, kvist.Semantic_Value_Kind.Int)
        root, accepted := kvist.semantic_analyze_expr(&analyzer, input, .Int)
        testing.expect_value(t, accepted, n != min(int))
        if accepted { testing.expect_value(t, analyzer.ir.expressions[root].value.int_value, -n) }
    }
}

@(test)
build_call_copies_only_typed_strings_and_never_runs_effects :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_DERIVATION { return }
    source := `(package main)
(defstruct Row [item-id: int])
(defmacro label [T f]
  (let [key (name (first (first (struct-fields T))))]
    (quasiquote (defn (unquote f) [] -> string (unquote (build-call wire key))))))
(derive label Row row-label)
`
    valid := `(defn wire [field-name: string] -> string
  (if (!= field-name "item-id") field-name "løpenummer"))`
    expected := "KVIST_EXPERIMENTAL_BUILD_CALL=true"
    when kvist.EXPERIMENTAL_BUILD_CALL { expected = "" }
    code, err, ok := kvist.compile_source(fmt.tprintf("%s%s", source, valid))
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    if expected != "" {
        testing.expect(t, !ok && strings.contains(err.message, expected), err.message)
        return
    }
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(code, "return \"løpenummer\""), code)
    for body in ([]string{
        "(if (= field \"item-id\") field (println field))", "(wire field)", "*1",
        "(read-file \"absent.txt\")", "(odin \"panic()\")", "(size-of int)", "42",
        "(if (= field \"x\") field true)", "(strings.clone field)",
    }) {
        text := fmt.tprintf("%s(defn wire [field: string] -> string %s)", source, body)
        output, failure, success := kvist.compile_source(text)
        defer delete(output)
        defer kvist.compile_error_delete(&failure)
        testing.expect(t, !success && strings.contains(failure.message, "build-call requires a pure scalar"), fmt.tprintf("%s got %s", body, failure.message))
    }
}
