package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// These examples are compile-only. Every stale read must be diagnosed at
// the use site, including when the same binding was read before the call.
expect_external_expiry :: proc(
    t: ^testing.T, source: string, warnings: []kvist.Compile_Warning,
    reads: []string, confidence: kvist.Compile_Warning_Confidence,
) {
    snippet := strings.trim_prefix(source, external_view_fixture)
    if !testing.expectf(t, len(warnings) == len(reads), "expected %v %v, got %v in %s", confidence, reads, warnings, snippet) { return }
    for warning, i in warnings {
        testing.expect_value(t, warning.code, kvist.Compile_Warning_Code.Ownership_Borrowed_Escape)
        testing.expect_value(t, warning.confidence, confidence)
        testing.expect_value(t, warning.span.start, strings.last_index(source, reads[i]))
        testing.expect_value(t, source[warning.span.start:warning.span.end], reads[i])
        text := kvist.format_compile_warning(warning.source_path, source, warning)
        defer delete(text)
        label := "warning[KVO005/invalid-borrow-lifetime, conservative]" if confidence == .Conservative else "warning[KVO005/invalid-borrow-lifetime]"
        testing.expect(t, strings.contains(text, label), text)
    }
}

check_external_expiry :: proc(
    t: ^testing.T, code: string, reads: []string, confidence: kvist.Compile_Warning_Confidence,
) {
    source := fmt.tprintf("%s%s", external_view_fixture, code)
    result, issue, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&issue)
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    if !testing.expect(t, ok, issue.message) { return }
    expect_external_expiry(t, source, result.warnings[:], reads, confidence)
}

@(test)
external_expiry_distinguishes_return_paths :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for example in ([]struct{body: string, confidence: kvist.Compile_Warning_Confidence}{
        {"(flush p)", .Definite},
        {"(when stop (release-all p))", .Conservative},
        {"(when stop (return)) (flush p)", .Conservative},
        {"(when stop (flush p) (return)) (println stop)", .Conservative},
        {"(if stop (flush p) (release-all p))", .Definite},
        {"(when stop (release-all p) (return)) (flush p)", .Definite},
    }) {
        source := fmt.tprintf(`(defn reset-if [p: ^Pool stop: bool] %s)
(defn check [flag: bool]
  (let [pool (Pool) ticket (acquire (addr pool))]
    (println (inspect ticket))
    (reset-if (addr pool) flag)
    (println (inspect ticket))))`, example.body)
        check_external_expiry(t, source, {"ticket"}, example.confidence)
    }
}

@(test)
external_expiry_follows_named_calls_and_preserves_new_views :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    check_external_expiry(t, `
(defn maybe-reset [unrelated: ^Pool stop: bool owner: ^Pool]
  (when stop (flush owner)))
(defn relay [target: ^Pool keeper: ^Pool flag: bool]
  (maybe-reset :owner target :unrelated keeper :stop flag))
(defn check [flag: bool]
  (let [pool (Pool) other (Pool)
        original (acquire (addr pool)) alias original child (advance alias)
        [size retained] (copy-to :destination (addr other) :input child)]
    (relay :flag flag :keeper (addr other) :target (addr pool))
    (let [reopened (acquire (addr pool))]
      (println size (inspect retained) (inspect reopened))
      (println (inspect original) (inspect alias) (inspect child)))))`,
        {"original", "alias", "child"}, .Conservative)
}

@(test)
external_expiry_keeps_branch_owners_and_shadowed_locals_separate :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    check_external_expiry(t, `
(defn reset-one [a: ^Pool b: ^Pool flag: bool]
  (if flag (flush a) (release-all b)))
(defn check [flag: bool]
  (let [left (Pool) right (Pool)
        first (acquire (addr left)) second (acquire (addr right))]
    (reset-one (addr left) (addr right) flag)
    (println (inspect first) (inspect second))))`, {"first", "second"}, .Conservative)
    check_external_expiry(t, `
(defn reset-local [p: ^Pool flag: bool]
  (let [p (Pool)] (when flag (flush (addr p)))))
(defn check [flag: bool]
  (let [pool (Pool) outer (acquire (addr pool))]
    (reset-local (addr pool) flag)
    (println (inspect outer))))`, nil, .Conservative)
    check_external_reads(t, `(let [pool (Pool) outside (acquire (addr pool))]
      (let [pool (Pool) inside (acquire (addr pool))]
        (when flag (flush (addr pool)))
        (println (inspect outside) (inspect inside))))`, {"inside"})
}

@(test)
external_expiry_rechecks_private_import_edits :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    dir, err := os.make_directory_temp("", "kvist-expiry-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    path := fmt.tprintf("%s/lib/pool.kvist", dir)
    cache := fmt.tprintf("%s/cache", dir)
    testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil)
    testing.expect(t, os.make_directory(cache) == nil)
    source :: `(package main)
(import lib "./lib")
(defn check [flag: bool]
  (let [pool (lib.Pool) ticket (lib.acquire (addr pool))]
    (lib.relay (addr pool) flag)
    (println ticket)))`
    testing.expect(t, os.write_entire_file_from_string(main, source) == nil)
    // Only the private helper changes. Recompile the same input twice to
    // exercise warning serialization as well as invalidation of the caller.
    for edit, i in ([]struct{body: string, reads: []string, confidence: kvist.Compile_Warning_Confidence}{
        {"(println flag)", nil, .Definite},
        {"(when flag (close p))", {"ticket"}, .Conservative},
        {"(close p)", {"ticket"}, .Definite},
        {"(println flag)", nil, .Definite},
    }) {
        lib := fmt.tprintf(`(package lib)
(def Ticket (distinct rawptr))
(defstruct Pool [n: int])
(defn acquire [p: ^Pool] -> Ticket :lifetime [:view p] (zero Ticket))
(defn- close [p: ^Pool] :lifetime [:end p] (set! p^.n 0))
(defn- hidden [flag: bool p: ^Pool] %s)
(defn relay [pool: ^Pool flag: bool] (hidden flag pool))`, edit.body)
        testing.expect(t, os.write_entire_file_from_string(path, lib) == nil)
        inputs := [?]kvist.Import_Fingerprint{{path, u64(i+1)}}
        for root, pass in ([]string{cache, cache, ""}) {
            graph, issue, ok := kvist.compile_path_with_package_artifacts(
                main, nil, root, imports_key = "graph", import_inputs = inputs[:],
            )
            defer kvist.compile_error_delete(&issue)
            defer kvist.package_emit_result_delete(&graph)
            if !testing.expect(t, ok, issue.message) { continue }
            if pass == 1 { testing.expect(t, graph.packages_reused >= 2) }
            expect_external_expiry(t, source, graph.root.warnings[:], edit.reads, edit.confidence)
        }
    }
}

@(test)
external_expiry_requires_agreement_for_definite_overload_effects :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for member in ([]string{"(println n)", "(flush target)"}) {
        source := fmt.tprintf(`(defn narrow [p: ^Pool n: int] (release-all p))
(defn wide [target: ^Pool n: i64] %s)
(def reset (overload narrow wide))
(defn relay [p: ^Pool] (reset p 1))
(defn check []
  (let [pool (Pool) other (Pool) a (acquire (addr pool)) b (acquire (addr other))]
    (reset (addr pool) 1)
    (relay (addr other))
    (println (inspect a) (inspect b))))`, member)
        check_external_expiry(t, source, {"a", "b"}, .Conservative if member == "(println n)" else .Definite)
    }
}

@(test)
external_expiry_requires_evidence_in_recursive_helpers :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for terminal in ([]string{"(println n)", "(flush p)"}) {
        source := fmt.tprintf(`(defn visit [p: ^Pool n: int] (if (> n 0) (step p (- n 1)) %s))
(defn step [p: ^Pool n: int] (visit p n))
(defn check [n: int]
  (let [pool (Pool) ticket (acquire (addr pool))]
    (step (addr pool) n)
    (println (inspect ticket))))`, terminal)
        reads: []string
        if terminal == "(flush p)" { reads = {"ticket"} }
        check_external_expiry(t, source, reads, .Conservative)
    }
}

@(test)
external_expiry_distinguishes_loop_sources_from_inner_bindings :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for sample in ([]struct{body: string, reads: []string, confidence: kvist.Compile_Warning_Confidence}{
        {"(for [p xs] (flush p))", nil, .Conservative},
        {"(for [q xs] (flush p))", {"ticket"}, .Conservative},
        {"(for [p (end-then-read p)] (println p))", {"ticket"}, .Definite},
        {"(let [values ([]int [(end-then-count p)])] (println values))", {"ticket"}, .Definite},
    }) {
        source := fmt.tprintf(`(defn end-then-read [p: ^Pool] -> []int (flush p) nil)
(defn end-then-count [p: ^Pool] -> int (flush p) 1)
(defn walk [p: ^Pool xs: []^Pool] %s)
(defn check [xs: []^Pool]
  (let [pool (Pool) ticket (acquire (addr pool))]
    (walk (addr pool) xs)
    (println (inspect ticket))))`, sample.body)
        check_external_expiry(t, source, sample.reads, sample.confidence)
    }
}

@(test)
external_expiry_respects_match_bindings :: proc(t: ^testing.T) {
    when !kvist.EXTERNAL_OWNERS { return }
    for sample in ([]struct{arm: string, reads: []string}{
        {"(Choice :index p) (consume p)", nil},
        {"(Choice :index _) (end-then-count p)", {"ticket"}},
    }) {
        source := fmt.tprintf(`(defn end-then-count [p: ^Pool] -> int (flush p) 1)
(defn identity-index [n: int] -> int n)
(def consume (overload end-then-count identity-index))
(defunion Choice [index: int other: bool])
(defn choose [p: ^Pool c: Choice] -> int (match c %s _ 0))
(defn check [c: Choice]
  (let [pool (Pool) ticket (acquire (addr pool))]
    (println (choose (addr pool) c))
    (println (inspect ticket))))`, sample.arm)
        check_external_expiry(t, source, sample.reads, .Conservative)
    }
}
