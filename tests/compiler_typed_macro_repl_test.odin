package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
typed_macro_repl_retains_only_direct_named_definitions :: proc(t: ^testing.T) {
    source := `(defmacro install [n: int f: Symbol] (quasiquote (defn (unquote f) [] -> int (unquote n))))
(defmacro invoke [f: Symbol] (quasiquote ((unquote f))))
(install 21 answer)
(invoke answer)`
    retained := kvist.repl_persistent_definitions_source(source)
    defer delete(retained)
    testing.expect(t, !strings.contains(retained, "(invoke answer)"))
    testing.expect_value(t, strings.contains(retained, "(install 21 answer)"), kvist.EXPERIMENTAL_TYPED_MACROS)
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }

    infos := kvist.repl_definition_infos(retained)
    defer kvist.repl_definition_info_slice_delete(infos[:])
    if !testing.expect_value(t, len(infos), 3) { return }
    testing.expect_value(t, infos[0].macro_destination, 2)
    testing.expect_value(t, infos[1].macro_destination, 0)
    testing.expect_value(t, infos[2].name, "answer")
    testing.expect_value(t, infos[2].source, "(install 21 answer)")

    inherited: map[string]int
    inherited["install"] = infos[0].macro_destination
    defer delete(inherited)
    update := "(install (scale 21) answer)\n(answer)"
    replacement := kvist.repl_persistent_definitions_source(update, inherited)
    defer delete(replacement)
    testing.expect_value(t, replacement, "(install (scale 21) answer)\n")
    deps := kvist.repl_definition_dependencies(replacement, []string{"answer", "install", "scale"}, inherited)
    defer kvist.repl_string_slice_delete(deps[:])
    if testing.expect_value(t, len(deps), 2) {
        testing.expect_value(t, deps[0], "install")
        testing.expect_value(t, deps[1], "scale")
    }
    removed := kvist.repl_without_definition_source(replacement, "answer", inherited)
    defer delete(removed)
    testing.expect_value(t, removed, "")

    // A redefinition without a direct destination hides the old generator
    // within this submission, without mutating the previous session.
    shadow := kvist.repl_persistent_definitions_source(
        "(defmacro install [n: int f: Symbol] n)\n(install 42 answer)", inherited,
    )
    defer delete(shadow)
    testing.expect_value(t, shadow, "(defmacro install [n: int f: Symbol] n)\n")
    testing.expect_value(t, inherited["install"], 2)
}

@(test)
typed_macro_repl_reexpands_a_retained_request_and_accepts_replacement :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    generator :: `(defmacro install [n: int f: Symbol] (quasiquote (defn (unquote f) [] -> int (unquote n))))`
    first :: generator + "\n(install (+ 19 2) answer)"
    for item in ([][3]string{
        {"", first + "\n(answer)", "return 21"},
        {first, "(answer)", "return 21"},
        {first, "(install 42 answer)", "return 42"},
        {first + "\n(install 42 answer)", "(answer)", "return 42"},
        {first, "(install true answer)", ""},
    }) {
        result, err, ok := kvist.compile_eval_path_with_map(
            "examples/collections/higher-order.kvist", item[1],
            repl_generation = true, repl_session_source = item[0],
        )
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        defer kvist.compile_error_delete(&err)
        if item[2] == "" {
            testing.expect(t, !ok && strings.contains(err.message, "compile-time int"), err.message)
            continue
        }
        if !testing.expect(t, ok, err.message) { continue }
        testing.expect(t, strings.contains(result.output, item[2]), item[1])
        if item[2] == "return 42" { testing.expect(t, !strings.contains(result.output, "return 21"), item[1]) }
    }
}

@(test)
typed_macro_repl_rejects_silent_retargeting_of_retained_calls :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    retained :: `(defmacro gen [a: Symbol b: Symbol] (quasiquote (defn (unquote a) [] -> int 1)))
(gen answer other)`
    for replacement in ([]string{
        "(defmacro gen [a: Symbol b: Symbol] (quasiquote (defn (unquote b) [] -> int 2)))",
        "(defmacro gen [a: Symbol b: Symbol] 3)",
    }) {
        result, err, ok := kvist.compile_eval_path_with_map(
            "examples/collections/higher-order.kvist", replacement,
            repl_generation = true, repl_session_source = retained,
        )
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "retained function answer"), err.message)
        testing.expect_value(t, err.span.start, 10)
    }
}

@(test)
typed_macro_repl_disposes_helper_plans_across_errors_and_edits :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    for sample in ([][2]string{{"2", "return 42"}, {"0", ""}, {"3", "return 28"}}) {
        session := strings.concatenate({"(defn rate [n: int] -> int (/ n ", sample[0],
            "))\n(defmacro scaled [n: int] (rate n))"})
        defer delete(session)
        result, err, ok := kvist.compile_eval_path_with_map(
            "examples/collections/higher-order.kvist", "(defn answer [] -> int (scaled 84))",
            repl_generation = true, repl_session_source = session, repl_context_cache_key = "typed-helper-edits",
        )
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        defer kvist.compile_error_delete(&err)
        if sample[1] == "" {
            testing.expect(t, !ok && strings.contains(err.message, "division by zero"), err.message)
        } else {
            testing.expect(t, ok && strings.contains(result.output, sample[1]), err.message)
        }
    }
}

@(test)
typed_macro_repl_discovers_entry_and_prompt_imports_before_splitting_the_batch :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    dir, problem := os.make_directory_temp("", "kvist-repl-imports-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    path := fmt.tprintf("%s/main.kvist", dir)
    lib := fmt.tprintf("%s/lib/lib.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(lib, `(package lib)
(defmacro width [T: Type f: Symbol]
  (let [n (count (type.fields T))]
    (quasiquote (defn (unquote f) [] -> int (unquote n)))))
(defmacro inspect [x: Symbol] (name x))
(defmacro- hidden [f: Symbol] (quasiquote (defn (unquote f) [] -> int 0)))`) == nil) { return }

    entry :: "(package main)\n(defstruct Row [id: int label: string])\n"
    qualified :: "(import g \"lib\")\n"
    referred :: "(import \"lib\" :refer [width])\n"
    generate :: "(g.width Row row-width)\n"
    for sample in ([][4]string{
        {entry + qualified, "", generate + "(row-width)", "return 2"},
        {entry + referred, "", "(width Row row-width)\n(row-width)", "return 2"},
        {entry, "", qualified + generate + "(row-width)", "return 2"},
        {entry, referred, "(width Row row-width)\n(row-width)", "return 2"},
        {entry, qualified + generate, "(row-width)", "return 2"},
        {entry, qualified + generate, "(defstruct Row [id: int])\n(row-width)", "return 1"},
        {entry, qualified + generate, "(g.width Missing row-width)", ""},
        {entry, qualified + generate, "(row-width)", "return 2"},
    }) {
        if !testing.expect(t, os.write_entire_file_from_string(path, sample[0]) == nil) { return }
        result, err, ok := kvist.compile_eval_path_with_map(
            path, sample[2], repl_generation = true, repl_session_source = sample[1],
        )
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        defer kvist.compile_error_delete(&err)
        if sample[3] == "" {
            testing.expect(t, !ok && strings.contains(err.message, "Type parameter T"), err.message)
        } else {
            testing.expect(t, ok && strings.contains(result.output, sample[3]), fmt.tprintf("%s %s", sample[2], err.message))
        }
    }
    failed, issue, valid := kvist.compile_eval_path_with_map(
        path, ")", repl_generation = true, repl_session_source = qualified + generate,
    )
    defer delete(failed.output)
    defer kvist.source_map_slice_delete(failed.source_map)
    defer kvist.compile_warning_slice_delete(failed.warnings)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !valid && strings.contains(issue.message, "unexpected closing delimiter"), issue.message)

    discovery := kvist.repl_generator_context(path, qualified,
        generate + "(g.inspect not-a-def)\n(g.hidden private)\n(g.width Row 42)")
    defer kvist.repl_generator_context_delete(&discovery)
    testing.expect_value(t, len(discovery.destinations), 1)
    testing.expect_value(t, discovery.destinations["g.width"], 2)
    testing.expect(t, discovery.bypass_prompt_cache)
}

@(test)
typed_macro_repl_reloads_prompt_imports_and_rejects_moved_targets :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    dir, problem := os.make_directory_temp("", "kvist-repl-generator-edit-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    path := fmt.tprintf("%s/main.kvist", dir)
    lib := fmt.tprintf("%s/lib/lib.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(path, "(package main)") == nil) { return }
    history :: "(import g \"lib\")\n(g.emit other answer)"
    committed: map[string]int
    committed["g.emit"] = 2
    defer delete(committed)
    for test in ([][2]string{{"b", "21"}, {"b", "42"}, {"a", "32"}, {"b", "77"}}) {
        source := fmt.tprintf(`(package lib)
(defmacro emit [a: Symbol b: Symbol]
  (quasiquote (defn (unquote %s) [] -> int %s)))`, test[0], test[1])
        if !testing.expect(t, os.write_entire_file_from_string(lib, source) == nil) { return }
        result, err, ok := kvist.compile_eval_path_with_map(
            path, "(answer)", repl_generation = true, repl_session_source = history,
            repl_committed_generators = committed, repl_context_cache_key = "typed-prompt-import-edit",
        )
        defer delete(result.output)
        defer kvist.source_map_slice_delete(result.source_map)
        defer kvist.compile_warning_slice_delete(result.warnings)
        defer kvist.compile_error_delete(&err)
        if test[0] == "a" {
            testing.expect(t, !ok && strings.contains(err.message, "retained function answer"), err.message)
            testing.expect_value(t, err.source_path, kvist.REPL_SESSION_PATH)
            testing.expect_value(t, err.span.start, strings.index(history, "answer"))
        } else {
            testing.expect(t, ok && strings.contains(result.output, fmt.tprintf("return %s", test[1])), err.message)
        }
    }
}

@(test)
typed_macro_repl_never_invokes_a_previous_scalar_body_after_regeneration :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    adapters := [?]kvist.Repl_Scalar_Invoke_Metadata{{
        name = "answer", signature = "proc()->int", result_abi = "value:int",
    }}
    plan: kvist.Repl_Execution_Plan
    defer kvist.repl_execution_plan_delete(&plan)
    history :: `(defmacro install [name: Symbol] (quasiquote (defn (unquote name) [] -> int 44)))
(install answer)`
    result, err, ok := kvist.compile_eval_path_with_map(
        "examples/collections/higher-order.kvist", "(answer)", repl_generation = true,
        repl_session_source = history, repl_execution_plan = &plan, repl_scalar_invokes = adapters[:],
    )
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, !strings.contains(plan.encoded, "|c0:"), plan.encoded)
    testing.expect(t, strings.contains(plan.encoded, "44") || strings.contains(result.output, "return 44"), plan.encoded)
}
