package tests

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
