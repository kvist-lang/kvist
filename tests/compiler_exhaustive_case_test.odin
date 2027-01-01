package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
exhaustive_case_respects_compiler_switch_and_evaluates_subject_once :: proc(t: ^testing.T) {
    source := `(package main)
(defenum State [Idle In-Progress])
(defn observe [state: State] -> State state)
(defn label [s: State] -> string
  (case (observe s) .Idle "wait" .In-Progress "work"))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    when kvist.EXHAUSTIVE_CASE {
        if !testing.expect(t, ok, err.message) { return }
        testing.expect_value(t, strings.count(output, "observe(s)"), 1)
        testing.expect(t, strings.contains(output, "#assert(len(type_of("))
        testing.expect(t, strings.contains(output, "!= .In_Progress"))
        testing.expect(t, strings.contains(output, "invalid enum value in exhaustive case"))
        testing.expect(t, !strings.contains(output, "return nil"))
    } else {
        testing.expect(t, !ok && strings.contains(err.message, "followed by default"), err.message)
        testing.expect_value(t, err.span.start, strings.index(source, "(case "))
    }
}

@(test)
exhaustive_case_diagnostics_preserve_variant_spelling_and_origin :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    for example in ([][4]string{
        {"State", ".Done 3", "non-exhaustive case for State, missing .Idle, .In-Progress", "(case "},
        {"State", ".Idle 1 .Done 3", "non-exhaustive case for State, missing .In-Progress", "(case "},
        {"State", ".Idle 1 .Idle 2 .Done 3", "duplicate case variant .Idle for State", ".Idle 2"},
        {"State", ".Other 1 .Done 3", "unknown case variant .Other for State", ".Other"},
        {"State", ".Idle 1 .In_Progress 2 .Done 3", "unknown case variant .In_Progress for State", ".In_Progress"},
        {"State", ".Idle 1 :else 3", "while expanding macro case: case without a default expects .Variant labels", ":else"},
        {"int", ".Idle 1 .Done 3", "case without a default requires a known Kvist enum", "(case "},
    }) {
        source := fmt.tprintf(`(package main)
(defenum State [Idle In-Progress Done])
(defn value [s: %s] -> int
  (case s %s))`, example[0], example[1])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, example[1]) { continue }
        testing.expect_value(t, err.message, example[2])
        testing.expect_value(t, err.span.start, strings.index(source, example[3]))
    }
}

@(test)
exhaustive_case_handles_one_variant_and_nested_macro_cases :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    source := `(package main)
(defenum Single [Only])
(defenum Code {:OK 200 :Not-Found 404})
(defmacro choose [value]
  (quasiquote (case (unquote value) .OK 200 .Not-Found 404)))
(defn status [one: Single, code: Code] -> int
  (case one .Only (choose code)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "!= .Only"))
    testing.expect(t, strings.contains(output, "!= .Not_Found"))
}

@(test)
exhaustive_case_preserves_ordinary_defaults_and_macro_shadowing :: proc(t: ^testing.T) {
    output, err, ok := kvist.compile_source(`(package main)
(defenum State [Idle Done])
(defn check [s: State] -> bool (case s .Done true false))
(defn literal [k: keyword] -> int (case k :else 1 2))`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, !strings.contains(output, "invalid enum value"))
    testing.expect(t, !strings.contains(output, "case coverage changed"))
    testing.expect(t, strings.contains(output, `keyword(":else")`))
    shadowed, failure, valid := kvist.compile_source(`(package main)
(defmacro case [value & clauses] 42)
(defn answer [] -> int (case 0 .Unknown 1))`)
    defer delete(shadowed)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, valid && strings.contains(shadowed, "return 42"), failure.message)
}

@(test)
exhaustive_case_requires_distinct_known_discriminants :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    for example in ([][2]string{
        {"0x1", ".Ready and .Working share value 1"},
        {"(+ 1 1)", ".Working has no known integer literal value"},
    }) {
        for fallback in ([]string{"", " 0"}) {
            source := fmt.tprintf(`(package main)
(defenum State {{:Ready 1 :Working %s}})
(defn value [s: State] -> int (case s .Ready 1 .Working 2%s))`, example[0], fallback)
            output, err, ok := kvist.compile_source(source)
            defer delete(output)
            defer kvist.compile_error_delete(&err)
            if fallback == "" {
                testing.expect(t, !ok && strings.contains(err.message, example[1]), err.message)
            } else {
                testing.expect(t, ok, err.message)
            }
        }
    }
}

@(test)
exhaustive_case_checks_all_literal_labels_before_expansion :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    for clauses in ([]string{".Idle 1 (middle) 2 .Done 3", ".Idle 1 .Done 3 (middle) 2"}) {
        source := fmt.tprintf(`(package main)
(defenum Stage [Idle Half Done])
(defmacro middle [] (quote .Half))
(defn value [s: Stage] -> int (case s %s))`, clauses)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok)
        testing.expect(t, strings.contains(err.message, "case without a default expects .Variant labels"), err.message)
        testing.expect_value(t, err.span.start, strings.index(source, "(middle)"))
    }
}

@(test)
exhaustive_case_resolves_alias_chains_globals_and_conversions :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    source := `(package main)
(defenum Phase [Clear Busy])
(def Alias Phase)
(def Mode (distinct Alias))
(defvar current: Mode .Clear)
(defn score [] -> int (case current .Clear 0 .Busy 1))
(defn rank [id: int] -> int (case (Mode id) .Busy 1 .Clear 0))
(defn retry [m: Alias] -> bool (case m .Busy true .Clear false))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "invalid enum value in exhaustive case"), 3)
    testing.expect_value(t, strings.count(output, "Mode(id)"), 1)
    invalid, diagnostic, accepted := kvist.compile_source(`(package main)
(defenum Phase [Clear Busy])
(def Alias Phase)
(defn score [s: Alias] -> int (case s .Clear 0))`)
    defer delete(invalid)
    defer kvist.compile_error_delete(&diagnostic)
    testing.expect(t, !accepted)
    testing.expect_value(t, diagnostic.message, "non-exhaustive case for Alias, missing .Busy")
}

@(test)
exhaustive_case_respects_local_shadowing :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    source := `(package main)
(defenum State [A B])
(defenum Other [C D])
(defvar current: State .A)
(defn local [current: Other] -> int (case current .C 3 .D 4))
(defn callback [State: (fn [n: int] -> Other)] -> int
  (case (State 1) .C 3 .D 4))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "!= .D"), 2)
    for ty in ([]string{"int", "^State"}) {
        failure := fmt.tprintf(`(package main)
(defenum State [A B])
(defvar current: State .A)
(defn wrong [current: %s] -> int (case current .A 1 .B 2))`, ty)
        unexpected, diagnostic, accepted := kvist.compile_source(failure)
        defer delete(unexpected)
        defer kvist.compile_error_delete(&diagnostic)
        testing.expect(t, !accepted)
        testing.expect_value(t, diagnostic.message, "case without a default requires a known Kvist enum")
    }
}

@(test)
exhaustive_case_never_proves_a_local_type_from_the_package :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    // Odin can resolve the local declaration anywhere in its block.
    for body in ([]string{
        "(defenum State [A B C]) (let [s: State .C] (case s .A 1 .B 2))",
        "(def State Other) (let [s: State .C] (case s .A 1 .B 2))",
        "(let [s: State .C] (case s .A 1 .B 2)) (defenum State [A B C]) 0",
        "(defenum State [A B C]) (let [f (fn [s: State] -> int (case s .A 1 .B 2))] (f .C))",
    }) {
        source := fmt.tprintf(`(package main)
(defenum State [A B])
(defenum Other [A B C])
(defn value [] -> int %s)`, body)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok, body)
        testing.expect_value(t, err.message, "case needs a default because a local declaration shadows State")
        testing.expect_value(t, err.span.start, strings.index(source, "(case "))
    }
    generic := `(package main)
(defenum State [A B])
(defenum Other [A B C])
(defn choose [x: $State, y: State] -> int (case y .A 1 .B 2))
(defn main [] (println (choose (zero Other) (Other 2))))`
    output, err, ok := kvist.compile_source(generic)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok)
    testing.expect_value(t, err.message, "case needs a default because a local declaration shadows State")
    safe, failure, valid := kvist.compile_source(`(package main)
(defenum State [A B])
(defn choose [x: State] -> int
  (block
    (defenum State [A B C])
    (let [s: State .C] (println (case s .A 1 .B 2 3))))
  (case x .A 1 .B 2))`)
    defer delete(safe)
    defer kvist.compile_error_delete(&failure)
    testing.expect(t, valid, failure.message)
}

@(test)
exhaustive_case_infers_qualified_enum_results_in_bindings :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    source := `(package main)
(defenum Source [None Lost])
(defenum Delivery-Error [None Short-Write])
(def Alias Delivery-Error)
(def Mode (distinct Alias))
(defstruct Result [None: int Short-Write: int])
(defn translate [err: Source] -> Delivery-Error
  (let [status (case err .None Delivery-Error.None .Lost Delivery-Error.Short-Write)]
    status))
(defn classify [err: Source] -> int
  (let [status (case err .None Mode.None .Lost Mode.Short-Write)]
    (case status .None 0 .Short-Write 10)))
(defn alias [err: Source] -> Delivery-Error
  (let [status (case err .None Alias.None .Lost Delivery-Error.Short-Write)]
    status))
(defn shadow [Delivery-Error: Result err: Source] -> int
  (let [n (case err .None Delivery-Error.None .Lost Delivery-Error.Short-Write)]
    n))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, ": Delivery_Error = (Delivery_Error.None if"))
    testing.expect(t, strings.contains(output, "status := kvist_thread_"))
    testing.expect(t, strings.contains(output, "return Mode.Short_Write"))
    testing.expect(t, strings.contains(output, "Delivery_Error: Result) -> int"))
    testing.expect_value(t, strings.count(output, "invalid enum value in exhaustive case"), 5)
}

@(test)
qualified_enum_values_preserve_case_diagnostics_and_distinct_types :: proc(t: ^testing.T) {
    when !kvist.EXHAUSTIVE_CASE { return }
    for sample in ([][2]string{
        {".None Status.None", "non-exhaustive case for Source, missing .Lost"},
        {".None Status.None .None Status.Failed", "duplicate case variant .None for Source"},
        {".None Status.None .Lost Status.Missing", "do expression needs an expected type"},
        {".None Status.None .Lost Other.Failed", "different obvious types: Status and Other"},
        {".None A.None .Lost B.Failed", "different obvious types: A and B"},
    }) {
        source := fmt.tprintf(`(package main)
(defenum Source [None Lost])
(defenum Status [None Failed])
(defenum Other [None Failed])
(def A (distinct Status))
(def B (distinct Status))
(defn translate [err: Source] -> Status
  (let [result (case err %s)] result))`, sample[0])
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, sample[1]), err.message)
    }
}
